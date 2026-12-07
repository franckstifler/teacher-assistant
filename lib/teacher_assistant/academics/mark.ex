defmodule TeacherAssistant.Academics.Mark do
  use Ash.Resource,
    otp_app: :teacher_assistant,
    domain: TeacherAssistant.Assessment,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub]

  alias TeacherAssistant.Accounts.Checks

  postgres do
    table "marks"
    repo TeacherAssistant.Repo

    custom_indexes do
      # FK-leading indexes for delete-time FK checks — the tenancy migration
      # replaced these with `(workspace_id, student_id)` / `(workspace_id,
      # assessment_id)`. `all_tenants?: true` keeps these plain (no automatic
      # `workspace_id` prefix).
      index [:student_id], all_tenants?: true
      index [:assessment_id], all_tenants?: true
    end

    references do
      reference :assessment,
        match_with: [workspace_id: :workspace_id],
        match_type: :full,
        index?: true

      reference :student,
        match_with: [workspace_id: :workspace_id],
        match_type: :full,
        index?: true

      reference :workspace, on_delete: :delete, index?: true
    end

    check_constraints do
      check_constraint :score, "marks_score_non_negative_check",
        check: "score IS NULL OR score >= 0",
        message: "must not be negative"

      check_constraint :status, "marks_status_score_check",
        check: "(status = 'graded') = (score IS NOT NULL)",
        message: "a graded mark needs a score; an absence has none"
    end
  end

  actions do
    defaults [:read]

    # Every write is journaled (`Mark.Journal`, spec D3a).
    create :create do
      primary? true
      accept [:score, :status, :assessment_id, :student_id]
      change TeacherAssistant.Academics.Mark.Journal
    end

    # Not atomic: `ScoreWithinMax` fetches the assessment with `Ash.get/2`,
    # which the atomic-update upgrade path cannot express as a single SQL
    # expression.
    update :update do
      primary? true
      accept [:score, :status]
      require_atomic? false
      change TeacherAssistant.Academics.Mark.Journal
    end

    # Not atomic: the journal snapshots the mark before it goes.
    destroy :destroy do
      primary? true
      require_atomic? false
      change TeacherAssistant.Academics.Mark.Journal
    end

    read :for_assessment do
      argument :assessment_id, :uuid, allow_nil?: false
      filter expr(assessment_id == ^arg(:assessment_id))
    end

    read :for_assessments do
      argument :assessment_ids, {:array, :uuid}, allow_nil?: false
      filter expr(assessment_id in ^arg(:assessment_ids))
    end

    # Upserts marks across one or more assessments in a single transaction
    # (`transaction? true`), so the save is all-or-nothing: if any write fails
    # the whole batch rolls back — one class's failure can never leave another
    # class's mark persisted.
    #
    # Each `%{assessment_id, student_id, score}` entry carries its own
    # `assessment_id`, so a student's score is routed to *their own* class's
    # assessment (the combined-marks per-class-routing invariant). The
    # `[:assessment_id, :student_id]` identity means an existing mark is
    # updated in place (score only) rather than duplicated. A `nil` score is
    # valid — it records the student absent.
    #
    # Resource notifications are collected via `return_notifications?: true`
    # and returned as the third element of `{:ok, result, notifications}`, so
    # Ash dispatches them only *after* the transaction commits — the deferred
    # broadcast that keeps rolled-back rows from producing phantom PubSub
    # events. `Ash.run_action/2` (called without `return_notifications?:
    # true` at the call site) hands the collected list to
    # `Ash.Notifier.notify/1` once the transaction closes, which the
    # `pub_sub` block above turns into a `marks:assessment:<id>` broadcast.
    action :upsert_all, :atom do
      argument :marks, {:array, :map}, allow_nil?: false

      transaction? true

      run fn input, scope ->
        # One journal batch per save.
        batch = Ash.UUIDv7.generate()

        input.arguments.marks
        |> Enum.group_by(& &1.assessment_id)
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.reduce_while({:ok, []}, fn {assessment_id, entries}, {:ok, acc} ->
          case upsert_group(assessment_id, entries, scope, batch) do
            {:ok, notifications} -> {:cont, {:ok, acc ++ notifications}}
            {:error, reason} -> {:halt, {:error, reason}}
          end
        end)
        |> case do
          {:ok, notifications} -> {:ok, :ok, notifications}
          {:error, reason} -> {:error, reason}
        end
      end
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if {Checks.SchoolRole, any_of: :member}
    end

    policy action(:upsert_all) do
      forbid_unless Checks.SchoolVerified
      authorize_if {Checks.SchoolRole, any_of: :member}
    end

    policy action_type([:create, :update, :destroy]) do
      # Row rules name a user, not a membership: require an active one.
      forbid_unless {Checks.SchoolRole, any_of: :member}
      forbid_unless Checks.SchoolVerified
      authorize_if {Checks.SchoolRole, any_of: :admin}
      authorize_if expr(assessment.teaching_context.teacher_user_id == ^actor(:id))
    end
  end

  # Broadcasts a create/update on `marks:assessment:<assessment_id>`, the topic
  # a marks screen subscribes to for live updates on that assessment's marks.
  pub_sub do
    module TeacherAssistantWeb.Endpoint
    prefix "marks"
    publish_all :create, ["assessment", :assessment_id]
    publish_all :update, ["assessment", :assessment_id]
    publish_all :destroy, ["assessment", :assessment_id]
  end

  changes do
    change {TeacherAssistant.Academics.YearOpen, path: [:assessment, :sequence, :term]},
      on: [:create, :update, :destroy]
  end

  validations do
    # `before_action?: true`: the validation fetches the `Assessment` in the
    # scope of the action context (actor + tenant), but on `:create` the scope
    # is threaded through `for_create/4` at build time — plain (non-
    # `before_action?`) validations run during that build, before the action
    # context is attached. Running it in a before_action hook defers it to
    # commit time, once the scope is final.
    validate {TeacherAssistant.Academics.Mark.ScoreWithinMax, []},
      on: [:create, :update],
      before_action?: true

    # Only students of the assessment's class; student and assessment are set on create.
    validate {TeacherAssistant.Academics.Mark.StudentEnrolled, []},
      on: [:create],
      before_action?: true

    # The lock (spec D3b), on every write path — `:upsert_all` goes through these.
    validate {TeacherAssistant.Academics.Mark.AssessmentOpen, []},
      on: [:create, :update, :destroy],
      before_action?: true
  end

  multitenancy do
    strategy :attribute
    attribute :workspace_id
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :score, :decimal, allow_nil?: true, public?: true

    attribute :status, TeacherAssistant.Academics.MarkStatus,
      allow_nil?: false,
      default: :graded,
      public?: true

    timestamps()
  end

  relationships do
    belongs_to :assessment, TeacherAssistant.Academics.Assessment do
      source_attribute :assessment_id
      allow_nil? false
      public? true
    end

    belongs_to :student, TeacherAssistant.Academics.Student do
      source_attribute :student_id
      allow_nil? false
      public? true
    end

    belongs_to :workspace, TeacherAssistant.Academics.Workspace do
      source_attribute :workspace_id
      allow_nil? false
      public? true
    end
  end

  # A3: the course's class and context, reachable from a mark in one expression, so
  # `Assessment`'s aggregates can filter on them with `parent/1`.
  calculations do
    calculate :class_group_id, :uuid, expr(assessment.teaching_context.class_group_id)
    calculate :teaching_context_id, :uuid, expr(assessment.teaching_context_id)
    # A7: a student who left before this day has no mark counted in the séquence.
    calculate :sequence_start_date, :date, expr(assessment.sequence.start_date)
  end

  identities do
    identity :unique_mark, [:assessment_id, :student_id]
  end

  # Upserts one assessment's marks by the `[:assessment_id, :student_id]`
  # identity: an existing mark is updated (score only), a new one created.
  # Returns the collected resource notifications, or `{:error, reason}` to roll
  # back the whole transaction. Deliberately without its own transaction — the
  # `:upsert_all` action wraps every group in one shared transaction, so a
  # failure here rolls back every group's writes, not just this one's.
  defp upsert_group(assessment_id, entries, scope, batch) do
    with {:ok, _} <-
           TeacherAssistant.Academics.AssessmentWriteLock.assessment(assessment_id, scope) do
      write_group(assessment_id, entries, scope, %{mark_batch_id: batch})
    end
  end

  defp write_group(assessment_id, entries, scope, context) do
    existing =
      __MODULE__
      |> Ash.Query.for_read(:for_assessment, %{assessment_id: assessment_id}, scope: scope)
      |> Ash.read!()
      |> Map.new(fn mark -> {mark.student_id, mark} end)

    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, acc} ->
      result =
        case {Map.get(existing, entry.student_id), mark_attrs(entry)} do
          {nil, :blank} ->
            {:ok, nil, []}

          {%__MODULE__{} = mark, :blank} ->
            case Ash.destroy(mark, scope: scope, context: context, return_notifications?: true) do
              {:ok, notifications} -> {:ok, nil, notifications}
              :ok -> {:ok, nil, []}
              {:error, reason} -> {:error, reason}
            end

          {nil, attrs} ->
            __MODULE__
            |> Ash.Changeset.for_create(
              :create,
              Map.merge(attrs, %{assessment_id: assessment_id, student_id: entry.student_id}),
              scope: scope,
              context: context
            )
            |> Ash.create(return_notifications?: true)

          {%__MODULE__{} = mark, attrs} ->
            mark
            |> Ash.Changeset.for_update(:update, attrs, scope: scope, context: context)
            |> Ash.update(return_notifications?: true)
        end

      case result do
        {:ok, _mark, notifications} -> {:cont, {:ok, acc ++ notifications}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  # An upsert entry's stored attributes, or :blank ("not entered": no row).
  defp mark_attrs(%{status: status}) when status in [:absent, :excused],
    do: %{status: status, score: nil}

  defp mark_attrs(entry) do
    case Map.get(entry, :score) do
      nil -> :blank
      score -> %{status: :graded, score: score}
    end
  end
end
