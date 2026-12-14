defmodule TeacherAssistantWeb.School.AbsenceHoursOverviewLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.{Attendance, Enrollment, Organization, TeacherFixtures}

  setup :register_and_log_in_user

  # c1 typed per séquence and complete, c2 per séquence with 1 of 2 typed, c3 per
  # trimester with nothing typed; every other class stays on the roll call.
  setup %{scope: scope, year: year} do
    scope = %{scope | current_academic_year: year}
    [c1, c2, c3, c4 | _] = Enrollment.list_class_groups(scope, year)
    [t1 | _] = Organization.list_terms(scope, year)
    [s1, s2 | _] = Enum.sort_by(t1.sequences, & &1.position_in_term)

    c1 = typed(scope, c1, :typed_per_sequence, ["Awa"])
    c2 = typed(scope, c2, :typed_per_sequence, ["Bilé", "Cyr"])
    c3 = typed(scope, c3, :typed_per_term, ["Dio"])
    [a] = ids(scope, c1)
    [b, _] = ids(scope, c2)
    :ok = Attendance.save_typed_absences(scope, c1, {:sequence, s1}, %{a => "0"})
    :ok = Attendance.save_typed_absences(scope, c2, {:sequence, s1}, %{b => "3"})

    %{scope: scope, c1: c1, c2: c2, c3: c3, c4: c4, t1: t1, s1: s1, s2: s2}
  end

  defp typed(scope, cg, source, names) do
    for name <- names,
        do: {:ok, _} = Enrollment.add_student(scope, cg, %{full_name: name, sex: :m})

    {:ok, cg} = Enrollment.set_absence_hours_source(scope, cg, source)
    cg
  end

  defp ids(scope, cg), do: Enum.map(Enrollment.list_roster(scope, cg), & &1.enrollment.id)

  defp path(seq), do: ~p"/school/absence-hours?seq=#{seq.id}"

  test "lists classes with their status and the done count", %{conn: conn} = ctx do
    {:ok, view, _} = live(conn, path(ctx.s1))

    assert view |> element("#overview-done") |> render() =~ "1 / 3"
    assert view |> element("#overview-row-#{ctx.c1.id}") |> render() =~ "✓"
    assert view |> element("#overview-row-#{ctx.c2.id}") |> render() =~ "1 / 2"
    assert view |> element("#overview-row-#{ctx.c3.id}") |> render() =~ "Trimestre 1"
    assert view |> element("#overview-row-#{ctx.c4.id}") |> render() =~ "appel"
    refute has_element?(view, "#overview-row-#{ctx.c4.id} a")
  end

  test "a class row opens its typing screen at the matching period", %{conn: conn} = ctx do
    {:ok, view, _} = live(conn, path(ctx.s2))

    seq_href =
      ~p"/school/classes/#{ctx.c2.id}/absence-hours?period=#{"seq:" <> ctx.s2.id}&from=#{ctx.s2.id}"

    trim_href =
      ~p"/school/classes/#{ctx.c3.id}/absence-hours?period=#{"trim:" <> ctx.t1.id}&from=#{ctx.s2.id}"

    assert has_element?(view, ~s|#overview-row-#{ctx.c2.id} a[href="#{seq_href}"]|)
    assert has_element?(view, ~s|#overview-row-#{ctx.c3.id} a[href="#{trim_href}"]|)
  end

  test "the séquence picker changes the period", %{conn: conn} = ctx do
    {:ok, view, _} = live(conn, path(ctx.s1))

    view |> form("#overview-seq-form", %{"seq" => ctx.s2.id}) |> render_change()

    assert_patch(view, path(ctx.s2))
    assert view |> element("#overview-row-#{ctx.c1.id}") |> render() =~ "0 / 1"
  end

  test "a teacher is refused", ctx do
    teacher = TeacherFixtures.member_scope_fixture(ctx.scope, %{roles: [:teacher]})

    conn =
      Phoenix.ConnTest.build_conn()
      |> Phoenix.ConnTest.init_test_session(%{})
      |> put_user_in_session(teacher.current_user)
      |> Plug.Conn.put_session(:workspace_id, ctx.workspace.id)

    assert {:error, {:live_redirect, %{to: "/school"}}} = live(conn, ~p"/school/absence-hours")
  end
end
