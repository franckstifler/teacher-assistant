defmodule TeacherAssistant.Academics.Sequence.EntryOpeningInWindow do
  @moduledoc """
  A séquence's mark-entry opening date falls between its start and its effective
  entry deadline (the explicit `entry_deadline`, else `end_date` + the school's
  grace days), inclusive — for every caller of the update action, not only the
  calendar editor (`CalendarRules` checks the whole proposed calendar first, with
  the same rule and the same messages).

  The database check only knows an explicit deadline; the grace days live on the
  school profile, read here without policies (a school setting every writer must
  see the same way).
  """
  use Ash.Resource.Validation
  use Gettext, backend: TeacherAssistantWeb.Gettext

  require Ash.Query

  alias TeacherAssistant.Academics.Reference

  @fields [:entry_opening_date, :start_date, :end_date, :entry_deadline]

  @impl true
  def validate(changeset, _opts, _context) do
    get = &Ash.Changeset.get_attribute(changeset, &1)
    opening = get.(:entry_opening_date)

    cond do
      is_nil(opening) or not Enum.any?(@fields, &Ash.Changeset.changing_attribute?(changeset, &1)) ->
        :ok

      Date.before?(opening, get.(:start_date)) ->
        {:error,
         field: :entry_opening_date,
         message: gettext("La saisie ne peut pas ouvrir avant le début de la séquence.")}

      Date.after?(opening, deadline(get, get.(:workspace_id))) ->
        {:error,
         field: :entry_opening_date,
         message: gettext("La saisie doit ouvrir au plus tard à sa date limite.")}

      true ->
        :ok
    end
  end

  defp deadline(get, workspace_id),
    do: get.(:entry_deadline) || Date.add(get.(:end_date), grace_days(workspace_id))

  @doc "The school's grade-entry grace days (`SchoolProfile.entry_grace_days`), else the default."
  def grace_days(workspace_id) do
    TeacherAssistant.Accounts.SchoolProfile
    |> Ash.Query.filter(workspace_id == ^workspace_id)
    |> Ash.Query.select([:entry_grace_days])
    |> Ash.Query.limit(1)
    |> Ash.read_one(authorize?: false)
    |> case do
      {:ok, %{entry_grace_days: days}} when is_integer(days) -> days
      _ -> Reference.entry_grace_days()
    end
  end
end
