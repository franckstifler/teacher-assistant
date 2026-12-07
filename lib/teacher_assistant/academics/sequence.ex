defmodule TeacherAssistant.Academics.Sequence do
  use Ash.Resource,
    otp_app: :teacher_assistant,
    domain: TeacherAssistant.Organization,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  @default_grace_days TeacherAssistant.Academics.Reference.entry_grace_days()

  alias TeacherAssistant.Accounts.Checks

  postgres do
    table "sequences"
    repo TeacherAssistant.Repo

    custom_indexes do
      # Composite-FK target: attribute multitenancy prefixes this to
      # (workspace_id, id), the unique key that tenant-matched references need.
      index [:id], unique: true
    end

    references do
      reference :term, match_with: [workspace_id: :workspace_id], match_type: :full, index?: true
      reference :workspace, on_delete: :delete, index?: true
    end

    check_constraints do
      check_constraint :end_date, "sequences_dates_ordered_check",
        check: "end_date >= start_date",
        message: "must not be before the start date"

      check_constraint :entry_opening_date, "sequences_entry_opening_in_window_check",
        check:
          "entry_opening_date IS NULL OR (entry_opening_date >= start_date AND (entry_deadline IS NULL OR entry_opening_date <= entry_deadline))",
        message: "must be between the start and entry deadline"

      check_constraint :entry_deadline, "sequences_entry_deadline_after_end_check",
        check: "entry_deadline IS NULL OR entry_deadline >= end_date",
        message: "must not be before the end date"
    end
  end

  actions do
    defaults [
      :read,
      :destroy,
      create: [
        :number,
        :position_in_term,
        :start_date,
        :end_date,
        :integration_week,
        :term_id
      ]
    ]

    update :update do
      primary? true
      # The opening-date validation reads the school's grace days.
      require_atomic? false

      accept [
        :number,
        :position_in_term,
        :start_date,
        :end_date,
        :integration_week,
        :entry_opening_date,
        :entry_deadline
      ]

      validate TeacherAssistant.Academics.Sequence.EntryOpeningInWindow
    end

    read :for_academic_year do
      argument :academic_year_id, :uuid, allow_nil?: false
      filter expr(term.academic_year_id == ^arg(:academic_year_id))
      prepare build(load: [:term, :grade_entry_deadline], sort: [number: :asc])
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if {Checks.SchoolRole, any_of: :member}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if {Checks.SchoolRole, any_of: :admin}
    end
  end

  changes do
    change {TeacherAssistant.Academics.YearOpen, path: [:term]},
      on: [:create, :update, :destroy]
  end

  multitenancy do
    strategy :attribute
    attribute :workspace_id
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :number, :integer, allow_nil?: false, public?: true
    attribute :position_in_term, :integer, allow_nil?: false, public?: true
    attribute :start_date, :date, allow_nil?: false, public?: true
    attribute :end_date, :date, allow_nil?: false, public?: true
    attribute :entry_opening_date, :date, public?: true
    attribute :entry_deadline, :date, public?: true
    attribute :integration_week, :boolean, default: false, public?: true
    timestamps()
  end

  relationships do
    belongs_to :term, TeacherAssistant.Academics.Term do
      source_attribute :term_id
      allow_nil? false
      public? true
    end

    belongs_to :workspace, TeacherAssistant.Academics.Workspace do
      source_attribute :workspace_id
      allow_nil? false
      public? true
    end
  end

  calculations do
    # The effective grade-entry deadline (spec D3b): the explicit `entry_deadline`, or
    # `end_date` + the school's `entry_grace_days`. A SQL subselect rather than a
    # module calculation, so listing séquences costs no second query for the profile;
    # a school setting, read without policies, as every caller (screens, the marks
    # lock) must compute the same date.
    calculate :grade_entry_deadline,
              :date,
              expr(
                fragment(
                  "coalesce(?, ? + coalesce((select p.entry_grace_days from school_profiles p where p.workspace_id = ?), ?)::integer)",
                  entry_deadline,
                  end_date,
                  workspace_id,
                  ^@default_grace_days
                )
              ) do
      public? true
    end
  end

  identities do
    identity :unique_term_number, [:term_id, :number]
  end
end
