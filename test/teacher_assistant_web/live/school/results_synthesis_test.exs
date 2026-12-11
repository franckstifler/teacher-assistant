defmodule TeacherAssistantWeb.School.ResultsSynthesisTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.{
    Accounts,
    Assessment,
    Enrollment,
    MarksFixtures,
    Organization,
    TeacherFixtures
  }

  alias TeacherAssistant.Academics.ResultsSynthesis

  setup do
    c = MarksFixtures.marks_world()
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(12)}])
    Map.put(c, :period, Organization.period_param({:sequence, c.seq}))
  end

  describe "print" do
    test "one sheet per section with class, total and grand total lines", %{conn: conn} = c do
      html =
        conn
        |> school_conn(c.head)
        |> get(~p"/school/results/synthesis/print?#{[period: c.period]}")
        |> html_response(200)

      assert html =~ "Synthèse statistique des taux de réussite"
      assert html =~ "Enseignement général"
      assert html =~ c.cg.label
      assert html =~ "Total Enseignement général"
      # A single section: no recap page.
      refute html =~ "synthesis-recap"
      # Best and lowest: the only pupil with an average.
      assert html =~ "12,00"
      assert html =~ c.s1.full_name
      assert html =~ "100 %"
      assert html =~ "Le Responsable de la pédagogie"
      assert html =~ ~s(contenteditable="true")
    end

    test "a school with two sections gets a recap page", %{conn: conn} = c do
      {:ok, _} =
        Enrollment.create_class_group(c.head, c.year, %{label: "Tle C", level: "Tle", serie: "C"})

      {:ok, _} =
        Accounts.update_results_layout(c.head, [
          %{name: "Section A", groups: [%{name: "A", keys: [ResultsSynthesis.class_key(c.cg)]}]},
          %{name: "Section B", groups: [%{name: "B", keys: ["C"]}]}
        ])

      html =
        conn
        |> school_conn(c.head)
        |> get(~p"/school/results/synthesis/print?#{[period: c.period]}")
        |> html_response(200)

      assert html =~ "Total Section A"
      assert html =~ ~s(id="synthesis-recap")
      assert html =~ "Récapitulatif"
      assert html =~ "TOTAL GÉNÉRAL"
      assert html =~ ~s(id="synthesis-conclusion-recap")
    end

    test "a teacher or a bad period is sent away", %{conn: conn} = c do
      assert conn
             |> school_conn(c.t)
             |> get(~p"/school/results/synthesis/print?#{[period: c.period]}")
             |> redirected_to() == ~p"/school/results"

      assert conn
             |> school_conn(c.head)
             |> get(~p"/school/results/synthesis/print?period=seq:nope")
             |> redirected_to() == ~p"/school/results"
    end

    test "the results page links to the sheet for its period", %{conn: conn} = c do
      {:ok, view, _} = live(school_conn(conn, c.head), ~p"/school/results?#{[period: c.period]}")

      assert has_element?(
               view,
               ~s(#school-results-synthesis[href="/school/results/synthesis/print?period=#{URI.encode_www_form(c.period)}"])
             )

      assert has_element?(view, "#school-results-groups")
    end
  end

  describe "groupings" do
    test "proposed groups until the first change, which saves them", %{conn: conn} = c do
      {:ok, view, _} = live(school_conn(conn, c.head), ~p"/school/results/groups")
      key = ResultsSynthesis.class_key(c.cg)

      assert has_element?(view, "#layout-proposed")
      assert has_element?(view, "#layout-section-0 input[value='Enseignement général']")

      view |> element("#layout-add-group-0") |> render_click()
      refute has_element?(view, "#layout-proposed")
      {:ok, %{results_layout: [%{groups: groups}]}} = Accounts.fetch_school_profile(c.head)
      new = length(groups) - 1
      assert %{name: "Nouveau groupe", keys: []} = List.last(groups)
      [old] = for {g, i} <- Enum.with_index(groups), key in g.keys, do: i

      view
      |> form("#layout-key-#{:erlang.phash2(key)}", %{key: key, to: "0-#{new}"})
      |> render_change()

      {:ok, %{results_layout: [%{groups: groups}]}} = Accounts.fetch_school_profile(c.head)
      assert %{keys: [^key]} = List.last(groups)
      assert Enum.at(groups, old).keys == []

      # The emptied group can go; a group with keys cannot.
      view |> element("#layout-group-0-#{old} button", "Supprimer") |> render_click()
      {:ok, %{results_layout: [%{groups: after_delete}]}} = Accounts.fetch_school_profile(c.head)
      assert length(after_delete) == length(groups) - 1
      assert %{keys: [^key]} = List.last(after_delete)
      refute has_element?(view, "#layout-group-0-#{new - 1} button", "Supprimer")

      view |> element("#layout-reset") |> render_click()
      assert has_element?(view, "#layout-proposed")
      assert {:ok, %{results_layout: nil}} = Accounts.fetch_school_profile(c.head)
    end

    test "a key moved out of every group waits under « À classer »", %{conn: conn} = c do
      {:ok, view, _} = live(school_conn(conn, c.head), ~p"/school/results/groups")
      key = ResultsSynthesis.class_key(c.cg)

      view
      |> form("#layout-key-#{:erlang.phash2(key)}", %{key: key, to: ""})
      |> render_change()

      assert has_element?(view, "#layout-unassigned", key)
    end

    test "a page left open does not overwrite a change made elsewhere", %{conn: conn} = c do
      {:ok, stale, _} = live(school_conn(conn, c.head), ~p"/school/results/groups")
      {:ok, fresh, _} = live(school_conn(build_conn(), c.head), ~p"/school/results/groups")

      fresh
      |> form("#layout-section-name-0-0", %{s: "0", name: "Section générale"})
      |> render_change()

      stale |> element("#layout-add-section") |> render_click()

      assert {:ok, %{results_layout: [%{name: "Section générale"}]}} =
               Accounts.fetch_school_profile(c.head)

      assert render(stale) =~ "modifiés entre-temps"
      assert has_element?(stale, "#layout-section-0 input[value='Section générale']")
    end

    test "a censeur can arrange them; unknown keys and blank names are ignored",
         %{conn: conn} = c do
      censeur = TeacherFixtures.member_scope_fixture(c.head, %{roles: [:vice_principal]})
      {:ok, view, _} = live(school_conn(conn, censeur), ~p"/school/results/groups")
      key = ResultsSynthesis.class_key(c.cg)

      render_hook(view, "move", %{"key" => "NOT A CLASS", "to" => "0-0"})
      render_hook(view, "move", %{"key" => key, "to" => "9-9"})

      view
      |> form("#layout-section-name-0-0", %{s: "0", name: "   "})
      |> render_change()

      assert {:ok, %{results_layout: nil}} = Accounts.fetch_school_profile(c.head)
      assert has_element?(view, "#layout-section-name-0-1 input[value='Enseignement général']")
    end

    test "a teacher is sent away", %{conn: conn} = c do
      assert {:error, {_, %{to: "/school"}}} =
               live(school_conn(conn, c.t), ~p"/school/results/groups")
    end
  end

  defp school_conn(conn, scope) do
    conn
    |> log_in_user(scope.current_user)
    |> Plug.Conn.put_session(:workspace_id, scope.current_workspace.id)
  end
end
