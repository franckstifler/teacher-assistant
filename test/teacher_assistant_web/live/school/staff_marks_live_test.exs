defmodule TeacherAssistantWeb.School.StaffMarksLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.{Assessment, MarksFixtures}

  setup %{conn: conn} do
    world = MarksFixtures.marks_world()
    {:ok, Map.put(world, :conn, school_conn(conn, world.head))}
  end

  test "staff can preview and confirm a correction and the teacher can view its history", c do
    {:ok, view, _html} =
      live(
        c.conn,
        ~p"/school/marks-management?#{[course: c.tc.id, seq: c.seq.id, assessment: c.a.id]}"
      )

    view
    |> form("#staff-mark-form", %{"marks" => %{c.a.id => %{c.s1.id => "15"}}})
    |> render_submit()

    assert has_element?(view, "#staff-mark-delta", c.s1.full_name)
    assert Assessment.list_marks(c.t, c.a) == []

    result =
      view |> form("#staff-confirm", %{"reason" => "Saisie du bordereau"}) |> render_submit()

    {:ok, history, _html} = follow_redirect(result, c.conn)
    assert has_element?(history, "#staff-mark-delta", "15")
    assert [%{score: score}] = Assessment.list_marks(c.t, c.a)
    assert Decimal.equal?(score, Decimal.new(15))

    [%{link: link}] = TeacherAssistant.Notifications.bell(c.t).latest
    teacher = school_conn(Phoenix.ConnTest.build_conn(), c.t)
    assert {:ok, own_history, _} = live(teacher, link)
    assert has_element?(own_history, "#staff-mark-delta", c.s1.full_name)

    assert {:error, {:live_redirect, %{to: "/school"}}} =
             live(teacher, ~p"/school/marks-management")
  end

  defp school_conn(conn, scope) do
    conn
    |> log_in_user(scope.current_user)
    |> Plug.Conn.put_session(:workspace_id, scope.current_workspace.id)
  end
end
