defmodule TeacherAssistantWeb.QuickEntryPrintTest do
  use TeacherAssistantWeb.ConnCase, async: true

  alias TeacherAssistant.{Curriculum, Enrollment, MarksFixtures, Organization}

  setup %{conn: conn} do
    world = MarksFixtures.marks_world()
    {:ok, Map.put(world, :conn, school_conn(conn, world.head))}
  end

  test "one course: « Fiche de notes » with the pupils and one column per séquence", c do
    html = c.conn |> get(~p"/school/quick-entry/print?#{[course: c.tc.id]}") |> html_response(200)

    assert html =~ "FICHE DE NOTES"
    assert html =~ c.tc.subject
    assert html =~ c.cg.label
    assert html =~ "Signature de l&#39;enseignant"

    for seq <- Organization.list_sequences(c.head, c.year),
        do: assert(html =~ ">S#{seq.number}<")

    [awa, beti] = for name <- ["Awa", "Beti"], do: :binary.match(html, name) |> elem(0)
    assert awa < beti
  end

  test "exempted pupils are left out, as on the screen", c do
    :ok =
      Curriculum.update_coefficient_grid(c.head, %{"optional" => %{c.tc.subject_id => "true"}})

    :ok = Curriculum.set_exemptions(c.head, c.tc, [c.s2.id])

    html = c.conn |> get(~p"/school/quick-entry/print?#{[course: c.tc.id]}") |> html_response(200)
    refute html =~ "Awa"
    assert html =~ "Beti"
  end

  test "with both a course and a class, the one course prints under its own title", c do
    {:ok, _} = Curriculum.assign_teacher(c.head, c.cg, c.t.current_user, %{subject: "Histoire"})

    html =
      c.conn
      |> get(~p"/school/quick-entry/print?#{[class: c.cg.id, course: c.tc.id]}")
      |> html_response(200)

    assert length(String.split(html, ~s(class="sheet))) - 1 == 1
    assert html =~ "<title>Fiche de notes — #{c.cg.label} #{c.tc.subject}</title>"
  end

  test "a whole class prints one sheet per course", c do
    {:ok, _} = Curriculum.assign_teacher(c.head, c.cg, c.t.current_user, %{subject: "Histoire"})

    html = c.conn |> get(~p"/school/quick-entry/print?#{[class: c.cg.id]}") |> html_response(200)
    assert length(String.split(html, ~s(class="sheet))) - 1 == 2
    assert html =~ "Histoire"
  end

  test "a teacher is sent away; an unknown course goes back with a message", c do
    teacher = school_conn(Phoenix.ConnTest.build_conn(), c.t)

    assert redirected_to(get(teacher, ~p"/school/quick-entry/print?#{[course: c.tc.id]}")) ==
             "/school"

    conn = get(c.conn, ~p"/school/quick-entry/print?#{[course: Ash.UUID.generate()]}")
    assert redirected_to(conn) == "/school/quick-entry"
    assert Phoenix.Flash.get(conn.assigns.flash, :error)

    other = MarksFixtures.marks_world()
    {:ok, _} = Enrollment.add_student(other.head, other.cg, %{full_name: "Zoé", sex: :f})
    conn = get(c.conn, ~p"/school/quick-entry/print?#{[class: other.cg.id]}")
    assert redirected_to(conn) == "/school/quick-entry"
  end

  defp school_conn(conn, scope) do
    conn
    |> log_in_user(scope.current_user)
    |> Plug.Conn.put_session(:workspace_id, scope.current_workspace.id)
  end
end
