defmodule TeacherAssistant.Academics.MistakenDepartures do
  @moduledoc """
  Moves departures recorded on one day to the school year's first day, once, from the
  server (`TeacherAssistant.Release.backdate_departures/4`).

  Why (Dec 2026): Ngog-Mapubi's pupils missing from the November list were recorded
  as leaving on 24 Nov. A departed pupil counts in every period that began before
  their departure when a teacher typed a mark for them (A7), so pupils who never
  came still counted in séquences 1–2 (Tle F4-BA: 8 instead of 2). Dated to the
  year's first day, they count in no period. The enrollment, its reason and the
  marks stay; the note keeps the first date.
  """
  require Ash.Query

  alias TeacherAssistant.{Enrollment, Repo, Scope}
  alias TeacherAssistant.Academics.Enrollment, as: Enrolment

  @doc """
  Each enrollment of the current year whose departure is dated `left_on`, moved to the
  year's first day (`:apply`) or only listed (`:preview`): `{outcome, class label}`,
  `outcome` being `:would_apply`, `:applied` or `{:error, reason}`.
  """
  def backdate(%Scope{current_academic_year: nil}, _left_on, _mode), do: []

  def backdate(%Scope{current_academic_year: year} = scope, %Date{} = left_on, mode)
      when mode in [:preview, :apply] do
    Enrolment
    |> Ash.Query.filter(academic_year_id == ^year.id and left_on == ^left_on)
    |> Ash.Query.load(:class_group)
    |> Ash.Query.sort(id: :asc)
    |> Ash.read!(scope: scope)
    |> Enum.map(&{outcome(scope, &1, year, mode), &1.class_group.label})
  end

  defp outcome(_scope, _enrollment, _year, :preview), do: :would_apply

  defp outcome(scope, enrollment, year, :apply) do
    attrs = %{
      left_on: year.start_date,
      departure_reason: enrollment.departure_reason,
      departure_note: note(enrollment)
    }

    Repo.transaction(fn ->
      with {:ok, back} <- Enrollment.return(scope, enrollment),
           {:ok, _} <- Enrollment.leave(scope, back, attrs) do
        :applied
      else
        {:error, error} -> Repo.rollback(error)
      end
    end)
    |> case do
      {:ok, :applied} -> :applied
      {:error, error} -> {:error, error}
    end
  end

  # The note says when the departure was first dated (200 characters at most).
  defp note(%{departure_note: note, left_on: date}) do
    suffix = "(départ d'abord daté du #{Calendar.strftime(date, "%d/%m/%Y")})"
    kept = String.slice(note || "", 0, 200 - String.length(suffix) - 1)
    String.trim("#{kept} #{suffix}")
  end
end
