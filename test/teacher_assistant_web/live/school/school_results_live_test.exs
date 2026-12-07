defmodule TeacherAssistantWeb.School.SchoolResultsLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.{Assessment, MarksFixtures, Organization, Scope, TeacherFixtures}

  test "the head and censeur can open the report and its class links preserve the period", %{
    conn: conn
  } do
    c = MarksFixtures.marks_world()
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(9)}])
    head_conn = school_conn(conn, c.head)
    sequence = Organization.period_param({:sequence, c.seq})
    [term | _] = Organization.list_terms(c.head, c.year)
    trimester = Organization.period_param({:trimester, term})
    {:ok, view, _html} = live(head_conn, ~p"/school/results")

    assert has_element?(
             view,
             "#school-results-period-select option[value='#{sequence}'][selected]"
           )

    assert has_element?(view, "#school-results-total [data-result-group='all']", "0 %")

    assert has_element?(
             view,
             "#school-results-total [data-result-group='f']",
             "0 reçus / 1 avec moyenne"
           )

    assert has_element?(view, "#school-result-class-#{c.cg.id}", "Résultats en direct")
    assert has_element?(view, "#school-results-total [data-result-group='m']", "—")
    refute render(view) =~ c.s1.full_name

    view |> form("#school-results-period", %{period: trimester}) |> render_change()
    assert_patch(view, ~p"/school/results?#{[period: trimester]}")

    class_path = ~p"/school/classes/#{c.cg.id}/results?#{[period: trimester]}"
    assert has_element?(view, "#school-result-class-#{c.cg.id} a[href='#{class_path}']")

    censeur = TeacherFixtures.member_scope_fixture(c.head, %{roles: [:vice_principal]})
    assert {:ok, annual, _} = live(school_conn(conn, censeur), ~p"/school/results?period=annee")
    assert has_element?(annual, "#school-results-period-select option[value='annee'][selected]")
  end

  test "an ordinary teacher and a school with Notes disabled cannot open the page", %{conn: conn} do
    c = MarksFixtures.marks_world()

    assert {:error, {:live_redirect, %{to: "/school"}}} =
             live(school_conn(conn, c.t), ~p"/school/results")

    operator = %Scope{current_user: TeacherFixtures.admin_user_fixture()}
    assert {:ok, _} = Organization.set_modules(operator, c.head.current_workspace, [:appel])
    assert {:error, {:live_redirect, _}} = live(school_conn(conn, c.head), ~p"/school/results")
  end

  test "rejects a period from another school while keeping the local picker usable", %{conn: conn} do
    c = MarksFixtures.marks_world()
    other = MarksFixtures.marks_world()
    foreign = Organization.period_param({:sequence, other.seq})

    assert {:ok, view, _html} =
             live(school_conn(conn, c.head), ~p"/school/results?#{[period: foreign]}")

    assert has_element?(view, "#school-results-invalid-period")
    assert has_element?(view, "#school-results-period-select")
    refute has_element?(view, "#school-results-table")
  end

  test "shows empty states for an unconfigured calendar or for no classes", %{conn: conn} do
    %{scope: scope} = TeacherFixtures.school_fixture()
    conn = school_conn(conn, scope)
    assert {:ok, report, _} = live(conn, ~p"/school/results")
    assert has_element?(report, "#school-results-no-calendar")

    {:ok, year} =
      Organization.create_academic_year(scope, %{
        name: "Année sans classes",
        start_date: ~D[2025-09-08],
        end_date: ~D[2026-07-31],
        active: true
      })

    :ok = Organization.build_default_calendar(scope, year)
    assert {:ok, report, _} = live(conn, ~p"/school/results")
    assert has_element?(report, "#school-results-no-classes")
  end

  defp school_conn(conn, scope) do
    conn
    |> log_in_user(scope.current_user)
    |> Plug.Conn.put_session(:workspace_id, scope.current_workspace.id)
  end
end
