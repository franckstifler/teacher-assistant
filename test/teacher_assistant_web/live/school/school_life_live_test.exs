defmodule TeacherAssistantWeb.School.SchoolLifeLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.{
    Attendance,
    Curriculum,
    Discipline,
    Enrollment,
    Organization,
    Timetabling
  }

  # The test clock is frozen at Monday 2025-09-15, 13:00 school time.
  @today ~D[2025-09-15]

  setup :register_and_log_in_user

  setup %{conn: conn, actor: head} do
    {:ok, school} =
      Organization.create_school(%TeacherAssistant.Scope{current_user: head}, %{name: "Lycée V"})

    scope = school_scope(head, school)
    :ok = TeacherAssistant.TeacherFixtures.verify_school!(scope)

    {:ok, year} =
      Organization.create_academic_year(scope, %{
        name: "2025-2026",
        start_date: ~D[2025-09-08],
        end_date: ~D[2026-07-31],
        active: true
      })

    :ok = Organization.build_default_calendar(scope, year)
    {:ok, cg} = Enrollment.create_class_group(scope, year, %{label: "6e A", level: "6ème"})
    # The app roll call rule; paper classes are covered in school_life_test.exs.
    {:ok, cg} = Enrollment.set_paper_roll_call(scope, cg, false)
    {:ok, tc} = Curriculum.assign_teacher(scope, cg, head, %{subject: "Maths"})
    {:ok, _} = Enrollment.add_student(scope, cg, %{full_name: "Awa", sex: :f})
    [%{enrollment: e}] = Enrollment.list_roster(scope, cg)
    :ok = Attendance.build_default_periods(scope)
    [p1, p2 | _] = scope |> Attendance.list_periods() |> Enum.filter(&(&1.kind == :lesson))

    for p <- [p1, p2] do
      {:ok, _} =
        Timetabling.place_slot(scope, cg, %{
          day: :monday,
          period_id: p.id,
          teaching_context_id: tc.id
        })
    end

    {:ok, _} = Attendance.record_period(scope, cg, p1, tc, @today, [{e.id, :absent}])

    %{
      conn: Plug.Conn.put_session(conn, :workspace_id, school.id),
      school: school,
      scope: scope,
      cg: cg,
      e: e,
      p1: p1,
      p2: p2
    }
  end

  defp conn_with_roles(school, scope, roles) do
    member = TeacherAssistant.TeacherFixtures.member_scope_fixture(scope, %{roles: roles})

    build_conn()
    |> Phoenix.ConnTest.init_test_session(%{})
    |> put_user_in_session(member.current_user)
    |> Plug.Conn.put_session(:workspace_id, school.id)
  end

  test "Ma journée lists today's slots with their roll-call status", %{conn: conn} = ctx do
    {:ok, view, _} = live(conn, ~p"/school/today")

    assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p1.id}") |> render() =~ "Appel fait"
    assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p1.id}") |> render() =~ "1 absent"
    assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p1.id}") |> render() =~ "1 élève"
    assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p2.id}") |> render() =~ "Non fait"
    assert has_element?(view, "#my-day h1", "Bonjour")
    assert has_element?(view, "#today-slots h2", "Aujourd'hui")
    assert has_element?(view, "#my-day header", "2 cours aujourd'hui")
    # a break between two lessons is a thin separator — none between p1 and p2
    refute has_element?(view, "#today-slots", "Récréation")
    # nothing under way at 13:00 and nothing left: the hero is the missed lesson,
    # its roll call closed until « Faire l'appel »
    assert has_element?(view, "#now-card", "Appel non fait")
    assert has_element?(view, "#now-card", "Maths · 6e A")
    assert has_element?(view, "#now-marks[href^='/teacher/contexts/']")
    refute has_element?(view, "#roll-panel")

    view |> element("#now-call") |> render_click()
    assert_patch(view, ~p"/school/today?#{[slot: "#{ctx.cg.id}-#{ctx.p2.id}"]}")
    assert view |> element("#roll-panel") |> render() =~ ctx.p2.label
    refute has_element?(view, "#now-card")
    assert has_element?(view, "#slot-#{ctx.cg.id}-#{ctx.p2.id}[aria-current='true']")

    view |> element("#close-roll") |> render_click()
    assert_patch(view, ~p"/school/today")
    refute has_element?(view, "#roll-panel")
  end

  test "Ma journée: the hero is the lesson under way, a roll call opens from the timeline",
       %{conn: conn} = ctx do
    # a third lesson, 13:30–14:20 on Monday: the next one at 13:00
    [_, _, _, _, _, _, p7 | _] =
      ctx.scope |> Attendance.list_periods() |> Enum.filter(&(&1.kind == :lesson))

    tc = ctx.cg.id |> Timetabling.list_for_class!(scope: ctx.scope) |> hd()

    {:ok, _} =
      Timetabling.place_slot(ctx.scope, ctx.cg, %{
        day: :monday,
        period_id: p7.id,
        teaching_context_id: tc.teaching_context_id
      })

    {:ok, view, _} = live(conn, ~p"/school/today")
    assert has_element?(view, "#now-card", "Prochain cours")
    assert has_element?(view, "#now-state", "L'appel s'ouvrira à 13:30")
    refute has_element?(view, "#now-call")
    # the lunch break sits between p2 and p7; upcoming lessons are not links
    assert has_element?(view, "#today-slots", "Pause")
    refute has_element?(view, "a#slot-#{ctx.cg.id}-#{p7.id}")

    view |> element("#slot-#{ctx.cg.id}-#{ctx.p1.id}") |> render_click()
    assert has_element?(view, "#record-roll", "Modifier l'appel")
    assert has_element?(view, "#roll-footer", "Appel enregistré")
  end

  test "Ma journée records the selected slot's roll call in place", %{conn: conn} = ctx do
    {:ok, view, _} = live(conn, ~p"/school/today?#{[slot: "#{ctx.cg.id}-#{ctx.p2.id}"]}")

    assert has_element?(view, "#record-roll", "Valider l'appel")
    assert has_element?(view, "#roll-counts", "0 retard")
    view |> element("#att-#{ctx.e.id}-late") |> render_click()
    assert has_element?(view, "#roll-counts", "1 retard")
    view |> element("#record-roll") |> render_click()

    assert has_element?(view, "#record-roll", "Modifier l'appel")
    assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p2.id}") |> render() =~ "Appel fait"
  end

  test "Ma journée keeps the unsaved roll on the phone and takes it back after a reconnect",
       %{conn: conn} = ctx do
    path = ~p"/school/today?#{[slot: "#{ctx.cg.id}-#{ctx.p2.id}"]}"
    {:ok, view, _} = live(conn, path)
    view |> element("#att-#{ctx.e.id}-late") |> render_click()
    assert_push_event(view, "roll-draft:save", %{key: key, draft: draft})

    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#roll-counts", "0 retard")

    render_hook(view, "restore_draft", %{
      "key" => key,
      "draft" => draft |> Jason.encode!() |> Jason.decode!()
    })

    assert has_element?(view, "#roll-counts", "1 retard")
    assert has_element?(view, "#roll-draft-restored")

    view |> element("#record-roll") |> render_click()
    assert_push_event(view, "roll-draft:clear", %{key: ^key})
    assert roll_status(ctx.scope, ctx.cg, ctx.p2, ctx.e) == :late
  end

  # A2: Cours 2 and Cours 3 are the same lesson back to back; Cours 1 is already taken.
  defp place_third_hour(ctx) do
    [_, _, p3 | _] = ctx.scope |> Attendance.list_periods() |> Enum.filter(&(&1.kind == :lesson))

    tc =
      ctx.scope
      |> Curriculum.list_assignments_for_user(
        Organization.current_academic_year(ctx.scope),
        ctx.scope.current_user
      )
      |> hd()

    {:ok, _} =
      Timetabling.place_slot(ctx.scope, ctx.cg, %{
        day: :monday,
        period_id: p3.id,
        teaching_context_id: tc.id
      })

    p3
  end

  defp roll_status(scope, cg, period, e) do
    %{students: students} = Attendance.period_roll(scope, cg, period, @today)
    Enum.find(students, &(&1.enrollment_id == e.id)).status
  end

  test "Ma journée: the first of two hours offers to record the second too",
       %{conn: conn} = ctx do
    p3 = place_third_hour(ctx)
    {:ok, view, _} = live(conn, ~p"/school/today?#{[slot: "#{ctx.cg.id}-#{ctx.p2.id}"]}")

    assert has_element?(view, "#record-following[aria-checked=true]", "2e heure")
    # prefilled from Cours 1, where Awa was absent
    assert has_element?(view, "#roll-counts", "1 absent")
    view |> element("#record-roll") |> render_click()

    assert has_element?(view, "#roll-footer", "pour 2 heures")
    assert roll_status(ctx.scope, ctx.cg, ctx.p2, ctx.e) == :absent
    assert roll_status(ctx.scope, ctx.cg, p3, ctx.e) == :absent
    assert view |> element("#slot-#{ctx.cg.id}-#{p3.id}") |> render() =~ "Appel fait"
  end

  test "Ma journée: a late at the first hour is present at the second", %{conn: conn} = ctx do
    p3 = place_third_hour(ctx)
    {:ok, view, _} = live(conn, ~p"/school/today?#{[slot: "#{ctx.cg.id}-#{ctx.p2.id}"]}")

    # Awa is prefilled absent from Cours 1; make her late at Cours 2 instead
    view |> element("#att-#{ctx.e.id}-late") |> render_click()
    view |> element("#record-roll") |> render_click()

    assert has_element?(view, "#roll-footer", "pour 2 heures")
    assert roll_status(ctx.scope, ctx.cg, ctx.p2, ctx.e) == :late
    assert roll_status(ctx.scope, ctx.cg, p3, ctx.e) == :present
  end

  test "Ma journée: a second hour taken meanwhile is left alone at save time",
       %{conn: conn} = ctx do
    p3 = place_third_hour(ctx)
    {:ok, view, _} = live(conn, ~p"/school/today?#{[slot: "#{ctx.cg.id}-#{ctx.p2.id}"]}")
    assert has_element?(view, "#record-following[aria-checked=true]")

    # another device records Cours 3 while this page is open
    tc =
      ctx.scope
      |> Curriculum.list_assignments_for_user(
        Organization.current_academic_year(ctx.scope),
        ctx.scope.current_user
      )
      |> hd()

    {:ok, _} = Attendance.record_period(ctx.scope, ctx.cg, p3, tc, @today, [{ctx.e.id, :present}])

    view |> element("#record-roll") |> render_click()
    refute has_element?(view, "#roll-footer", "pour 2 heures")
    assert roll_status(ctx.scope, ctx.cg, p3, ctx.e) == :present
  end

  test "Ma journée: unchecked, only the first hour is written", %{conn: conn} = ctx do
    p3 = place_third_hour(ctx)
    {:ok, view, _} = live(conn, ~p"/school/today?#{[slot: "#{ctx.cg.id}-#{ctx.p2.id}"]}")

    view |> element("#record-following") |> render_click()
    assert has_element?(view, "#record-following[aria-checked=false]")
    view |> element("#record-roll") |> render_click()

    refute has_element?(view, "#roll-footer", "pour 2 heures")
    assert roll_status(ctx.scope, ctx.cg, ctx.p2, ctx.e) == :absent
    assert roll_status(ctx.scope, ctx.cg, p3, ctx.e) == nil
  end

  test "Ma journée: a second hour already taken is not offered", %{conn: conn} = ctx do
    p3 = place_third_hour(ctx)

    tc =
      ctx.scope
      |> Curriculum.list_assignments_for_user(
        Organization.current_academic_year(ctx.scope),
        ctx.scope.current_user
      )
      |> hd()

    {:ok, _} = Attendance.record_period(ctx.scope, ctx.cg, p3, tc, @today, [{ctx.e.id, :present}])

    {:ok, view, _} = live(conn, ~p"/school/today?#{[slot: "#{ctx.cg.id}-#{ctx.p2.id}"]}")
    refute has_element?(view, "#record-following")
  end

  test "Ma journée: a combined course is one lesson, its next period « mêmes classes »",
       %{conn: conn} = ctx do
    {:ok, cg_b} =
      Enrollment.create_class_group(ctx.scope, Organization.current_academic_year(ctx.scope), %{
        label: "6e B",
        level: "6ème"
      })

    {:ok, cg_b} = Enrollment.set_paper_roll_call(ctx.scope, cg_b, false)
    {:ok, _} = Enrollment.add_student(ctx.scope, cg_b, %{full_name: "Bello", sex: :m})
    tc = ctx.cg.id |> Timetabling.list_for_class!(scope: ctx.scope) |> hd()

    tc =
      Ash.get!(TeacherAssistant.Academics.TeachingContext, tc.teaching_context_id,
        scope: ctx.scope
      )

    head = ctx.scope.current_user
    {:ok, tc_b} = Curriculum.assign_teacher(ctx.scope, cg_b, head, %{subject: "Maths"})
    {:ok, course} = Curriculum.combine_course(ctx.scope, [tc, tc_b])

    for p <- [ctx.p1, ctx.p2] do
      {:ok, _} =
        Timetabling.place_slot(ctx.scope, cg_b, %{
          day: :monday,
          period_id: p.id,
          teaching_context_id: tc_b.id
        })
    end

    {:ok, view, _} = live(conn, ~p"/school/today")

    first = view |> element("#slot-#{ctx.cg.id}-#{ctx.p1.id}") |> render()
    assert first =~ course.label
    assert first =~ "2 classes · 2 élèves"
    refute has_element?(view, "#slot-#{cg_b.id}-#{ctx.p1.id}")

    assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p2.id}") |> render() =~
             "mêmes classes · 2e heure"

    assert has_element?(view, "#my-day header", "2 cours aujourd'hui")
  end

  test "Ma journée: « À faire » counts the séquence's courses without an evaluation",
       %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/school/today")

    assert has_element?(
             view,
             "#todo-marks[href='/school/courses?f=marks']",
             "1 cours sans évaluation"
           )

    assert has_element?(view, "#sequence-panel", "Créer une évaluation")
  end

  test "Ma journée: a started séquence whose entry opens later shows the date, no « À faire »",
       %{conn: conn, scope: scope} do
    [seq | _] = Organization.list_sequences(scope, Organization.current_academic_year(scope))
    opens = Date.add(@today, 3)

    seq
    |> Ash.Changeset.for_update(:update, %{entry_opening_date: opens}, scope: scope)
    |> Ash.update!()

    {:ok, view, _} = live(conn, ~p"/school/today")

    assert has_element?(
             view,
             "#my-day-entry-opens",
             "saisie à partir du #{TeacherAssistantWeb.Dates.day_month(opens)}"
           )

    refute has_element?(view, "#my-day-eyebrow", "clôture des notes")
    refute has_element?(view, "#todo-marks")
  end

  test "Ma journée sends non-teachers to their space home", ctx do
    conn = conn_with_roles(ctx.school, ctx.scope, [:bursar])
    assert {:error, {:live_redirect, %{to: "/school/fees"}}} = live(conn, ~p"/school/today")
  end

  describe "roll call outside the timetable (spec 2026-11-12)" do
    # Clock: Monday 2025-09-15 13:00 WAT. The head's slots: p1 (done), p2 (missed).
    setup %{scope: scope, cg: cg, school: school} do
      lessons = scope |> Attendance.list_periods() |> Enum.filter(&(&1.kind == :lesson))
      [_p1, _p2, p3, _p4, _p5, p6, p7 | _] = lessons
      year = Organization.current_academic_year(scope)

      teacher_conn = fn roles ->
        member = TeacherAssistant.TeacherFixtures.member_scope_fixture(scope, %{roles: roles})

        conn =
          build_conn()
          |> Phoenix.ConnTest.init_test_session(%{})
          |> put_user_in_session(member.current_user)
          |> Plug.Conn.put_session(:workspace_id, school.id)

        {conn, %{member | current_academic_year: year}}
      end

      {conn_u, scope_u} = teacher_conn.([:teacher])
      {conn_v, scope_v} = teacher_conn.([:teacher])

      {:ok, tc_u} =
        Curriculum.assign_teacher(scope, cg, scope_u.current_user, %{subject: "Anglais"})

      {:ok, tc_v} = Curriculum.assign_teacher(scope, cg, scope_v.current_user, %{subject: "SVT"})

      %{
        p3: p3,
        p6: p6,
        p7: p7,
        conn_u: conn_u,
        scope_u: scope_u,
        tc_u: tc_u,
        conn_v: conn_v,
        scope_v: scope_v,
        tc_v: tc_v
      }
    end

    defp moved_path(cg_or_course, period, date \\ @today),
      do:
        ~p"/school/today?#{[class: cg_or_course, period: period.id, date: Date.to_iso8601(date)]}"

    test "« Autre cours maintenant » lists my classes and today's periods, future ones disabled",
         %{conn: conn} = ctx do
      {:ok, view, _} = live(conn, ~p"/school/today")
      assert has_element?(view, "#other-lesson", "Autre cours maintenant")

      view |> element("#other-lesson") |> render_click()
      assert_patch(view, ~p"/school/today?other=1")
      assert has_element?(view, "#other-lesson-form")
      assert has_element?(view, "#other-class option", "6e A")
      # Cours 6 (11:55) has started and is the last to: preselected; Cours 7 (13:30) has not.
      assert has_element?(view, "#other-period option[value='#{ctx.p6.id}'][selected]")
      assert has_element?(view, "#other-period option[value='#{ctx.p7.id}'][disabled]")
      refute has_element?(view, "#other-period option[value='#{ctx.p3.id}'][disabled]")
      assert has_element?(view, "#other-date option[value='2025-09-15'][selected]")

      tc_id =
        ctx.cg.id
        |> Timetabling.list_for_class!(scope: ctx.scope)
        |> hd()
        |> Map.get(:teaching_context_id)

      view
      |> form("#other-lesson-form", %{
        "class" => "ctx:#{tc_id}",
        "period" => ctx.p3.id,
        "date" => "2025-09-15"
      })
      |> render_submit()

      assert_patch(view, moved_path("ctx:#{tc_id}", ctx.p3))
      assert has_element?(view, "#roll-panel")
    end

    test "« Autre cours » sent with no hour (none started yet) asks for one instead of crashing",
         %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/school/today?other=1")

      # Every hour greyed out (before the first period): the browser sends no « period ».
      html = render_submit(view, "other_lesson", %{"date" => "2025-09-15"})

      assert html =~ "Choisissez une heure"
      assert has_element?(view, "#other-lesson-form")
    end

    test "a moved roll call is saved with its vacated slot and shows both in the timeline",
         %{conn: conn} = ctx do
      {:ok, view, _} = live(conn, moved_path(ctx.cg.id, ctx.p3))
      assert view |> element("#roll-panel") |> render() =~ "Cours déplacé"
      # p1 is done, so « À la place de » defaults to p2.
      assert has_element?(view, "#moved-from option[value='#{ctx.p2.id}'][selected]")
      refute has_element?(view, "#moved-from option[value='#{ctx.p1.id}']")

      view |> element("#att-#{ctx.e.id}-absent") |> render_click()
      view |> element("#record-roll") |> render_click()

      assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p3.id}") |> render() =~ "Déplacé"
      assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p3.id}") |> render() =~ "1 absent"
      assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p2.id}") |> render() =~ "déplacé à 09:10"
      assert has_element?(view, "#my-day header", "3 cours aujourd'hui")

      # « Annuler » the same day puts the vacated slot back.
      view |> element("#unmark-#{ctx.cg.id}-#{ctx.p2.id}") |> render_click()
      assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p2.id}") |> render() =~ "Non fait"
      refute has_element?(view, "#unmark-#{ctx.cg.id}-#{ctx.p2.id}")
    end

    test "a teacher without timetable sees Mes classes and takes a roll call", ctx do
      {:ok, view, _} = live(ctx.conn_v, ~p"/school/today")
      refute has_element?(view, "#no-lessons")
      assert has_element?(view, "#my-classes", "6e A")

      view |> element("#my-class-call-#{ctx.tc_v.id}") |> render_click()
      assert_patch(view, moved_path("ctx:#{ctx.tc_v.id}", ctx.p6))
      assert has_element?(view, "#roll-panel")
      refute has_element?(view, "#moved-from")

      view |> element("#record-roll") |> render_click()
      assert view |> element("#slot-#{ctx.cg.id}-#{ctx.p6.id}") |> render() =~ "Déplacé"
      refute has_element?(view, "#my-classes")
    end

    test "a key held by a colleague is refused with their name", ctx do
      {:ok, _} =
        Attendance.record_period(ctx.scope_u, ctx.cg, ctx.p3, ctx.tc_u, @today, [
          {ctx.e.id, :present}
        ])

      # Refused during mount: the page lands on /school/today with the sentence.
      assert {:error, {:live_redirect, %{to: "/school/today", flash: flash}}} =
               live(ctx.conn_v, moved_path(ctx.cg.id, ctx.p3))

      assert flash["error"] =~ "Un appel a déjà été fait pour 6e A à 09:10"
      assert flash["error"] =~ "Anglais"
    end

    test "a teacher with two subjects on one class records the one they picked",
         %{conn: conn} = ctx do
      {:ok, tc_phys} =
        Curriculum.assign_teacher(ctx.scope, ctx.cg, ctx.scope.current_user, %{
          subject: "Physique"
        })

      {:ok, view, _} = live(conn, ~p"/school/today?other=1")

      values =
        ~r/<option value="([^"]+)"/
        |> Regex.scan(view |> element("#other-class") |> render())
        |> Enum.map(fn [_, v] -> v end)

      assert length(Enum.uniq(values)) == length(values)
      assert "ctx:#{tc_phys.id}" in values

      {:ok, view, _} = live(conn, moved_path("ctx:#{tc_phys.id}", ctx.p3))
      view |> element("#record-roll") |> render_click()

      require Ash.Query

      assert [%{teaching_context_id: id}] =
               TeacherAssistant.Academics.AttendanceEntry
               |> Ash.Query.filter(period_id == ^ctx.p3.id and date == ^@today)
               |> Ash.read!(scope: ctx.scope)

      assert id == tc_phys.id
    end

    test "a combined course moves as one", %{conn: conn} = ctx do
      {:ok, cg_b} =
        Enrollment.create_class_group(ctx.scope, Organization.current_academic_year(ctx.scope), %{
          label: "6e B",
          level: "6ème"
        })

      {:ok, _} = Enrollment.add_student(ctx.scope, cg_b, %{full_name: "Bello", sex: :m})
      tc = ctx.cg.id |> Timetabling.list_for_class!(scope: ctx.scope) |> hd()

      tc =
        Ash.get!(TeacherAssistant.Academics.TeachingContext, tc.teaching_context_id,
          scope: ctx.scope
        )

      {:ok, tc_b} =
        Curriculum.assign_teacher(ctx.scope, cg_b, ctx.scope.current_user, %{subject: "Maths"})

      {:ok, course} = Curriculum.combine_course(ctx.scope, [tc, tc_b])

      {:ok, _} =
        Timetabling.place_slot(ctx.scope, cg_b, %{
          day: :monday,
          period_id: ctx.p2.id,
          teaching_context_id: tc_b.id
        })

      {:ok, view, _} = live(conn, moved_path("course:#{course.id}", ctx.p3))
      assert view |> element("#roll-panel") |> render() =~ course.label
      assert has_element?(view, "#moved-from option[value='#{ctx.p2.id}'][selected]")
      view |> element("#record-roll") |> render_click()

      assert %{students: [%{status: :present}]} =
               Attendance.period_roll(ctx.scope, cg_b, ctx.p3, @today)

      assert %{students: [%{status: :present}]} =
               Attendance.period_roll(ctx.scope, ctx.cg, ctx.p3, @today)

      require Ash.Query

      marked = fn ->
        TeacherAssistant.Academics.LessonNotHeld
        |> Ash.Query.filter(date == ^@today)
        |> Ash.read!(scope: ctx.scope)
        |> length()
      end

      assert marked.() == 2

      # « Annuler » on the combined row clears both member classes.
      view |> element("#unmark-#{ctx.cg.id}-#{ctx.p2.id}") |> render_click()
      assert marked.() == 0
    end
  end

  describe "Aujourd'hui with lessons outside the timetable (spec 2026-11-12)" do
    setup %{scope: scope, cg: cg} do
      lessons = scope |> Attendance.list_periods() |> Enum.filter(&(&1.kind == :lesson))
      [_p1, _p2, p3 | _] = lessons
      year = Organization.current_academic_year(scope)
      scope_u = TeacherAssistant.TeacherFixtures.member_scope_fixture(scope, %{roles: [:teacher]})

      {:ok, tc_u} =
        Curriculum.assign_teacher(scope, cg, scope_u.current_user, %{subject: "Anglais"})

      %{p3: p3, scope_u: %{scope_u | current_academic_year: year}, tc_u: tc_u}
    end

    test "a vacated slot reads its motive and is not offered to « Relancer »",
         %{conn: conn} = ctx do
      {:ok, _} = Attendance.mark_moved(ctx.scope, ctx.cg, ctx.p2, @today, ctx.p3)
      {:ok, view, _} = live(conn, ~p"/school/day")

      assert has_element?(view, "#roll-call-grid a[title*='Non assuré · déplacé à 09:10']")
      refute has_element?(view, "#missed-#{ctx.cg.id}-#{ctx.p2.id}")
      refute has_element?(view, "[id^='remind-']")
    end

    test "a moved lesson shows at its real period, with the slot it stands in for",
         %{conn: conn} = ctx do
      # U teaches 6e A at p2 (the head's slot); the head moved theirs to p3.
      {:ok, _} = Attendance.mark_moved(ctx.scope, ctx.cg, ctx.p2, @today, ctx.p3)

      {:ok, _} =
        Attendance.record_period(ctx.scope_u, ctx.cg, ctx.p2, ctx.tc_u, @today, [
          {ctx.e.id, :present}
        ])

      {:ok, view, _} = live(conn, ~p"/school/day")

      cell =
        view
        |> element(
          "#roll-call-grid a[href='/school/classes/#{ctx.cg.id}/attendance/#{ctx.p2.id}?date=2025-09-15']"
        )
        |> render()

      assert cell =~ "↷"
      assert cell =~ "Cours déplacé · Anglais"
      assert cell =~ "à la place de Maths"
      assert view |> element("#kpi-calls") |> render() =~ "2 / 2"
      assert has_element?(view, "#period-#{ctx.p2.id}", "1/1")
      refute has_element?(view, "[id^='remind-']")
    end
  end

  test "Aujourd'hui: KPIs, grid, « Relancer » and recent sanctions", %{conn: conn} = ctx do
    {:ok, _} = Discipline.add_sanction(ctx.scope, ctx.e, %{type: :avertissement, date: @today})
    {:ok, view, _} = live(conn, ~p"/school/day")

    assert view |> element("#to-absences") |> render() =~ "Absences à justifier · 1"
    assert view |> element("#kpi-calls") |> render() =~ "1 / 2"
    assert view |> element("#kpi-absents") |> render() =~ "1"
    assert view |> element("#kpi-to-justify") |> render() =~ "1"

    assert has_element?(view, "#calls-summary", "1 appel manquant aujourd'hui")
    assert has_element?(view, "#grid-#{ctx.cg.id}")
    # p1 done (1 absent, success), p2 finished without a roll call (error)
    grid = view |> element("#roll-call-grid") |> render()
    assert grid =~ "!"
    assert grid =~ "bg-error/15"
    assert grid =~ "bg-success/12"

    assert has_element?(
             view,
             "#roll-call-grid a[href='/school/classes/#{ctx.cg.id}/attendance/#{ctx.p2.id}?date=2025-09-15']"
           )

    # phone: the lessons of the day, each with its state, opening onto its classes
    assert has_element?(view, "#period-hero")
    assert has_element?(view, "#period-#{ctx.p1.id}", "1/1 · 1 abs.")
    assert has_element?(view, "#period-#{ctx.p2.id}", "0/1 à jour")

    assert has_element?(
             view,
             "#period-#{ctx.p2.id} a[href='/school/classes/#{ctx.cg.id}/attendance/#{ctx.p2.id}?date=2025-09-15']",
             "Appel non fait"
           )

    assert has_element?(view, "#missed-#{ctx.cg.id}-#{ctx.p2.id}")
    assert view |> element("#recent-sanctions") |> render() =~ "parents à notifier"
    assert has_element?(view, "#all-sanctions[href='/school/sanctions']")

    slot =
      ctx.cg.id
      |> Timetabling.list_for_class!(scope: ctx.scope)
      |> Enum.find(&(&1.period_id == ctx.p2.id))

    view |> element("#remind-#{slot.id}") |> render_click()
    assert has_element?(view, "#reminded-#{slot.id}")
    refute has_element?(view, "#remind-#{slot.id}")
  end

  test "Absences: inline justify with a precision, then the Justifiées tab",
       %{conn: conn} = ctx do
    row_id = "#{ctx.e.id}-2025-09-15"
    {:ok, view, _} = live(conn, ~p"/school/absences")

    assert view |> element("#row-#{row_id}") |> render() =~ "Aucun contact"
    view |> element("#open-#{row_id}") |> render_click()
    view |> element("#note-#{row_id}") |> render_change(%{"note" => "Certificat médical"})
    view |> element("#justify-#{row_id}-famille") |> render_click()
    refute has_element?(view, "#row-#{row_id}")

    [entry] =
      TeacherAssistant.Academics.AttendanceEntry
      |> Ash.read!(scope: ctx.scope)
      |> Enum.filter(&(&1.status == :absent))

    assert entry.justification_note == "Certificat médical"

    {:ok, view, _} = live(conn, ~p"/school/absences?filter=justified")
    assert view |> element("#row-#{row_id}") |> render() =~ "Raison familiale"
  end

  test "Absences: class and period filters live in the URL", %{conn: conn} = ctx do
    row_id = "#{ctx.e.id}-2025-09-15"
    {:ok, view, _} = live(conn, ~p"/school/absences")

    view
    |> element("#absence-filters")
    |> render_change(%{"period" => "today", "class" => ctx.cg.id})

    assert_patch(view, ~p"/school/absences?filter=unjustified&class=#{ctx.cg.id}&period=today")
    assert has_element?(view, "#row-#{row_id}")
    assert view |> element("#absences-footer") |> render() =~ "1 sur 1"
  end

  test "Absences: « Au-delà du seuil » lists the students over the threshold",
       %{conn: conn} = ctx do
    {:ok, profile} = TeacherAssistant.Accounts.fetch_school_profile(ctx.scope)

    {:ok, _} =
      profile
      |> Ash.Changeset.for_update(:update_school_life, %{absence_alert_hours: 1},
        scope: ctx.scope
      )
      |> Ash.update()

    row_id = "#{ctx.e.id}-2025-09-15"
    {:ok, view, _} = live(conn, ~p"/school/absences")
    assert has_element?(view, "#absences header", "seuil d'alerte 1 h injustifiée")
    assert view |> element("#filter-flagged") |> render() =~ ~r/Au-delà du seuil.*0/s

    # 2 periods missed: 1 h 40 unjustified, over the 1 h threshold.
    {:ok, _} =
      Attendance.record_period(ctx.scope, ctx.cg, ctx.p2, nil, @today, [{ctx.e.id, :absent}])

    {:ok, view, _} = live(conn, ~p"/school/absences?filter=flagged")
    assert has_element?(view, "#filter-flagged[aria-current]")
    assert view |> element("#filter-flagged") |> render() =~ ~r/Au-delà du seuil.*1/s
    # the badge is the séquence's unjustified hours, in red over the threshold
    assert has_element?(view, "#hours-#{row_id}.badge-error", "1,7 h")
    # the day reads by lessons, not clock times
    assert view |> element("#row-#{row_id}") |> render() =~ "cours 1 à 2"

    assert has_element?(
             view,
             "#row-#{row_id} a[href='/school/students/#{ctx.e.student_id}']"
           )
  end

  test "Absences: Maladie / Famille / Autre… on every row; Autre… opens the other reasons",
       %{conn: conn} = ctx do
    row_id = "#{ctx.e.id}-2025-09-15"

    {:ok, _} =
      Enrollment.add_guardian(ctx.scope, ctx.e.student, %{
        full_name: "Jean",
        relationship: :pere,
        phone: "677123456"
      })

    {:ok, view, _} = live(conn, ~p"/school/absences")
    assert has_element?(view, "#justify-#{row_id}-maladie")
    assert has_element?(view, "#justify-#{row_id}-famille")
    assert has_element?(view, "#call-#{row_id}[href='tel:677123456']")
    refute has_element?(view, "#justify-#{row_id}-convocation")

    view |> element("#open-#{row_id}", "Autre") |> render_click()
    assert has_element?(view, "#justify-#{row_id}-convocation")
    assert has_element?(view, "#justify-#{row_id}-autre")

    view |> element("#justify-#{row_id}-maladie") |> render_click()
    refute has_element?(view, "#row-#{row_id}")
  end

  test "the surveillant's menu counts missed roll calls and unjustified absences", ctx do
    conn = conn_with_roles(ctx.school, ctx.scope, [:discipline_master])
    {:ok, view, _} = live(conn, ~p"/school/day")

    # p2's roll call is missed; Awa's absence at p1 is not justified
    assert view |> element("#nav-school-day .badge") |> render() =~ "1"
    assert view |> element("#nav-school-absences .badge") |> render() =~ "1"
  end

  test "school-life screens need the conduct axis", ctx do
    conn = conn_with_roles(ctx.school, ctx.scope, [:teacher])
    assert {:error, {:live_redirect, _}} = live(conn, ~p"/school/day")
    assert {:error, {:live_redirect, _}} = live(conn, ~p"/school/absences")
  end

  test "the discipline page marks parents notified", %{conn: conn} = ctx do
    {:ok, s} = Discipline.add_sanction(ctx.scope, ctx.e, %{type: :blame, date: @today})
    {:ok, view, _} = live(conn, ~p"/school/classes/#{ctx.cg.id}/discipline")

    view |> element("#notify-parents-#{s.id}") |> render_click()
    assert view |> element("#parents-#{s.id}") |> render() =~ "Parents notifiés le 2025-09-15"
  end

  test "on a holiday both day views say so and expect no roll call (spec J1)",
       %{conn: conn} = ctx do
    year = Organization.current_academic_year(ctx.scope)

    {:ok, _} =
      Organization.create_holiday(ctx.scope, year, %{
        label: "Journée pédagogique",
        start_date: @today,
        end_date: @today
      })

    {:ok, _view, html} = live(conn, ~p"/school/day")
    assert html =~ "Jour férié : Journée pédagogique"

    {:ok, _view, html} = live(conn, ~p"/school/today")
    assert html =~ "Jour férié : Journée pédagogique"
  end

  test "Absences shows « Délai dépassé »", %{conn: conn} = ctx do
    {:ok, profile} = TeacherAssistant.Accounts.fetch_school_profile(ctx.scope)

    {:ok, _} =
      profile
      |> Ash.Changeset.for_update(:update_school_life, %{justification_deadline_days: 1},
        scope: ctx.scope
      )
      |> Ash.update()

    # Thursday 11 Sept: Fri 12, Sat 13 and Mon 15 are 3 lesson days later.
    {:ok, _} =
      Attendance.record_period(ctx.scope, ctx.cg, ctx.p1, nil, ~D[2025-09-11], [
        {ctx.e.id, :absent}
      ])

    {:ok, view, _} = live(conn, ~p"/school/absences")
    assert view |> element("#row-#{ctx.e.id}-2025-09-11") |> render() =~ "Délai dépassé"
    refute view |> element("#row-#{ctx.e.id}-2025-09-15") |> render() =~ "Délai dépassé"
  end

  describe "paper roll call (spec 2026-10-28)" do
    setup %{scope: scope, cg: cg} do
      {:ok, cg} = Enrollment.set_paper_roll_call(scope, cg, true)
      %{cg: cg}
    end

    test "Aujourd'hui: an untaken paper lesson waits « sur feuille », not missed",
         %{conn: conn} = ctx do
      {:ok, view, _} = live(conn, ~p"/school/day")

      refute has_element?(view, "#missed-#{ctx.cg.id}-#{ctx.p2.id}")
      assert has_element?(view, "#paper-#{ctx.cg.id}-#{ctx.p2.id}", "sur feuille · à saisir")
      assert has_element?(view, "#paper-#{ctx.cg.id}-#{ctx.p2.id} button", "Relancer")
      assert has_element?(view, "#grid-legend", "Sur feuille")
      assert has_element?(view, "#grid-legend", "Non assuré")
      assert has_element?(view, "#kpi-calls", "1 sur feuille")
      assert has_element?(view, "#calls-summary", "1 appel sur feuille, à saisir")
      assert has_element?(view, ~s(#print-all-sheets[href="/school/roll-sheets/print"]))

      # phone: a paper lesson opens the class's roll sheet
      assert has_element?(
               view,
               ~s(#period-#{ctx.p2.id} a[href="/school/classes/#{ctx.cg.id}/roll-sheet"]),
               "Sur feuille"
             )

      assert has_element?(
               view,
               ~s(#grid-#{ctx.cg.id} a[href="/school/classes/#{ctx.cg.id}/roll-sheet"])
             )

      view |> element("#paper-#{ctx.cg.id}-#{ctx.p2.id} button", "Relancer") |> render_click()
      assert render(view) =~ "Relancé ✓"
    end

    test "the dashboard counts app and paper roll calls apart", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/school")
      assert has_element?(view, "#kpi-calls", "1 appel dans l'app · 1 sur feuille")

      assert has_element?(
               view,
               "#todo-paper a[href='/school/day']",
               "1 appel sur feuille à reporter"
             )
    end

    test "Ma journée: a paper lesson is not a red « non fait »", %{conn: conn} = ctx do
      {:ok, view, _} = live(conn, ~p"/school/today")
      slot = view |> element("#slot-#{ctx.cg.id}-#{ctx.p2.id}") |> render()

      refute slot =~ "Non fait"
      assert slot =~ "Sur feuille"
    end

    test "the register switches paper roll call; a teacher sees no switch", %{conn: conn} = ctx do
      {:ok, view, _} = live(conn, ~p"/school/classes/#{ctx.cg.id}/register")
      view |> element("#paper-roll-call-toggle") |> render_click()

      {:ok, cg} = Enrollment.fetch_owned_class_group(ctx.scope, ctx.cg.id)
      refute cg.paper_roll_call

      teacher_conn = conn_with_roles(ctx.school, ctx.scope, [:teacher])

      case live(teacher_conn, ~p"/school/classes/#{ctx.cg.id}/register") do
        {:ok, view, _} -> refute has_element?(view, "#paper-roll-call-toggle")
        {:error, _redirect} -> :ok
      end
    end

    test "the settings switch every class off at once", %{conn: conn} = ctx do
      {:ok, view, _} = live(conn, ~p"/school/settings/school-life")

      assert view |> element("#paper-all-off") |> render_click() =~ "Réglage enregistré."

      {:ok, cg} = Enrollment.fetch_owned_class_group(ctx.scope, ctx.cg.id)
      refute cg.paper_roll_call
    end
  end
end
