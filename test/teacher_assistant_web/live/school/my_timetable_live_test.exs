defmodule TeacherAssistantWeb.School.MyTimetableLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias TeacherAssistant.Enrollment
  alias TeacherAssistant.Curriculum
  alias TeacherAssistant.Attendance
  alias TeacherAssistant.Timetabling
  alias TeacherAssistant.Accounts
  alias TeacherAssistant.Organization

  setup :register_and_log_in_user

  setup %{conn: conn, actor: head} do
    {:ok, school} =
      Organization.create_school(%TeacherAssistant.Scope{current_user: head}, %{name: "Lycée T"})

    scope = school_scope(head, school)

    {:ok, year} =
      Organization.create_academic_year(scope, %{
        name: "2025-2026",
        start_date: ~D[2025-09-08],
        end_date: ~D[2026-07-31],
        active: true
      })

    {:ok, cg} = Enrollment.create_class_group(scope, year, %{label: "6e A", level: "6ème"})
    {:ok, tc} = Curriculum.assign_teacher(scope, cg, head, %{subject: "Maths"})

    :ok = Attendance.build_default_periods(scope)
    period = Attendance.list_periods(scope) |> Enum.find(&(&1.kind == :lesson))

    {:ok, _slot} =
      Timetabling.place_slot(scope, cg, %{
        day: :monday,
        period_id: period.id,
        teaching_context_id: tc.id
      })

    conn = Plug.Conn.put_session(conn, :workspace_id, school.id)

    %{
      conn: conn,
      school: school,
      year: year,
      cg: cg,
      tc: tc,
      period: period,
      head: head
    }
  end

  test "a teacher with placed slots sees class + subject in their cell", %{
    conn: conn,
    cg: cg,
    period: period
  } do
    {:ok, view, html} = live(conn, ~p"/school/timetable/me")

    assert html =~ "Mon emploi du temps"
    assert html =~ period.label

    # The desktop grid gives each period its hours.
    hours =
      Calendar.strftime(period.start_time, "%H:%M") <>
        "–" <> Calendar.strftime(period.end_time, "%H:%M")

    assert has_element?(view, "#period-time-#{period.id}", hours)
    assert html =~ "Lundi"
    assert html =~ "Samedi"
    assert html =~ cg.label
    assert html =~ "Maths"
  end

  test "a member who teaches nothing sees an empty grid and empty state", %{
    school: school,
    head: head
  } do
    member = TeacherAssistant.TeacherFixtures.user_fixture()

    {:ok, inv} =
      Accounts.invite_member(school_scope(head, school), %{
        email: to_string(member.email),
        roles: [:teacher]
      })

    {:ok, _} =
      Accounts.accept_invitation(%TeacherAssistant.Scope{current_user: member}, inv.token)

    conn =
      Phoenix.ConnTest.build_conn()
      |> Phoenix.ConnTest.init_test_session(%{})
      |> put_user_in_session(member)
      |> Plug.Conn.put_session(:workspace_id, school.id)

    {:ok, _view, html} = live(conn, ~p"/school/timetable/me")

    refute html =~ "Maths"
    assert html =~ "vide" or html =~ "empty" or html =~ "aucun" or html =~ "Aucun"
  end

  test "a non-school scope is redirected to /school", %{} do
    other = TeacherAssistant.TeacherFixtures.user_fixture()

    conn =
      Phoenix.ConnTest.build_conn()
      |> Phoenix.ConnTest.init_test_session(%{})
      |> put_user_in_session(other)

    assert {:error, {:live_redirect, %{to: "/school"}}} =
             live(conn, ~p"/school/timetable/me")
  end

  test "a teacher with a clash sees both lessons in the cell (spec J4)", %{
    conn: conn,
    year: year,
    period: period,
    head: head,
    school: school
  } do
    scope = school_scope(head, school)
    {:ok, cg_b} = Enrollment.create_class_group(scope, year, %{label: "6e B", level: "6ème"})
    {:ok, tc_b} = Curriculum.assign_teacher(scope, cg_b, head, %{subject: "Maths"})

    {:ok, _} =
      Timetabling.place_slot(scope, cg_b, %{
        day: :monday,
        period_id: period.id,
        teaching_context_id: tc_b.id
      })

    {:ok, view, _html} = live(conn, ~p"/school/timetable/me")
    assert has_element?(view, "#cell-monday-#{period.id}", "6e A")
    assert has_element?(view, "#cell-monday-#{period.id}", "6e B")
    assert has_element?(view, "#cell-monday-#{period.id} .bg-error\\/15")
  end

  test "a combined course is one lesson, not a clash", %{
    conn: conn,
    year: year,
    period: period,
    head: head,
    school: school,
    tc: tc
  } do
    scope = school_scope(head, school)
    {:ok, cg_b} = Enrollment.create_class_group(scope, year, %{label: "6e B", level: "6ème"})
    {:ok, tc_b} = Curriculum.assign_teacher(scope, cg_b, head, %{subject: "Maths"})
    {:ok, course} = Curriculum.combine_course(scope, [tc, tc_b])

    {:ok, _} =
      Timetabling.place_slot(scope, cg_b, %{
        day: :monday,
        period_id: period.id,
        teaching_context_id: tc_b.id
      })

    {:ok, view, _html} = live(conn, ~p"/school/timetable/me?day=monday")
    assert has_element?(view, "#cell-monday-#{period.id}", "6e A, 6e B")
    refute has_element?(view, "#cell-monday-#{period.id} .bg-error\\/15")

    # phones: the day strip counts one lesson, shown once with its classes
    assert has_element?(view, "#day-tab-monday", "1 c.")
    assert has_element?(view, "#my-timetable-days li[id^='lesson-']", course.label)
    assert has_element?(view, "#my-timetable-days", "2 classes")
  end

  test "today's lessons carry their roll-call state (clock: Monday 13:00)", %{
    conn: conn,
    cg: cg,
    period: period,
    year: year,
    head: head,
    school: school
  } do
    scope = school_scope(head, school)
    :ok = Organization.build_default_calendar(scope, year)
    {:ok, _} = Enrollment.set_paper_roll_call(scope, cg, false)

    {:ok, view, _html} = live(conn, ~p"/school/timetable/me")
    assert has_element?(view, "#day-tab-monday[aria-selected='true']")
    # the first period is over and its roll call was not taken
    assert has_element?(
             view,
             "#lesson-call-#{cg.id}-#{period.id}[href^='/school/classes/#{cg.id}/attendance/#{period.id}']"
           )

    assert has_element?(view, "#lesson-#{cg.id}-#{period.id}.opacity-60")
  end

  # Same tags as « Ma journée » (spec 2026-11-12): a slot vacated for another hour says
  # where the lesson went.
  test "a lesson moved to another hour today reads « déplacé à … »", %{
    conn: conn,
    cg: cg,
    period: period,
    year: year,
    head: head,
    school: school
  } do
    scope = school_scope(head, school)
    :ok = Organization.build_default_calendar(scope, year)
    {:ok, _} = Enrollment.set_paper_roll_call(scope, cg, false)
    later = scope |> Attendance.list_periods() |> Enum.filter(&(&1.kind == :lesson)) |> Enum.at(2)
    {:ok, _} = Attendance.mark_moved(scope, cg, period, ~D[2025-09-15], later)

    {:ok, view, _html} = live(conn, ~p"/school/timetable/me")

    assert has_element?(
             view,
             "#lesson-#{cg.id}-#{period.id}",
             "Non assuré · déplacé à #{Calendar.strftime(later.start_time, "%H:%M")}"
           )
  end

  describe "weekly load header" do
    setup %{tc: tc, head: head, school: school} do
      scope = school_scope(head, school)

      tc
      |> Ash.Changeset.for_update(:update, %{weekly_hours: 14}, scope: scope)
      |> Ash.update!()

      %{scope: scope}
    end

    test "falls back to the school's service", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/school/timetable/me")

      assert has_element?(
               view,
               "#my-timetable-hours",
               "14 h par semaine · service attendu : 18 h"
             )
    end

    test "uses the teacher's own service when set", %{conn: conn, scope: scope, head: head} do
      member = Enum.find(Accounts.list_members(scope), &(&1.user_id == head.id))
      {:ok, _} = Accounts.set_member_service(scope, member, "12")
      {:ok, view, _} = live(conn, ~p"/school/timetable/me")

      assert has_element?(
               view,
               "#my-timetable-hours",
               "14 h par semaine · service attendu : 12 h"
             )
    end
  end

  test "Timetabling.teacher_service/2 without a year is empty", %{head: head, school: school} do
    scope = %{school_scope(head, school) | current_academic_year: nil}
    assert Timetabling.teacher_service(scope, head) == %{load: 0, service: nil}
  end

  test "« Mon emploi du temps » shows the room under the subject", %{conn: conn} = ctx do
    scope = school_scope(ctx.head, ctx.school)
    {:ok, room} = Organization.create_room(scope, %{name: "Salle B12"})
    {:ok, _} = Enrollment.set_home_room(scope, ctx.cg, room.id)

    {:ok, _view, html} = live(conn, ~p"/school/timetable/me")
    assert html =~ "Salle B12"
  end
end
