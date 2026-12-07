defmodule TeacherAssistant.Academics.Assessment do
  use Ash.Resource,
    otp_app: :teacher_assistant,
    domain: TeacherAssistant.Assessment,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  alias TeacherAssistant.Accounts.Checks

  # The owning domain (`TeacherAssistant.Assessment`) shares this module's last
  # name segment, so it is always referenced fully qualified below — a bare
  # `Assessment.<fn>` would rebind to this resource. `Curriculum` is the only
  # short alias.
  alias TeacherAssistant.Curriculum

  postgres do
    table "assessments"
    repo TeacherAssistant.Repo

    custom_indexes do
      # Composite-FK target: attribute multitenancy prefixes this to
      # (workspace_id, id), the unique key that tenant-matched references need.
      index [:id], unique: true
    end

    references do
      reference :teaching_context,
        match_with: [workspace_id: :workspace_id],
        match_type: :full,
        index?: true

      reference :sequence,
        match_with: [workspace_id: :workspace_id],
        match_type: :full,
        index?: true

      reference :workspace, on_delete: :delete, index?: true

      reference :assessment_type,
        match_with: [workspace_id: :workspace_id],
        match_type: :simple,
        index?: true
    end
  end

  actions do
    defaults [:read]

    # Not atomic: `SequenceOpen` (the lock) reads the séquence before the write.
    update :update do
      primary? true
      accept [:label, :weight, :max_score, :given_on]
      require_atomic? false
    end

    update :staff_relocate do
      accept [:sequence_id, :archive_batch_id]
      require_atomic? false
      validate {TeacherAssistant.Academics.Assessment.StaffRelocate, []}, before_action?: true
    end

    destroy :destroy do
      primary? true
      require_atomic? false
    end

    create :create do
      primary? true

      accept [
        :label,
        :weight,
        :max_score,
        :given_on,
        :teaching_context_id,
        :sequence_id,
        :assessment_type_id
      ]

      change TeacherAssistant.Academics.Assessment.ApplyDefaults
    end

    read :for_context_and_sequence do
      argument :teaching_context_id, :uuid, allow_nil?: false
      argument :sequence_id, :uuid, allow_nil?: false

      filter expr(
               is_nil(archive_batch_id) and teaching_context_id == ^arg(:teaching_context_id) and
                 sequence_id == ^arg(:sequence_id)
             )

      prepare build(sort: [inserted_at: :asc])
    end

    # Per-séquence assessments for a `CombinedCourse`: one underlying
    # `Assessment` row per member `TeachingContext` (a student's mark always
    # lands on their own class's context), grouped by label into one
    # teacher-facing column per séquence. If a member context is missing an
    # assessment for a label another member already has, the missing one is
    # created so every member class stays in sync for that séquence.
    #
    # Returns `[%{id, label, weight, max_score, by_class_group_id}]` — `id` is
    # a stable identifier for that logical column (the assessment id of the
    # course's first member class, by class label); `by_class_group_id` maps
    # each member `class_group_id` to that class's own `Assessment`, which is
    # what the marks upsert actually writes to.
    action :combined_for, {:array, :map} do
      argument :course, :struct,
        allow_nil?: false,
        constraints: [instance_of: TeacherAssistant.Academics.CombinedCourse]

      argument :sequence, :struct,
        allow_nil?: false,
        constraints: [instance_of: TeacherAssistant.Academics.Sequence]

      transaction? true

      run fn input, scope ->
        {:ok, combined_for(input.arguments.course, input.arguments.sequence, scope)}
      end
    end

    # Creates one `Assessment{label, sequence}` per member context of a
    # `CombinedCourse`, all inside one transaction (`transaction? true`) — the
    # create path behind `:combined_for`'s "same assessment across every member
    # class" guarantee. Returns `{:ok, [%Assessment{}, ...]}` (one per member
    # context) or rolls the whole batch back on the first failure.
    #
    # Skips a member context with no `class_group` yet, same as `:combined_for`
    # and `Curriculum.list_union_students/1` — a `class_group_id`-keyed map can
    # never reference such a context anyway.
    action :create_combined, {:array, :struct} do
      constraints items: [instance_of: __MODULE__]

      argument :course, :struct,
        allow_nil?: false,
        constraints: [instance_of: TeacherAssistant.Academics.CombinedCourse]

      argument :sequence, :struct,
        allow_nil?: false,
        constraints: [instance_of: TeacherAssistant.Academics.Sequence]

      argument :label, :string, allow_nil?: false
      argument :assessment_type_id, :uuid, allow_nil?: true
      argument :max_score, :decimal, allow_nil?: true
      argument :given_on, :date, allow_nil?: true

      transaction? true

      run fn input, scope ->
        %{course: course, sequence: seq, label: label} = input.arguments

        attrs =
          %{label: label}
          |> put_present(:assessment_type_id, input.arguments[:assessment_type_id])
          |> put_present(:max_score, input.arguments[:max_score])
          |> put_present(:given_on, input.arguments[:given_on])

        contexts = course_member_contexts(course, scope)

        TeacherAssistant.Academics.AssessmentWriteLock.classes(
          Enum.map(contexts, & &1.class_group_id)
        )

        Enum.reduce_while(contexts, {:ok, []}, fn ctx, {:ok, acc} ->
          case create_assessment(ctx, seq, attrs, scope) do
            {:ok, assessment} -> {:cont, {:ok, acc ++ [assessment]}}
            {:error, reason} -> {:halt, {:error, reason}}
          end
        end)
      end
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if {Checks.SchoolRole, any_of: :member}
    end

    policy action(:combined_for) do
      authorize_if {Checks.SchoolRole, any_of: :member}
    end

    policy action(:create_combined) do
      forbid_unless Checks.SchoolVerified
      authorize_if {Checks.SchoolRole, any_of: :member}
    end

    policy action(:staff_relocate) do
      forbid_unless Checks.SchoolVerified
      authorize_if {Checks.SchoolRole, any_of: :admin}
    end

    policy action_type([:create, :update, :destroy]) do
      # Row rules name a user, not a membership: require an active one.
      forbid_unless {Checks.SchoolRole, any_of: :member}
      forbid_unless Checks.SchoolVerified
      authorize_if {Checks.SchoolRole, any_of: :admin}
      authorize_if expr(teaching_context.teacher_user_id == ^actor(:id))
    end
  end

  changes do
    change {TeacherAssistant.Academics.YearOpen, path: [:sequence, :term]},
      on: [:create, :update, :destroy]
  end

  validations do
    # The lock (spec D3b). `before_action?`: reads the séquence in the action's scope.
    validate {TeacherAssistant.Academics.Assessment.SequenceOpen, []},
      on: [:create, :update, :destroy],
      where: [action_is([:create, :update, :destroy])],
      before_action?: true
  end

  multitenancy do
    strategy :attribute
    attribute :workspace_id
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :label, :string, allow_nil?: false, public?: true
    attribute :weight, :decimal, allow_nil?: false, default: Decimal.new(1), public?: true
    attribute :max_score, :decimal, allow_nil?: false, default: Decimal.new(20), public?: true
    attribute :given_on, :date, allow_nil?: true, public?: true
    attribute :archive_batch_id, :uuid, public?: true
    timestamps()
  end

  relationships do
    belongs_to :assessment_type, TeacherAssistant.Academics.AssessmentType do
      source_attribute :assessment_type_id
      allow_nil? true
      public? true
    end

    belongs_to :teaching_context, TeacherAssistant.Academics.TeachingContext do
      source_attribute :teaching_context_id
      allow_nil? false
      public? true
    end

    belongs_to :sequence, TeacherAssistant.Academics.Sequence do
      source_attribute :sequence_id
      allow_nil? false
      public? true
    end

    belongs_to :workspace, TeacherAssistant.Academics.Workspace do
      source_attribute :workspace_id
      allow_nil? false
      public? true
    end

    has_many :marks, TeacherAssistant.Academics.Mark
  end

  # Spec audit follow-ups A3: the entry-tracking figures without loading a mark.
  # Only the marks of students taking the course count — enrolled in its class and
  # not exempted from it — as `EntryProgress` always counted them.
  aggregates do
    count :marks_count, :marks do
      filter expr(
               exists(
                 student.enrollments,
                 class_group_id == parent(class_group_id) and
                   (is_nil(left_on) or left_on > parent(sequence_start_date))
               ) and
                 not exists(
                   student.subject_exemptions,
                   teaching_context_id == parent(teaching_context_id)
                 )
             )
    end

    max :last_mark_at, :marks, :updated_at do
      filter expr(
               exists(
                 student.enrollments,
                 class_group_id == parent(class_group_id) and
                   (is_nil(left_on) or left_on > parent(sequence_start_date))
               ) and
                 not exists(
                   student.subject_exemptions,
                   teaching_context_id == parent(teaching_context_id)
                 )
             )
    end
  end

  # --- Combined-assessment helpers -------------------------------------------

  # Member contexts of a course that have a class group, in class-label order.
  defp course_member_contexts(course, scope) do
    course.id
    |> Curriculum.contexts_of_course!(scope: scope)
    # `:class_group` is also multitenant — Ash needs a tenant to resolve the load.
    |> Ash.load!(:class_group, scope: scope)
    |> Enum.reject(&is_nil(&1.class_group))
    |> Enum.sort_by(&String.downcase(&1.class_group.label))
  end

  defp combined_for(course, seq, scope) do
    case course_member_contexts(course, scope) do
      [] ->
        []

      [primary | rest] = contexts ->
        # A locked or not yet started séquence takes no new assessments: a class missing
        # a label stays out.
        {:ok, seq} = TeacherAssistant.Academics.Lock.fetch_sequence(seq.id, scope)
        backfill? = TeacherAssistant.Academics.Lock.entry_open?(seq)
        by_context_id = member_assessments(contexts, seq, scope, backfill?)

        primary_labels = Enum.map(by_context_id[primary.id], & &1.label)

        extra_labels =
          rest
          |> Enum.flat_map(&by_context_id[&1.id])
          |> Enum.map(& &1.label)
          |> Enum.uniq()
          |> Enum.reject(&(&1 in primary_labels))

        (primary_labels ++ extra_labels)
        |> Enum.map(
          &build_combined_entry(&1, contexts, primary, by_context_id, seq, scope, backfill?)
        )
    end
  end

  # Reading takes no lock: the class locks are taken only when a class misses a label
  # it will be given, and the assessments are read again under them so two pages
  # opened together never both create it.
  defp member_assessments(contexts, seq, scope, backfill?) do
    read = fn -> Map.new(contexts, &{&1.id, assessments_for(&1.id, seq.id, scope)}) end
    by_context_id = read.()

    if backfill? and missing_label?(by_context_id) do
      TeacherAssistant.Academics.AssessmentWriteLock.classes(
        Enum.map(contexts, & &1.class_group_id)
      )

      read.()
    else
      by_context_id
    end
  end

  defp missing_label?(by_context_id) do
    labels = by_context_id |> Map.values() |> Enum.map(&MapSet.new(&1, fn a -> a.label end))
    all = Enum.reduce(labels, MapSet.new(), &MapSet.union/2)
    Enum.any?(labels, &(&1 != all))
  end

  defp build_combined_entry(label, contexts, primary, by_context_id, seq, scope, backfill?) do
    # The column as a class that has it holds it: a class added later takes its
    # maximum, weight, type and date, not the school's defaults.
    template =
      Enum.find_value(contexts, fn ctx ->
        Enum.find(by_context_id[ctx.id], &(&1.label == label))
      end)

    by_class_group_id =
      for ctx <- contexts,
          assessment =
            Enum.find(by_context_id[ctx.id], &(&1.label == label)) ||
              (backfill? && backfill_assessment!(ctx, seq, template, scope)),
          into: %{},
          do: {ctx.class_group_id, assessment}

    primary_assessment =
      Map.get(by_class_group_id, primary.class_group_id) ||
        by_class_group_id |> Map.values() |> List.first()

    %{
      id: primary_assessment.id,
      label: label,
      weight: primary_assessment.weight,
      max_score: primary_assessment.max_score,
      by_class_group_id: by_class_group_id
    }
  end

  defp backfill_assessment!(ctx, seq, template, scope) do
    attrs = Map.take(template, [:label, :weight, :max_score, :given_on, :assessment_type_id])

    case create_assessment(ctx, seq, attrs, scope) do
      {:ok, assessment} ->
        assessment

      {:error, error} ->
        raise "could not sync combined assessment across member classes: #{inspect(error)}"
    end
  end

  defp assessments_for(teaching_context_id, sequence_id, scope) do
    __MODULE__
    |> Ash.Query.for_read(
      :for_context_and_sequence,
      %{
        teaching_context_id: teaching_context_id,
        sequence_id: sequence_id
      },
      scope: scope
    )
    |> Ash.read!()
  end

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp create_assessment(ctx, seq, attrs, scope) do
    __MODULE__
    |> Ash.Changeset.for_create(
      :create,
      Map.merge(attrs, %{teaching_context_id: ctx.id, sequence_id: seq.id}),
      scope: scope
    )
    |> Ash.create()
  end
end
