defmodule TeacherAssistant.Academics.TypedAbsenceOverviewTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{Attendance, Enrollment, Organization, TeacherFixtures}

  # 6e A typed per séquence (Awa, Bilé), 6e B on the roll call, 5e A typed per trimester (Cyr).
  setup do
    head = TeacherFixtures.user_fixture()

    {:ok, ws} =
      Organization.create_school(%TeacherAssistant.Scope{current_user: head}, %{name: "L"})

    scope = school_scope(head, ws)
    :ok = TeacherFixtures.verify_school!(scope)
    scope = school_scope(head, ws)

    {:ok, year} =
      Organization.create_academic_year(scope, %{
        name: "2025-2026",
        start_date: ~D[2025-09-08],
        end_date: ~D[2026-07-31],
        active: true
      })

    scope = %{scope | current_academic_year: year}
    :ok = Organization.build_default_calendar(scope, year)
    [t1 | _] = Organization.list_terms(scope, year)
    [s1, s2 | _] = Enum.sort_by(t1.sequences, & &1.position_in_term)

    cg_a = class(scope, year, "6e A", "6ème", :typed_per_sequence, ["Awa", "Bilé"])
    cg_b = class(scope, year, "6e B", "6ème", :roll_call, ["Dio"])
    cg_5 = class(scope, year, "5e A", "5ème", :typed_per_term, ["Cyr"])

    %{scope: scope, year: year, t1: t1, s1: s1, s2: s2, cg_a: cg_a, cg_b: cg_b, cg_5: cg_5}
  end

  defp class(scope, year, label, level, source, names) do
    {:ok, cg} = Enrollment.create_class_group(scope, year, %{label: label, level: level})

    for name <- names,
        do: {:ok, _} = Enrollment.add_student(scope, cg, %{full_name: name, sex: :m})

    {:ok, cg} = Enrollment.set_absence_hours_source(scope, cg, source)
    cg
  end

  defp ids(scope, cg), do: Enum.map(Enrollment.list_roster(scope, cg), & &1.enrollment.id)

  defp row(rows, cg), do: Enum.find(rows, &(&1.class_group.id == cg.id))

  defp type_all(ctx, cg, period),
    do:
      :ok =
        Attendance.save_typed_absences(
          ctx.scope,
          cg,
          period,
          Map.new(ids(ctx.scope, cg), &{&1, "0"})
        )

  test "each typed class counts pupils still missing a figure; roll call has no count", ctx do
    [awa | _] = ids(ctx.scope, ctx.cg_a)
    :ok = Attendance.save_typed_absences(ctx.scope, ctx.cg_a, {:sequence, ctx.s1}, %{awa => "2"})

    rows = Attendance.typed_absence_overview(ctx.scope, ctx.s1)

    assert %{source: :typed_per_sequence, missing: 1, total: 2, period: {:sequence, s}} =
             row(rows, ctx.cg_a)

    assert s.id == ctx.s1.id
    assert %{source: :roll_call, missing: nil, total: nil, period: nil} = row(rows, ctx.cg_b)

    for %{period: period} = r when period != nil <- rows,
        do:
          assert(r.missing == Attendance.typed_absences_missing(ctx.scope, r.class_group, period))
  end

  test "a class typed per trimester counts the séquence's trimester", ctx do
    rows = Attendance.typed_absence_overview(ctx.scope, ctx.s2)
    assert %{period: {:trimester, term}, missing: 1, total: 1} = row(rows, ctx.cg_5)
    assert term.id == ctx.t1.id

    type_all(ctx, ctx.cg_5, {:trimester, ctx.t1})
    assert %{missing: 0} = row(Attendance.typed_absence_overview(ctx.scope, ctx.s2), ctx.cg_5)
  end

  test "a pupil who left before the séquence is not counted", ctx do
    [first | _] = Enrollment.list_roster(ctx.scope, ctx.cg_a)

    {:ok, _} =
      Enrollment.leave(ctx.scope, first.enrollment, %{
        departure_reason: :dropout,
        left_on: ctx.year.start_date
      })

    assert %{total: 1, missing: 1} =
             row(Attendance.typed_absence_overview(ctx.scope, ctx.s1), ctx.cg_a)
  end

  test "next_typed_class skips complete classes and wraps", ctx do
    type_all(ctx, ctx.cg_a, {:sequence, ctx.s1})
    # Class order: 6e A, 6e B (roll call), 5e A.
    assert %{class_group: next} = Attendance.next_typed_class(ctx.scope, ctx.s1, ctx.cg_a.id)
    assert next.id == ctx.cg_5.id

    type_all(ctx, ctx.cg_5, {:trimester, ctx.t1})
    assert Attendance.next_typed_class(ctx.scope, ctx.s1, ctx.cg_a.id) == nil

    {:ok, _} = Enrollment.add_student(ctx.scope, ctx.cg_a, %{full_name: "Eko", sex: :m})
    assert %{class_group: back} = Attendance.next_typed_class(ctx.scope, ctx.s1, ctx.cg_5.id)
    assert back.id == ctx.cg_a.id
    assert Attendance.next_typed_class(ctx.scope, ctx.s1, ctx.cg_a.id) == nil
  end

  test "rows follow the class list order", ctx do
    rows = Attendance.typed_absence_overview(ctx.scope, ctx.s1)

    assert Enum.map(rows, & &1.class_group.id) ==
             Enum.map(Enrollment.list_class_groups(ctx.scope, ctx.year), & &1.id)
  end
end
