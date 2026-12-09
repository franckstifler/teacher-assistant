defmodule TeacherAssistantWeb.ResultsSynthesisPrintController do
  @moduledoc """
  « Synthèse statistique des taux de réussite » on paper (2026-12-09): one A4 sheet per
  section of the school's groupings, for `?period=` (a séquence, a trimester or
  « annee »), under the official header. The conclusion is typed on the page before
  printing; it is not saved.
  """
  use TeacherAssistantWeb, :controller

  plug TeacherAssistantWeb.Plug.SchoolAccess

  alias TeacherAssistant.{Enrollment, Organization, ReportCards, Scope}
  alias TeacherAssistant.Academics.{Reference, ResultsSynthesis}

  def show(conn, params) do
    scope = conn.assigns.current_scope

    with true <- Scope.module?(scope, :notes),
         %{} = year <- scope.current_academic_year,
         {_, _} = period <- Organization.resolve_period(scope, year, params["period"] || ""),
         {:ok, sheets} <- ResultsSynthesis.sheets(scope, year, period) do
      conn
      |> put_layout(false)
      |> put_root_layout(false)
      |> render(:show,
        sheets: sheets,
        period: period,
        template: template(scope, year),
        year: year.name,
        printed_on: Reference.today()
      )
    else
      _ -> redirect(conn, to: ~p"/school/results")
    end
  end

  # The school's official header, resolved for its first class.
  defp template(scope, year) do
    case Enrollment.list_class_groups(scope, year) do
      [cg | _] -> ReportCards.template(scope, cg)
      [] -> nil
    end
  end
end
