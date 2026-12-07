defmodule TeacherAssistant.Academics.StaffMarkChange do
  @moduledoc "School-scoped staff grading proposals and their permanent audit trail."
  use Ash.Resource,
    otp_app: :teacher_assistant,
    domain: TeacherAssistant.Assessment,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  alias TeacherAssistant.Accounts.Checks

  postgres do
    table "staff_mark_changes"
    repo TeacherAssistant.Repo

    custom_indexes do
      index [:status, :inserted_at]
      index [:teacher_id, :inserted_at]
    end

    references do
      reference :workspace, on_delete: :delete, index?: true
    end
  end

  actions do
    defaults [:read]

    create :record do
      accept [:operation, :status, :requester_id, :teacher_id, :reason, :details]
      change {TeacherAssistant.Academics.StampOperator, attribute: :operator_user_id}
    end

    update :transition do
      accept [:status, :applier_id, :applied_at, :details]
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
    attribute :operation, :string, allow_nil?: false, public?: true
    attribute :status, :string, allow_nil?: false, public?: true
    attribute :requester_id, :uuid, allow_nil?: false, public?: true
    attribute :teacher_id, :uuid, allow_nil?: false, public?: true
    attribute :operator_user_id, :uuid, public?: true
    attribute :applier_id, :uuid, public?: true
    attribute :applied_at, :utc_datetime_usec, public?: true
    attribute :reason, :string, allow_nil?: false, public?: true
    attribute :details, :term, allow_nil?: false, public?: true
    timestamps()
  end

  relationships do
    belongs_to :workspace, TeacherAssistant.Academics.Workspace do
      allow_nil? false
      public? true
    end
  end

  @doc false
  def permits?(changeset, actor, operation, target) do
    with %{id: actor_id} <- actor,
         id when is_binary(id) <- changeset.context[:staff_mark_change_id],
         {:ok,
          %{status: "applying", operation: ^operation, applier_id: ^actor_id, details: details}} <-
           Ash.get(__MODULE__, id, tenant: changeset.tenant, authorize?: false) do
      target in details.targets
    else
      _ -> false
    end
  end
end
