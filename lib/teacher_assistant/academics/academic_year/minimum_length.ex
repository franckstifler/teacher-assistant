defmodule TeacherAssistant.Academics.AcademicYear.MinimumLength do
  @moduledoc """
  A year lasts at least `Reference.min_year_days/0`, so its default calendar (six
  séquences) can be built. Checked only when the dates are set or changed, so a year
  saved before this rule can still be activated or closed.
  """
  use Ash.Resource.Validation
  use Gettext, backend: TeacherAssistantWeb.Gettext

  alias TeacherAssistant.Academics.Reference

  @impl true
  def validate(changeset, _opts, _context) do
    s = Ash.Changeset.get_attribute(changeset, :start_date)
    e = Ash.Changeset.get_attribute(changeset, :end_date)

    cond do
      not dates_set?(changeset) or is_nil(s) or is_nil(e) ->
        :ok

      # The end-before-start case has its own message.
      Date.compare(e, s) != :gt ->
        :ok

      Date.diff(e, s) + 1 < Reference.min_year_days() ->
        {:error, field: :end_date, message: gettext("Une année scolaire dure au moins un mois.")}

      true ->
        :ok
    end
  end

  # Dates only ever arrive as typed values, so the same check works for atomic updates;
  # actions that leave them alone (activate, close) pass straight through.
  @impl true
  def atomic(changeset, opts, context), do: validate(changeset, opts, context)

  defp dates_set?(changeset),
    do:
      changeset.action_type == :create or
        Ash.Changeset.changing_attribute?(changeset, :start_date) or
        Ash.Changeset.changing_attribute?(changeset, :end_date)
end
