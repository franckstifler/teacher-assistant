defmodule TeacherAssistant.Accounts.SchoolProfile.ValidateGraceDays do
  @moduledoc """
  New grace days must not leave a séquence's mark-entry opening date after its new
  effective deadline (`end_date` + grace days, for a séquence without an explicit
  `entry_deadline`). Refused rather than clearing the opening date: the school set
  that date on purpose, so it decides which one to move. Séquences of closed years
  are left out — they can no longer be edited, so they must not block the setting.

  The error (`vars[:code] == :opening_after_deadline`) names the séquences in its
  message (« 2, 3 »); the settings screen shows it as is.
  """
  use Ash.Resource.Validation
  use Gettext, backend: TeacherAssistantWeb.Gettext

  require Ash.Query

  alias TeacherAssistant.Academics.Sequence

  @impl true
  def validate(changeset, _opts, _context) do
    days = Ash.Changeset.get_attribute(changeset, :entry_grace_days)

    if Ash.Changeset.changing_attribute?(changeset, :entry_grace_days) and is_integer(days) do
      changeset
      |> Ash.Changeset.get_attribute(:workspace_id)
      |> stranded_sequences(days)
      |> result()
    else
      :ok
    end
  end

  defp result([]), do: :ok

  defp result(numbers) do
    {:error,
     field: :entry_grace_days,
     code: :opening_after_deadline,
     message:
       gettext(
         "Ce délai fermerait la saisie de la séquence %{sequences} avant son ouverture : avancez d'abord sa date d'ouverture dans le calendrier.",
         sequences: Enum.join(numbers, ", ")
       )}
  end

  defp stranded_sequences(workspace_id, days) do
    Sequence
    |> Ash.Query.set_tenant(workspace_id)
    |> Ash.Query.filter(
      not is_nil(entry_opening_date) and is_nil(entry_deadline) and
        term.academic_year.status != :closed
    )
    |> Ash.read!(authorize?: false)
    |> Enum.filter(&Date.after?(&1.entry_opening_date, Date.add(&1.end_date, days)))
    |> Enum.map(& &1.number)
    |> Enum.sort()
    |> Enum.uniq()
  end
end
