defmodule TeacherAssistantWeb.SpacesTest do
  use ExUnit.Case, async: true
  alias TeacherAssistantWeb.Spaces

  defp facts(roles, opts \\ []) do
    form_master? = Keyword.get(opts, :form_master?, false)

    classes =
      Keyword.get_lazy(opts, :form_master_classes, fn ->
        if form_master?, do: [%{id: "cg-1", label: "6e A"}], else: []
      end)

    %{
      roles: roles,
      teaches?: Keyword.get(opts, :teaches?, false),
      form_master?: form_master?,
      form_master_classes: classes,
      pending_corrections: Keyword.get(opts, :pending_corrections, 0),
      decided_corrections: Keyword.get(opts, :decided_corrections, 0),
      pending_staff_changes: Keyword.get(opts, :pending_staff_changes),
      staff_marks?: Keyword.get(opts, :staff_marks?)
    }
  end

  defp item_ids(key, facts),
    do: for(section <- Spaces.space(key, facts).sections, item <- section.items, do: item.id)

  test "spaces follow the roles, in priority order" do
    assert Spaces.keys_for(facts([:head])) == [:proviseur]

    assert Spaces.keys_for(facts([:teacher, :vice_principal], teaches?: true)) == [
             :censeur,
             :enseignant
           ]

    assert Spaces.keys_for(facts([:discipline_master, :bursar])) == [:surveillant, :intendant]
    assert Spaces.keys_for(facts([:teacher], teaches?: true)) == [:enseignant]
  end

  test "a member with no role-specific space who does not teach gets École" do
    assert Spaces.keys_for(facts([:hod])) == [:ecole]
    assert Spaces.keys_for(facts([:librarian])) == [:ecole]
    assert Spaces.keys_for(facts([:teacher])) == [:ecole]
    assert Spaces.keys_for(facts([:teacher], form_master?: true)) == [:enseignant]
  end

  test "resolve keeps an allowed stored space and falls back otherwise" do
    assert Spaces.resolve([:censeur, :enseignant], :enseignant) == :enseignant
    assert Spaces.resolve([:censeur, :enseignant], :proviseur) == :censeur
    assert Spaces.resolve([:enseignant], nil) == :enseignant
  end

  test "space keys are parsed from a closed list" do
    assert Spaces.parse_key("censeur") == :censeur
    assert Spaces.parse_key("admin") == nil
  end

  defp tab_labels(key, facts),
    do: for(tab <- Spaces.tab_bar(Spaces.space(key, facts)).primary, do: tab.label)

  describe "tab_bar/1 (phone navigation)" do
    test "each role space gets its four primary tabs" do
      assert tab_labels(:proviseur, facts([:head])) == [
               "Accueil",
               "Classes",
               "Élèves",
               "Bulletins"
             ]

      assert tab_labels(:censeur, facts([:vice_principal])) ==
               ["Suivi", "EDT", "Classes", "Bulletins"]

      assert tab_labels(:surveillant, facts([:discipline_master])) ==
               ["Journée", "Absences", "Élèves", "Sanctions"]

      assert tab_labels(:enseignant, facts([:teacher], teaches?: true)) ==
               ["Ma journée", "Mes cours", "EDT"]
    end

    test "a form master gets « Ma classe » as third tab, opening the class (A5)" do
      assert tab_labels(:enseignant, facts([:teacher], teaches?: true, form_master?: true)) ==
               ["Ma journée", "Mes cours", "Ma classe", "EDT"]

      one = Spaces.space(:enseignant, facts([:teacher], teaches?: true, form_master?: true))
      assert {_, %{path: "/school/classes/cg-1"}} = owner(one, "nav-school-my-class")

      two =
        Spaces.space(
          :enseignant,
          facts([:teacher],
            form_master?: true,
            form_master_classes: [%{id: "a", label: "6e A"}, %{id: "b", label: "6e B"}]
          )
        )

      assert {_, %{path: "/school/classes?f=mine"}} = owner(two, "nav-school-my-class")
      assert for(t <- Spaces.tab_bar(two).primary, do: t.label) == ["Ma classe", "EDT"]
      assert two.home == "/school/classes?f=mine"
    end

    test "a head who teaches keeps the proviseur bar and gets the enseignant bar (A5)" do
      f = facts([:head], teaches?: true)
      assert Spaces.keys_for(f) == [:proviseur, :enseignant]
      assert tab_labels(:proviseur, f) == ["Accueil", "Classes", "Élèves", "Bulletins"]
      assert tab_labels(:enseignant, f) == ["Ma journée", "Mes cours", "EDT"]
    end

    test "« Ma classe » stays lit on every page of the class or of the list (A5)" do
      assert Spaces.path_under_item?("/school/classes/cg-1/students", "/school/classes/cg-1")
      assert Spaces.path_under_item?("/school/classes", "/school/classes?f=mine")
      assert Spaces.path_under_item?("/school/classes/x/register", "/school/classes?f=mine")
      refute Spaces.path_under_item?("/school/courses", "/school/classes?f=mine")
    end

    test "« Plus » holds the rest of the menu, never a primary tab" do
      %{primary: primary, more: more} = Spaces.tab_bar(Spaces.space(:proviseur, facts([:head])))
      more_paths = for s <- more, item <- s.items, do: item.path

      assert "/school/sequences" in more_paths
      assert "/school/settings" in more_paths
      refute Enum.any?(primary, &(&1.path in more_paths))
    end

    test "no two tabs open the same page" do
      for {key, roles, opts} <- [
            {:proviseur, [:head], []},
            {:censeur, [:vice_principal], []},
            {:surveillant, [:discipline_master], []},
            {:enseignant, [:teacher], [teaches?: true]}
          ] do
        paths =
          for tab <- Spaces.tab_bar(Spaces.space(key, facts(roles, opts))).primary, do: tab.path

        assert paths == Enum.uniq(paths), "#{key}: #{inspect(paths)}"
      end
    end

    test "missing chosen items are topped up from the menu, except the teacher's bar" do
      # a form master who does not teach: no « Ma journée », no « Mes cours », no top-up
      assert tab_labels(:enseignant, facts([:teacher], form_master?: true)) ==
               ["Ma classe", "EDT"]

      assert tab_labels(:intendant, facts([:bursar])) == ["Frais", "Classes", "Paramètres"]
    end

    test "topped-up tabs get short labels too" do
      # a school without « Emploi du temps »: the teacher's fourth tab comes from the menu
      space = Spaces.space(:enseignant, facts([:teacher], teaches?: true))

      no_timetable = %{
        space
        | sections:
            for(
              s <- space.sections,
              do: %{s | items: Enum.reject(s.items, &(&1.id == "nav-school-timetable-me"))}
            )
      }

      assert for(tab <- Spaces.tab_bar(no_timetable).primary, do: tab.label) ==
               ["Ma journée", "Mes cours"]
    end
  end

  describe "owner_item/2" do
    test "is the first named item the space's menu has" do
      intendant = Spaces.space(:intendant, facts([:bursar]))
      assert Spaces.owner_item(intendant, ["fees", "classes"]).path == "/school/fees"

      teacher = Spaces.space(:enseignant, facts([:teacher], form_master?: true))
      assert Spaces.owner_item(teacher, ["fees", "my-class"]).path == "/school/classes/cg-1"
      assert Spaces.owner_item(teacher, ["fees", "classes"]) == nil
    end
  end

  test "homes and menus" do
    assert Spaces.space(:proviseur, facts([:head])).home == "/school"
    assert Spaces.space(:censeur, facts([:vice_principal])).home == "/school/sequences"
    assert Spaces.space(:surveillant, facts([:discipline_master])).home == "/school/day"
    assert Spaces.space(:enseignant, facts([:teacher], teaches?: true)).home == "/school/today"
    assert Spaces.space(:ecole, facts([:hod])).home == "/school/classes"

    assert "nav-school-members" in item_ids(:proviseur, facts([:head]))
    assert "nav-school-members" in item_ids(:censeur, facts([:vice_principal]))
    refute "nav-school-periods" in item_ids(:censeur, facts([:vice_principal]))

    assert [%{items: [%{id: "nav-school-sequences", path: "/school/sequences"} | _]} | _] =
             Spaces.space(:censeur, facts([:vice_principal])).sections

    assert ["nav-school-dashboard", "nav-school-sequences" | _] =
             item_ids(:proviseur, facts([:head]))

    assert item_ids(:surveillant, facts([:discipline_master])) ==
             [
               "nav-school-day",
               "nav-school-absences",
               "nav-school-absence-totals",
               "nav-school-absence-hours",
               "nav-school-conduct",
               "nav-school-sanctions",
               "nav-school-classes",
               "nav-school-students",
               "nav-school-school-life"
             ]

    assert "nav-school-students" in item_ids(:proviseur, facts([:head]))
    assert "nav-school-students" in item_ids(:censeur, facts([:vice_principal]))
    # « Photos examen » opens from Élèves, « Disponibilités » from the timetable editor
    refute "nav-school-exam-photos" in item_ids(:proviseur, facts([:head]))
    refute "nav-school-availability" in item_ids(:censeur, facts([:vice_principal]))

    for key <- [:proviseur, :censeur] do
      [_steering, school_life, organisation] =
        Spaces.space(key, facts([:head, :vice_principal])).sections

      assert school_life.label == "Scolarité"

      assert Enum.map(school_life.items, & &1.id) ==
               ["nav-school-classes", "nav-school-students", "nav-school-conduct"]

      assert organisation.label == "Organisation"

      assert Enum.map(organisation.items, & &1.id) == [
               "nav-school-timetable-editor",
               "nav-school-fees",
               "nav-school-members",
               "nav-school-settings"
             ]
    end

    # every settings page is reached from the one Paramètres entry (its hub)
    assert "nav-school-settings" in item_ids(:proviseur, facts([:head]))
    assert "nav-school-settings" in item_ids(:censeur, facts([:vice_principal]))
    refute "nav-school-school-life" in item_ids(:proviseur, facts([:head]))
    assert "nav-school-conduct" in item_ids(:proviseur, facts([:head]))
    assert "nav-school-conduct" in item_ids(:censeur, facts([:vice_principal]))
    refute "nav-school-roles" in item_ids(:proviseur, facts([:head]))

    refute "nav-school-sequences" in item_ids(:enseignant, facts([:teacher], teaches?: true))

    assert item_ids(:enseignant, facts([:teacher], teaches?: true)) == [
             "nav-school-today",
             "nav-school-courses",
             "nav-school-statistics",
             "nav-school-timetable-me",
             "nav-school-corrections"
           ]

    assert item_ids(:enseignant, facts([:teacher], teaches?: true, form_master?: true)) ==
             [
               "nav-school-today",
               "nav-school-courses",
               "nav-school-statistics",
               "nav-school-my-class",
               "nav-school-timetable-me",
               "nav-school-corrections"
             ]

    assert item_ids(:enseignant, facts([:teacher], form_master?: true)) ==
             ["nav-school-my-class", "nav-school-timetable-me"]

    refute "nav-school-statistics" in item_ids(:intendant, facts([:bursar]))
  end

  defp owner(space, id),
    do:
      Enum.find_value(space.sections, fn section ->
        item = Enum.find(section.items, &(&1.id == id))
        item && {section.label, item}
      end)

  defp item(key, facts, id),
    do:
      Enum.find_value(Spaces.space(key, facts).sections, fn section ->
        Enum.find(section.items, &(&1.id == id)) &&
          {section.label, Enum.find(section.items, &(&1.id == id))}
      end)

  test "corrections of marks: teachers under Démarches, admins with the pending count" do
    assert {"Démarches", %{badge: 2}} =
             item(
               :enseignant,
               facts([:teacher], teaches?: true, decided_corrections: 2),
               "nav-school-corrections"
             )

    for key <- [:proviseur, :censeur] do
      assert {_, %{badge: 3, path: "/school/corrections/review"}} =
               item(key, facts([:head], pending_corrections: 3), "nav-school-correction-review")
    end

    refute item(:surveillant, facts([:discipline_master]), "nav-school-correction-review")
  end

  test "the school's results: the head under Pilotage, the censeur under Suivi pédagogique" do
    assert {"Pilotage", %{path: "/school/results"}} =
             item(:proviseur, facts([:head]), "nav-school-school-results")

    assert {"Suivi pédagogique", %{path: "/school/results"}} =
             item(:censeur, facts([:vice_principal]), "nav-school-school-results")

    refute item(:enseignant, facts([:teacher], teaches?: true), "nav-school-school-results")
    refute item(:surveillant, facts([:discipline_master]), "nav-school-school-results")
  end

  test "Gestion des notes is not offered where staff corrections are refused (school not verified)" do
    for {key, role} <- [proviseur: :head, censeur: :vice_principal] do
      refute "nav-school-staff-marks" in item_ids(key, facts([role], staff_marks?: false))
      assert "nav-school-staff-marks" in item_ids(key, facts([role], staff_marks?: true))
    end
  end

  test "Gestion des notes shows the staff changes awaiting the reader's approval" do
    for key <- [:proviseur, :censeur] do
      assert {_, %{badge: 2, path: "/school/marks-management"}} =
               item(key, facts([:head], pending_staff_changes: 2), "nav-school-staff-marks")
    end
  end
