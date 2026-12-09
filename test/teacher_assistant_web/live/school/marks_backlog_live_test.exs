defmodule TeacherAssistantWeb.School.MarksBacklogLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.{Accounts, Assessment, Curriculum, Enrollment, Organization}
  alias TeacherAssistant.Academics.Reference
  alias TeacherAssistant.TeacherFixtures

  setup :register_and_log_in_user

  setup %{conn: conn, actor: head} do
    {:ok, school} =
      Organization.create_school(%TeacherAssistant.Scope{current_user: head}, %{
        name: "Lycée Reste"
      })

    scope = school_scope(head, school)
    year = TeacherFixtures.complete_school_setup!(scope)
    :ok = TeacherFixtures.verify_school!(scope)
    {:ok, cg} = Enrollment.create_class_group(scope, year, %{label: "6e R", level: "6ème"})
    {:ok, cg2} = Enrollment.create_class_group(scope, year, %{label: "5e R", level: "5ème"})
    {:ok, awa} = Enrollment.add_student(scope, cg, %{full_name: "Awa Mballa", sex: :f})
    {:ok, bob} = Enrollment.add_student(scope, cg, %{full_name: "Bob Ekani", sex: :m})
    {:ok, _} = Enrollment.add_student(scope, cg2, %{full_name: "Dina Kouam", sex: :f})

    teacher = TeacherFixtures.user_fixture(%{name: "Grace Tabi"})

    {:ok, inv} =
      Accounts.invite_member(scope, %{email: to_string(teacher.email), roles: [:teacher]})

    {:ok, _} =
      Accounts.accept_invitation(%TeacherAssistant.Scope{current_user: teacher}, inv.token)

    {:ok, tc} = Curriculum.assign_teacher(scope, cg, teacher, %{subject: "Anglais"})
    {:ok, tc2} = Curriculum.assign_teacher(scope, cg2, teacher, %{subject: "Anglais"})

    seq =
      Assessment.default_sequence(Organization.list_sequences(scope, year), Reference.today())

    {:ok, devoir} = Assessment.create_assessment(scope, tc, seq, %{label: "Devoir 1"})
    :ok = Assessment.upsert_marks(scope, devoir, [%{student_id: awa.id, score: Decimal.new(12)}])

    %{
      conn: Plug.Conn.put_session(conn, :workspace_id, school.id),
      school: school,
      scope: scope,
      year: year,
      cg: cg,
      teacher: teacher,
      tc: tc,
      tc2: tc2,
      seq: seq,
      devoir: devoir,
      bob: bob
    }
  end

  defp conn_for(school, user) do
    Phoenix.ConnTest.build_conn()
    |> Phoenix.ConnTest.init_test_session(%{})
    |> put_user_in_session(user)
    |> Plug.Conn.put_session(:workspace_id, school.id)
  end

  test "a teacher sees their missing pupils and enters them from the list", c do
    {:ok, view, _} = live(conn_for(c.school, c.teacher), ~p"/school/reste-a-saisir")

    assert has_element?(view, "#backlog-teacher", "Grace Tabi")
    assert has_element?(view, "#backlog-totals", "1 note manquante")
    assert has_element?(view, "#backlog-totals", "1 cours sans évaluation")
    assert has_element?(view, "#backlog-eval-#{c.devoir.id}", "Bob Ekani")
    refute has_element?(view, "#backlog-eval-#{c.devoir.id}", "Awa Mballa")

    href =
      "/teacher/contexts/#{c.tc.id}/marks?seq=#{c.seq.id}&assessment=#{c.devoir.id}&missing=1"

    assert has_element?(view, "#backlog-eval-#{c.devoir.id} a[href='#{href}']", "Saisir")
    assert has_element?(view, "#backlog-course-#{c.tc2.id}", "Aucune évaluation créée")
    assert has_element?(view, "#backlog-course-#{c.tc2.id} a", "Créer")

    refute has_element?(view, "#backlog-copy")
    refute has_element?(view, "#backlog-remind")
  end

  test "a teacher asking for someone else's list gets their own", c do
    path = ~p"/school/reste-a-saisir?#{[teacher: c.scope.current_user.id]}"
    {:ok, view, _} = live(conn_for(c.school, c.teacher), path)
    assert has_element?(view, "#backlog-teacher", "Grace Tabi")
  end

  test "the censeur copies, prints and reminds a teacher's list", c do
    path = ~p"/school/reste-a-saisir?#{[seq: c.seq.id, teacher: c.teacher.id]}"
    {:ok, view, _} = live(c.conn, path)

    assert has_element?(view, "#backlog-teacher", "Grace Tabi")
    assert has_element?(view, "#backlog-eval-#{c.devoir.id}", "1 manquante")
    refute has_element?(view, "#backlog-eval-#{c.devoir.id} a", "Saisir")
    assert has_element?(view, "#backlog-copy")
    assert has_element?(view, "#backlog-message", "• 6e R Anglais – Devoir 1 : Bob Ekani")
    assert has_element?(view, "#backlog-message", "/school/reste-a-saisir?seq=#{c.seq.id}")

    assert has_element?(
             view,
             "#backlog-print[href='/school/reste-a-saisir/print?seq=#{c.seq.id}&teacher=#{c.teacher.id}']"
           )

    assert view |> element("#backlog-remind") |> render_click() =~ "2 rappels envoyés."
  end

  test "an unknown séquence id falls back to the default one", c do
    {:ok, view, _} =
      live(conn_for(c.school, c.teacher), ~p"/school/reste-a-saisir?seq=nope")

    assert has_element?(view, "#backlog-teacher", "Séquence #{c.seq.number}")
  end

  test "two open séquences can be switched", c do
    today = Reference.today()
    [first, second | _] = Organization.list_sequences(c.scope, c.year)

    for {s, attrs} <- [
          {first,
           %{
             start_date: Date.add(today, -20),
             end_date: Date.add(today, -1),
             entry_deadline: Date.add(today, 5)
           }},
          {second,
           %{
             start_date: today,
             end_date: Date.add(today, 10),
             entry_deadline: Date.add(today, 15)
           }}
        ] do
      s |> Ash.Changeset.for_update(:update, attrs, scope: c.scope) |> Ash.update!()
    end

    {:ok, view, _} = live(conn_for(c.school, c.teacher), ~p"/school/reste-a-saisir")
    assert has_element?(view, "#backlog-seq-#{first.id}")

    view |> element("#backlog-seq-#{second.id}") |> render_click()
    assert_patch(view, ~p"/school/reste-a-saisir?#{[seq: second.id]}")
    assert has_element?(view, "#backlog-teacher", "Séquence #{second.number}")
  end

  test "more than 8 missing pupils fold behind « et N autres »", c do
    for i <- 1..9 do
      {:ok, _} = Enrollment.add_student(c.scope, c.cg, %{full_name: "Zed #{i}", sex: :m})
    end

    {:ok, view, _} = live(conn_for(c.school, c.teacher), ~p"/school/reste-a-saisir")
    assert has_element?(view, "#backlog-eval-#{c.devoir.id} details summary", "et 2 autres")
  end

  test "a combined course: the Mes cours card and the list count alike", c do
    {:ok, _} = Curriculum.combine_course(c.scope, [c.tc, c.tc2])
    conn = conn_for(c.school, c.teacher)

    {:ok, courses, _} = live(conn, ~p"/school/courses")
    card = courses |> element("#backlog-card") |> render()
    assert card =~ "1 note manquante dans 1 cours"
    assert card =~ "1 cours sans évaluation"

    {:ok, list, _} = live(conn, ~p"/school/reste-a-saisir")
    assert has_element?(list, "#backlog-totals", "1 note manquante")
    assert has_element?(list, "#backlog-totals", "1 cours sans évaluation")
  end

  test "a departed teacher's row on the tracking page has no list link", c do
    {:ok, member} = Accounts.fetch_school_membership(c.scope, c.teacher)
    {:ok, _} = Accounts.deactivate_member(c.scope, member)

    {:ok, view, _} = live(c.conn, ~p"/school/sequences?#{[seq: c.seq.id]}")
    assert has_element?(view, "#teacher-#{c.teacher.id}")
    refute has_element?(view, "#backlog-link-#{c.teacher.id}")
  end

  describe "print" do
    test "prints the asked teacher's list for the censeur", c do
      html =
        c.conn
        |> get(~p"/school/reste-a-saisir/print?#{[seq: c.seq.id, teacher: c.teacher.id]}")
        |> html_response(200)

      assert html =~ "Grace Tabi"
      assert html =~ "Bob Ekani"
      assert html =~ "Aucune évaluation créée"
    end

    test "a teacher prints only their own list", c do
      head_id = c.scope.current_user.id

      html =
        c.school
        |> conn_for(c.teacher)
        |> get(~p"/school/reste-a-saisir/print?#{[teacher: head_id]}")
        |> html_response(200)

      assert html =~ "Grace Tabi"
    end
  end
end
