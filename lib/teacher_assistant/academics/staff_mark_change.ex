defmodule TeacherAssistant.Academics.StaffMarkChange do
  @moduledoc """
  School-scoped staff grading proposals and their permanent audit trail.

  What is queried lives in real columns (course, séquences, evaluations, classes,
  the write targets); `request` is the normalised request replayed on approval and
  `summary` a display summary (jsonb). Both are read through
  `TeacherAssistant.Academics.StaffMarkSummary`, which tolerates missing keys.
  """
  use Ash.Resource,
    otp_app: :teacher_assistant,
    domain: TeacherAssistant.Assessment,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  alias TeacherAssistant.Accounts.Checks
  alias TeacherAssistant.Academics.{StaffMarkOperation, StaffMarkStatus}

  postgres do
    table "staff_mark_changes"
    repo TeacherAssistant.Repo

    custom_indexes do
      index [:status, :inserted_at]
      index [:teacher_id, :inserted_at]
      index [:context_id, :inserted_at]
      index [:sequence_id]
      index [:reverses_id]
    end

    references do
      reference :workspace, on_delete: :delete, index?: true
    end
  end

  actions do
    defaults [:read]

    create :record do
      accept [
        :operation,
        :status,
        :requester_id,
        :teacher_id,
        :reason,
        :context_id,
        :context_ids,
        :class_group_ids,
        :sequence_id,
        :destination_sequence_id,
        :assessment_ids,
        :targets,
        :reverses_id,
        :fingerprint,
        :request,
        :summary
      ]

      change {TeacherAssistant.Academics.StampOperator, attribute: :operator_user_id}
    end

    update :transition do
      accept [
        :status,
        :applier_id,
        :applied_at,
        :decided_by_id,
        :decided_at,
        :decision_reason,
        :reversed_by_id,
        :summary
      ]
    end
  end

  policies do
    policy action_type(:read) do
      forbid_unless {Checks.SchoolRole, any_of: :member}
      authorize_if {Checks.SchoolRole, any_of: :admin}
      authorize_if expr(teacher_id == ^actor(:id) and status == :applied)
    end

    policy action([:record, :transition]) do
      forbid_if always()
    end
  end

  multitenancy do
    strategy :attribute
    attribute :workspace_id
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :operation, StaffMarkOperation, allow_nil?: false, public?: true
    attribute :status, StaffMarkStatus, allow_nil?: false, public?: true
    attribute :requester_id, :uuid, allow_nil?: false, public?: true
    attribute :teacher_id, :uuid, allow_nil?: false, public?: true
    attribute :operator_user_id, :uuid, public?: true
    attribute :applier_id, :uuid, public?: true
    attribute :applied_at, :utc_datetime_usec, public?: true
    # Who refused, cancelled or closed a pending request, when, and why.
    attribute :decided_by_id, :uuid, public?: true
    attribute :decided_at, :utc_datetime_usec, public?: true
    attribute :decision_reason, :string, public?: true
    attribute :reason, :string, allow_nil?: false, public?: true

    # The course as chosen (`context_id`) and every member context of it.
    attribute :context_id, :uuid, allow_nil?: false, public?: true
    attribute :context_ids, {:array, :uuid}, allow_nil?: false, default: [], public?: true
    attribute :class_group_ids, {:array, :uuid}, allow_nil?: false, default: [], public?: true
    attribute :sequence_id, :uuid, allow_nil?: false, public?: true
    attribute :destination_sequence_id, :uuid, public?: true
    attribute :assessment_ids, {:array, :uuid}, allow_nil?: false, default: [], public?: true
    # The writes this change may make, `"assessment:student"`, `"context:sequence"`,
    # `"assessment:sequence"` or `"assessment"` (see `target_key/1`).
    attribute :targets, {:array, :string}, allow_nil?: false, default: [], public?: true
    # A reversal names the change it undoes; the undone change names its reversal.
    attribute :reverses_id, :uuid, public?: true
    attribute :reversed_by_id, :uuid, public?: true
    attribute :fingerprint, :string, allow_nil?: false, public?: true
    attribute :request, :map, allow_nil?: false, default: %{}, public?: true
    attribute :summary, :map, allow_nil?: false, default: %{}, public?: true
    timestamps()
  end

  relationships do
    belongs_to :workspace, TeacherAssistant.Academics.Workspace do
      allow_nil? false
      public? true
    end
  end

  @doc "The stored form of a write target."
  def target_key({left, right}), do: "#{left}:#{right}"
  def target_key(id) when is_binary(id), do: id

  @doc false
  def permits?(changeset, actor, operation, target) do
    with %{id: actor_id} <- actor,
         id when is_binary(id) <- changeset.context[:staff_mark_change_id],
         {:ok,
          %{status: :applying, operation: ^operation, applier_id: ^actor_id, targets: targets}} <-
           Ash.get(__MODULE__, id, tenant: changeset.tenant, authorize?: false) do
      target_key(target) in targets
    else
      _ -> false
    end
  end
end
