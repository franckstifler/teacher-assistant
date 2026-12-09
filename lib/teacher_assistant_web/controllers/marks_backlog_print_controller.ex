defmodule TeacherAssistantWeb.MarksBacklogPrintController do
  @moduledoc """
  « Reste à saisir » on paper (A4 portrait): one teacher's marks still to enter in a
  séquence, every missing pupil named, under the school's official header — the slip
  a censeur hands over. `?seq=` and `?teacher=` as the page; `teacher` is read for
  the administration only, anyone else prints their own list.
  """
  use TeacherAssistantWeb, :controller

  plug TeacherAssistantWeb.Plug.SchoolAccess

  alias TeacherAssistant.{Organization, ReportCards, Scope}
  alias TeacherAssistant.Academics.{MarksBacklog, Reference}

  def show(conn, params) do
    scope = conn.assigns.current_scope
    today = Reference.today()

    with true <- Scope.module?(scope, :notes),
         %{} = year <- scope.current_academic_year,
         [_ | _] = sequences <- Organization.list_sequences(scope, year),
         %{} = seq <- MarksBacklog.pick_sequence(sequences, params["seq"], today) do
      teacher = MarksBacklog.visible_teacher(scope, params["teacher"])
      backlog = MarksBacklog.for_teacher(scope, year, seq, teacher)

      conn
      |> put_layout(false)
      |> put_root_layout(false)
      |> render(:show,
        backlog: backlog,
        seq: seq,
        template: template(scope, backlog),
        school: scope.current_workspace.name,
        year: year.name,
        printed_on: today
      )
    else
      _ -> redirect(conn, to: ~p"/school")
    end
  end

  # The school's official header, resolved for the teacher's first class.
  defp template(scope, %{courses: [%{class_group: cg} | _]}), do: ReportCards.template(scope, cg)
  defp template(_scope, _backlog), do: nil
end
