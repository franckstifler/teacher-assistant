defmodule TeacherAssistantWeb.School.QuickEntryLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.{Assessment, Enrollment, MarksFixtures}
  alias TeacherAssistant.Academics.Reference

  setup %{conn: conn} do
    world = MarksFixtures.marks_world()
    {:ok, Map.put(world, :conn, school_conn(conn, world.head))}
  end

  defp path(c), do: ~p"/school/quick-entry?#{[class: c.cg.id, course: c.tc.id]}"

  defp cell(view, student, key), do: element(view, "#qe-cell-#{student.id}-#{key}")

  test "the censeur picks a class, then a course", c do
    {:ok, view, _} = live(c.conn, ~p"/school/quick-entry")
    refute has_element?(view, "#quick-entry-grid")

    view |> form("#quick-entry-pick", %{class: c.cg.id}) |> render_change()
    assert_patch(view, ~p"/school/quick-entry?#{[class: c.cg.id]}")

    view |> form("#quick-entry-pick", %{class: c.cg.id, course: c.tc.id}) |> render_change()
    assert_patch(view, path(c))
    assert has_element?(view, "#quick-entry-grid")
    assert has_element?(view, "#qe-col-#{c.a.id}", "Devoir 1")
  end

  test "a typed mark is saved and counted; a wrong one is refused", c do
    {:ok, view, _} = live(c.conn, path(c))
    assert has_element?(view, "#qe-col-#{c.a.id}", "0/2")

    view |> cell(c.s1, c.a.id) |> render_blur(%{value: "12,5"})
    assert [%{score: score}] = Assessment.list_marks(c.head, c.a)
    assert Decimal.equal?(score, Decimal.new("12.5"))
    assert has_element?(view, "#qe-col-#{c.a.id}", "1/2")
    assert has_element?(view, "#qe-row-#{c.s1.id} [data-qe-done]")

    view |> cell(c.s2, c.a.id) |> render_blur(%{value: "25"})
    assert length(Assessment.list_marks(c.head, c.a)) == 1
    assert has_element?(view, "#qe-cell-#{c.s2.id}-#{c.a.id}.input-error[value='25']")
    assert has_element?(view, "#quick-entry-error", "Beti")
    assert_push_event(view, "qe-focus", %{id: id})
    assert id == "qe-cell-#{c.s2.id}-#{c.a.id}"
  end

  test "a refused save puts the stored value back in the cell", c do
    :ok = Assessment.upsert_marks(c.head, c.a, [%{student_id: c.s1.id, score: Decimal.new(9)}])
    other = MarksFixtures.marks_world()
    {:ok, view, _} = live(c.conn, path(c))

    # A pupil the grid does not hold (another school's) is refused.
    view |> cell(c.s1, c.a.id) |> render_blur(%{value: "12", student: other.s1.id})
    assert_push_event(view, "qe-reset", %{id: id, value: ""})
    assert id == "qe-cell-#{other.s1.id}-#{c.a.id}"
    assert [%{score: score}] = Assessment.list_marks(c.head, c.a)
    assert Decimal.equal?(score, Decimal.new(9))
  end

  test "a placeholder column creates « Séquence N » on the first mark", c do
    [_s1, s2 | _] = MarksFixtures.start_sequences!(c.head, c.year)
    {:ok, view, _} = live(c.conn, path(c))

    view |> cell(c.s1, "new-" <> s2.id) |> render_blur(%{value: "abs"})
    assert [a] = Assessment.list_assessments(c.head, c.tc, s2)
    assert has_element?(view, "#qe-col-#{a.id}", "Séquence #{s2.number}")
    assert has_element?(view, "#qe-cell-#{c.s1.id}-#{a.id}[value='abs']")
  end

  test "the name box filters accent-blind; « sans note » hides finished rows", c do
    {:ok, elodie} = Enrollment.add_student(c.head, c.cg, %{full_name: "Élodie Nga", sex: :f})
    {:ok, view, _} = live(c.conn, path(c))

    view |> form("#quick-entry-search-form", %{q: "elo"}) |> render_change()
    assert has_element?(view, "#qe-row-#{elodie.id}")
    refute has_element?(view, "#qe-row-#{c.s1.id}")

    view |> form("#quick-entry-search-form", %{q: ""}) |> render_change()
    view |> cell(c.s1, c.a.id) |> render_blur(%{value: "10"})
    view |> element("#quick-entry-missing-only") |> render_click()
    refute has_element?(view, "#qe-row-#{c.s1.id}")
    assert has_element?(view, "#qe-row-#{c.s2.id}")
  end

  test "séquences outside entry are listed with a way to « Gestion des notes »", c do
    {:ok, view, _} = live(c.conn, path(c))
    assert has_element?(view, "#quick-entry-closed a[href^='/school/marks-management']")

    MarksFixtures.lock!(c, Date.add(Reference.today(), -1))
    view |> cell(c.s1, c.a.id) |> render_blur(%{value: "10"})
    assert Assessment.list_marks(c.head, c.a) == []
    assert render(view) =~ "plus ouverte"
  end

  test "print buttons point at the blank sheets", c do
    {:ok, view, _} = live(c.conn, path(c))

    assert has_element?(
             view,
             "#quick-entry-print[href='/school/quick-entry/print?course=#{c.tc.id}']"
           )

    assert has_element?(
             view,
             "#quick-entry-print-class[href='/school/quick-entry/print?class=#{c.cg.id}']"
           )
  end

  test "a teacher is sent away", c do
    teacher = school_conn(Phoenix.ConnTest.build_conn(), c.t)
    assert {:error, {:live_redirect, %{to: "/school"}}} = live(teacher, path(c))
  end

  test "« Reste à saisir » offers « Saisir à sa place » on another teacher's course", c do
    {:ok, view, _} =
      live(c.conn, ~p"/school/reste-a-saisir?#{[seq: c.seq.id, teacher: c.t.current_user.id]}")

    assert has_element?(
             view,
             "#backlog-course-#{c.tc.id} a[href='/school/quick-entry?class=#{c.cg.id}&course=#{c.tc.id}']",
             "Saisir à sa place"
           )
  end

  defp school_conn(conn, scope) do
    conn
    |> log_in_user(scope.current_user)
    |> Plug.Conn.put_session(:workspace_id, scope.current_workspace.id)
  end
end
