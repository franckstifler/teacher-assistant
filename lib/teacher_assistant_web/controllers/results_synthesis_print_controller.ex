defmodule TeacherAssistantWeb.ResultsSynthesisPrintController do
  @moduledoc """
  « Synthèse statistique des taux de réussite » on paper (2026-12-09): one A4 sheet per
  section of the school's groupings, then a whole-school recap when there are several, for `?period=` (a séquence, a trimester or
  « annee »), under the official header. The conclusion is typed on the page before
  printing; it is not saved.
  """
  use TeacherAssistantWeb, :controller

  plug TeacherAssistantWeb.Plug.SchoolAccess

  alias TeacherAssistant.{Organization, ReportCards, Scope}
  alias TeacherAssistant.Academics.{Reference, ResultsSynthesis}

  def show(conn, params) do
    scope = conn.assigns.current_scope

    with true <- Scope.module?(scope, :notes),
         %{} = year <- scope.current_academic_year,
         {_, _} = period <- Organization.resolve_period(scope, year, params["period"] || ""),
         {:ok, %{sheets: sheets, recap: recap}} <- ResultsSynthesis.sheets(scope, year, period) do
      conn
      |> put_layout(false)
      |> put_root_layout(false)
      |> render(:show,
        sheets: Enum.map(sheets, &Map.put(&1, :template, template(scope, &1.class_group))),
        # The recap prints under the first sheet's header.
        recap: recap && Map.put(recap, :template, template(scope, hd(sheets).class_group)),
        period: period,
        year: year.name,
        printed_on: Reference.today()
      )
    else
      _ -> redirect(conn, to: ~p"/school/results")
    end
  end

  # The school's official header, resolved for the sheet's first class: an anglophone
  # section prints under its own header.
  defp template(_scope, nil), do: nil
  defp template(scope, cg), do: ReportCards.template(scope, cg)
end