end

defmodule TeacherAssistantWeb.SpacesCountsTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{Attendance, Curriculum, Enrollment, TeacherFixtures}
  alias TeacherAssistant.Academics.Reference
  alias TeacherAssistantWeb.Spaces

  test "the staff-marks badge counts pending requests of another censeur or head" do
    c = TeacherAssistant.MarksFixtures.marks_world()

    :ok =
      TeacherAssistant.Assessment.upsert_marks(c.t, c.a, [
        %{student_id: c.s1.id, score: Decimal.new(9)}
      ])

    term =
      Enum.find(
        TeacherAssistant.Organization.list_terms(c.head, c.year),
        &(&1.id == c.seq.term_id)
      )

    {:ok, _} = TeacherFixtures.publish_trimester(c.head, c.cg, term)
    TeacherAssistant.MarksFixtures.lock!(c, Date.add(Reference.today(), -1))
    reviewer = TeacherFixtures.member_scope_fixture(c.head, %{roles: [:vice_principal]})

    request = %{
      operation: "marks",
      context_id: c.tc.id,
      sequence_id: c.seq.id,
      assessment_id: c.a.id,
      marks: %{c.a.id => %{c.s1.id => "14"}}
    }

    {:ok, preview} = TeacherAssistant.Academics.StaffMarks.preview(c.head, request)
    {:ok, _} = TeacherAssistant.Academics.StaffMarks.submit(c.head, preview, "Correction")

    assert Spaces.counts(:censeur, reviewer).pending_staff_changes == 1
    assert Spaces.counts(:proviseur, c.head).pending_staff_changes == 0
  end

  test "the Absences badge is the count of absences to justify, as before" do
    %{scope: scope, year: year, head_user: head} = TeacherFixtures.setup_complete_school_fixture()
    [cg | _] = Enrollment.list_class_groups(scope, year)
    {:ok, tc} = Curriculum.assign_teacher(scope, cg, head, %{subject: "Maths"})
    {:ok, _} = Enrollment.add_student(scope, cg, %{full_name: "Awa", sex: :f})
    {:ok, _} = Enrollment.add_student(scope, cg, %{full_name: "Bello", sex: :m})
    [a, b] = scope |> Enrollment.list_roster(cg) |> Enum.map(& &1.enrollment)
    :ok = Attendance.build_default_periods(scope)
    [p1, p2 | _] = scope |> Attendance.list_periods() |> Enum.filter(&(&1.kind == :lesson))
    today = Reference.today()

    for p <- [p1, p2],
        do:
          {:ok, _} =
            Attendance.record_period(scope, cg, p, tc, today, [{a.id, :absent}, {b.id, :absent}])

    {:ok, _} = Attendance.justify_day(scope, b, today, :maladie)

    # the figure the badge was computed with before `absences_to_justify/2`
    {first, last} = Attendance.current_sequence_range(scope, today)

    before =
      scope |> Attendance.absence_days(first, last, today) |> Enum.count(&(not &1.justified?))

    assert before == 1
    assert Spaces.counts(:surveillant, scope).unjustified_absences == before
    assert Attendance.absences_to_justify(scope, today).count == before
  end

  test "items of an off module are dropped from the menu" do
    %{scope: scope} = TeacherFixtures.setup_complete_school_fixture()
    op = %TeacherAssistant.Scope{current_user: TeacherFixtures.admin_user_fixture()}
    {:ok, ws} = TeacherAssistant.Organization.set_modules(op, scope.current_workspace, [:appel])

    paths =
      %{scope | current_workspace: ws}
      |> Spaces.put_space(nil)
      |> then(& &1.capabilities.space.sections)
      |> Enum.flat_map(& &1.items)
      |> Enum.map(& &1.path)

    refute "/school/bulletins" in paths
    refute "/school/sequences" in paths
    assert "/school/classes" in paths
  end
end
