defmodule TeacherAssistantWeb.School.SchoolResultsLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.{
    Assessment,
    Curriculum,
    Enrollment,
    MarksFixtures,
    Organization,
    ReportCards,
    Scope,
    TeacherFixtures
  }

  alias TeacherAssistant.Academics.BulletinPublication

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
    render_async(view, 2_000)

    assert has_element?(
             view,
             "#school-results-period-select option[value='#{sequence}'][selected]"
           )

    refute has_element?(view, "#school-results-period-select option[value='']")
    assert has_element?(view, "#school-results-total [data-result-group='all']", "0/1 · 0 %")
    assert has_element?(view, "#school-results-total [data-result-group='f']", "0/1 · 0 %")
    assert has_element?(view, "#school-results-total [data-result-group='f']", "2 inscrits")
    assert has_element?(view, "#school-results-total [data-result-group='f']", "admis")
    assert has_element?(view, "#school-results-total [data-result-group='m']", "0/0 · —")
    assert has_element?(view, "#school-results-total [data-result-group='m']", "0 inscrit")
    refute render(view) =~ c.s1.full_name

    # Séquences are never published: no publication count, no source per class.
    refute has_element?(view, "#school-results-published")
    refute has_element?(view, "#school-result-class-#{c.cg.id}", "Résultats en direct")

    html = view |> form("#school-results-period", %{period: trimester}) |> render_change()
    assert_patch(view, ~p"/school/results?#{[period: trimester]}")
    # The previous figures stay, dimmed, while the period is computed.
    assert html =~ ~s(id="school-results-refreshing")
    render_async(view, 2_000)
    refute has_element?(view, "#school-results-refreshing")

    assert has_element?(
             view,
             "#school-results-published",
             ~r"0/\d+ classes avec bulletins publiés"
           )

    assert has_element?(view, "#school-result-class-#{c.cg.id}", "Résultats en direct")

    class_path = ~p"/school/classes/#{c.cg.id}/results?#{[period: trimester]}"
    assert has_element?(view, "#school-result-class-#{c.cg.id} a[href='#{class_path}']")
    assert has_element?(view, "#school-result-card-#{c.cg.id} a[href='#{class_path}']")

    censeur = TeacherFixtures.member_scope_fixture(c.head, %{roles: [:vice_principal]})
    assert {:ok, annual, _} = live(school_conn(conn, censeur), ~p"/school/results?period=annee")
    render_async(annual)
    assert has_element?(annual, "#school-results-period-select option[value='annee'][selected]")
    assert has_element?(annual, "#school-results-table")
  end

  test "renders level subtotals, an unspecified-sex column, « — » and « 0 % » rows and a mixed source",
       %{conn: conn} do
    w = results_world()
    {:ok, view, _html} = live(school_conn(conn, w.scope), ~p"/school/results?#{[period: w.trim]}")
    render_async(view, 2_000)

    # Totals: 3 admis of 5 with an average, 7 enrolled; one pupil of unknown sex.
    total = "#school-results-total"
    assert has_element?(view, "#{total} [data-result-group='all']", "3/5 · 60 %")
    assert has_element?(view, "#{total} [data-result-group='all']", "7 inscrits")
    assert has_element?(view, "#{total} [data-result-group='f']", "2/2 · 100 %")
    assert has_element?(view, "#{total} [data-result-group='m']", "0/2 · 0 %")
    assert has_element?(view, "#{total} [data-result-group='unspecified']", "1/1 · 100 %")
    assert has_element?(view, "#{total} [data-result-group='unspecified']", "1 inscrit")
    assert has_element?(view, "#school-results-table th", "Sexe non renseigné")

    # Level subtotals.
    sixth = "#school-results-table [data-result-level='6ème']"
    assert has_element?(view, "#{sixth} [data-result-group='all']", "3/4 · 75 %")
    assert has_element?(view, "#{sixth} [data-result-group='all']", "5 inscrits")
    fifth = "#school-results-table [data-result-level='5ème']"
    assert has_element?(view, "#{fifth} [data-result-group='all']", "0/1 · 0 %")

    # A class with pupils but no average, and one where nobody passed.
    assert has_element?(
             view,
             "#school-result-class-#{w.c.id} [data-result-group='all']",
             "0/0 · —"
           )

    assert has_element?(
             view,
             "#school-result-class-#{w.d.id} [data-result-group='all']",
             "0/1 · 0 %"
           )

    # A mixed total says so: one published class, the others live.
    assert has_element?(view, "#school-results-published", "1/4 classes avec bulletins publiés")
    assert has_element?(view, "#school-result-class-#{w.a.id}", "Bulletins publiés")
    assert has_element?(view, "#school-result-class-#{w.b.id}", "Résultats en direct")

    # Phones get one card per level and class, with the same figures.
    assert has_element?(view, "#school-results-cards [data-result-level='6ème']", "3/4 · 75 %")
    assert has_element?(view, "#school-result-card-#{w.c.id}", "0/0 · —")
  end

  test "each class row shows the rate its own Résultats page shows", %{conn: conn} do
    w = results_world()
    conn = school_conn(conn, w.scope)
    {:ok, view, _html} = live(conn, ~p"/school/results?#{[period: w.trim]}")
    render_async(view, 2_000)

    for class <- [w.a, w.b, w.d] do
      {:ok, page, _} = live(conn, ~p"/school/classes/#{class.id}/results?#{[period: w.trim]}")
      [rate] = page |> element("#results-stats") |> render() |> rates()

      assert has_element?(
               view,
               "#school-result-class-#{class.id} [data-result-group='all']",
               "· #{rate}"
             )
    end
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

    render_async(view, 2_000)
    assert has_element?(view, "#school-results-invalid-period")
    assert has_element?(view, "#school-results-period-select")
    # The prompt shows the period is not one of the choices, and cannot be chosen.
    assert has_element?(
             view,
             "#school-results-period-select option[value=''][disabled][selected]"
           )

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
    render_async(report)
    assert has_element?(report, "#school-results-no-classes")
  end

  defp rates(html), do: Regex.scan(~r/\d+ %/u, html) |> List.flatten()

  # Two levels for the first trimester: 6e A published (one pupil's sex unknown in the
  # snapshot), 6e B live, 5e C with no average, 5e D where nobody passed.
  defp results_world do
    %{scope: scope, head_user: head} = TeacherFixtures.school_fixture()
    :ok = TeacherFixtures.verify_school!(scope)

    {:ok, year} =
      Organization.create_academic_year(scope, %{
        name: "Année des résultats",
        start_date: ~D[2025-09-08],
        end_date: ~D[2026-07-31],
        active: true
      })

    :ok = Organization.build_default_calendar(scope, year)
    [term | _] = Organization.list_terms(scope, year)
    [seq | _] = term.sequences
    scope = %{scope | current_academic_year: year}

    a = class!(scope, head, year, seq, "6e A", "6ème", [{:f, 10}, {:m, 12}])
    b = class!(scope, head, year, seq, "6e B", "6ème", [{:f, 11}, {:m, 9}, {:f, nil}])
    c = class!(scope, head, year, seq, "5e C", "5ème", [{:m, nil}])
    d = class!(scope, head, year, seq, "5e D", "5ème", [{:m, 8}])

    {:draft, view} = ReportCards.class_view(scope, a, {:trimester, term})

    roster =
      Enum.map(view.roster, fn row ->
        if row.student.sex == :m, do: put_in(row.student.sex, nil), else: row
      end)

    BulletinPublication
    |> Ash.Changeset.for_create(
      :publish,
      %{
        class_group_id: a.id,
        academic_year_id: year.id,
        term_id: term.id,
        period_kind: :trimester,
        period_key: Organization.period_param({:trimester, term}),
        snapshot: %{view | roster: roster}
      },
      scope: scope
    )
    |> Ash.create!()

    %{
      scope: scope,
      trim: Organization.period_param({:trimester, term}),
      a: a,
      b: b,
      c: c,
      d: d
    }
  end

  defp class!(scope, head, year, seq, label, level, entries) do
    {:ok, class} = Enrollment.create_class_group(scope, year, %{label: label, level: level})
    {:ok, context} = Curriculum.assign_teacher(scope, class, head, %{subject: "Mathématiques"})
    {:ok, assessment} = Assessment.create_assessment(scope, context, seq, %{label: "Devoir 1"})

    for {{sex, score}, i} <- Enum.with_index(entries, 1) do
      {:ok, student} =
        Enrollment.add_student(scope, class, %{full_name: "Élève #{label} #{i}", sex: sex})

      if score,
        do:
          :ok =
            Assessment.upsert_marks(scope, assessment, [
              %{student_id: student.id, score: Decimal.new(score)}
            ])
    end

    class
  end

  defp school_conn(conn, scope) do
    conn
    |> log_in_user(scope.current_user)
    |> Plug.Conn.put_session(:workspace_id, scope.current_workspace.id)
  end
end
