defmodule TeacherAssistant.Academics.EntryProgressTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.Academics.EntryProgress
  alias TeacherAssistant.{Assessment, Curriculum, Enrollment, Organization}
  alias TeacherAssistant.TeacherFixtures

  setup do
    head = TeacherFixtures.user_fixture()

    {:ok, school} =
      Organization.create_school(%TeacherAssistant.Scope{current_user: head}, %{name: "Lycée F"})

    scope = school_scope(head, school)
    :ok = TeacherFixtures.verify_school!(scope)

    {:ok, year} =
      Organization.create_academic_year(scope, %{
        name: "2025-2026",
        start_date: ~D[2025-09-08],
        end_date: ~D[2026-07-31],
        active: true
      })

    :ok = Organization.build_default_calendar(scope, year)
    seq = scope |> Organization.list_sequences(year) |> List.first()

    {:ok, cg} = Enrollment.create_class_group(scope, year, %{label: "3e A", level: "3ème"})
    {:ok, cg2} = Enrollment.create_class_group(scope, year, %{label: "4e B", level: "4ème"})
    {:ok, empty_cg} = Enrollment.create_class_group(scope, year, %{label: "5e C", level: "5ème"})

    {:ok, s1} = Enrollment.add_student(scope, cg, %{full_name: "Awa", sex: :f})
    {:ok, s2} = Enrollment.add_student(scope, cg, %{full_name: "Bob", sex: :m})
    {:ok, s3} = Enrollment.add_student(scope, cg, %{full_name: "Carl", sex: :m})
    {:ok, t1} = Enrollment.add_student(scope, cg2, %{full_name: "Dina", sex: :f})

    english_teacher = TeacherFixtures.member_scope_fixture(scope).current_user

    {:ok, tc} = Curriculum.assign_teacher(scope, cg, head, %{subject: "Maths"})
    {:ok, _} = Curriculum.assign_teacher(scope, empty_cg, head, %{subject: "Maths"})
    {:ok, _} = Curriculum.assign_teacher(scope, cg, english_teacher, %{subject: "Anglais"})
    {:ok, _} = Curriculum.assign_teacher(scope, cg2, english_teacher, %{subject: "Anglais"})
    {:ok, tc_de} = Curriculum.assign_teacher(scope, cg2, head, %{subject: "Allemand"})

    {:ok, a1} = Assessment.create_assessment(scope, tc, seq, %{label: "Interro 1"})
    {:ok, a2} = Assessment.create_assessment(scope, tc, seq, %{label: "Devoir 1"})
    {:ok, de} = Assessment.create_assessment(scope, tc_de, seq, %{label: "Devoir 1"})
    :ok = Assessment.upsert_marks(scope, de, [%{student_id: t1.id, score: Decimal.new(12)}])

    %{
      head: scope,
      year: year,
      seq: seq,
      cg: cg,
      cg2: cg2,
      empty_cg: empty_cg,
      tc: tc,
      a1: a1,
      a2: a2,
      s1: s1,
      s2: s2,
      s3: s3,
      english_teacher: english_teacher
    }
  end

  defp cell(grid, cg, label) do
    %{key: key} = Enum.find(grid.subjects, &(&1.label == label)) || %{key: :missing}
    row = Enum.find(grid.rows, &(&1.class_group.id == cg.id))
    Map.get(row.cells, key)
  end

  defp mark(ctx, assessment, student, entry \\ %{score: Decimal.new(10)}) do
    :ok = Assessment.upsert_marks(ctx.head, assessment, [Map.put(entry, :student_id, student.id)])
  end

  defp make_optional(ctx) do
    :ok =
      Curriculum.update_coefficient_grid(ctx.head, %{
        "optional" => %{ctx.tc.subject_id => "true"}
      })
  end

  defp grid(ctx), do: Assessment.sequence_entry_grid(ctx.head, ctx.year, ctx.seq)

  test "pct = entered / (students taking × assessments), any status counts", ctx do
    mark(ctx, ctx.a1, ctx.s1)
    mark(ctx, ctx.a2, ctx.s1)
    mark(ctx, ctx.a1, ctx.s2, %{status: :absent})

    cell = cell(grid(ctx), ctx.cg, "Maths")
    assert {cell.entered, cell.expected, cell.pct} == {3, 6, 50}
    assert cell.assessments == ["Interro 1", "Devoir 1"]
    assert cell.teacher.id == ctx.head.current_user.id
    assert %DateTime{} = cell.last_entry_at
  end

  test "exempted students are not expected", ctx do
    make_optional(ctx)
    :ok = Curriculum.set_exemptions(ctx.head, ctx.tc, [ctx.s1.id, ctx.s2.id])

    for a <- [ctx.a1, ctx.a2], s <- [ctx.s1, ctx.s2], do: mark(ctx, a, s)

    cell = cell(grid(ctx), ctx.cg, "Maths")
    assert {cell.entered, cell.expected, cell.pct} == {4, 4, 100}
  end

  test "missing entries ignore exemptions, departures and every saved status", ctx do
    make_optional(ctx)
    :ok = Curriculum.set_exemptions(ctx.head, ctx.tc, [ctx.s1.id, ctx.s2.id])
    mark(ctx, ctx.a1, ctx.s1, %{status: :excused})
    mark(ctx, ctx.a2, ctx.s1, %{status: :absent})

    %{enrollment: enrollment} =
      Enum.find(Enrollment.list_roster(ctx.head, ctx.cg), &(&1.student.id == ctx.s2.id))

    {:ok, _} =
      Enrollment.leave(ctx.head, enrollment, %{
        departure_reason: :transfer,
        left_on: ctx.seq.start_date
      })

    entries = EntryProgress.missing_entries(ctx.head, ctx.year, ctx.seq, [ctx.tc])
    course = Map.fetch!(entries, ctx.tc.id)
    assert course.students == MapSet.new([ctx.s1.id])
    assert length(course.assessments) == 2
    assert Enum.all?(course.assessments, &(MapSet.size(&1.missing) == 0))
  end

  test "a mark of a student not taking the course is not counted", ctx do
    for a <- [ctx.a1, ctx.a2], s <- [ctx.s1, ctx.s2, ctx.s3], do: mark(ctx, a, s)

    # s3 moves to 4e B: their Maths marks in 3e A stay but no longer count.
    [%{enrollment: e3}] =
      ctx.head |> Enrollment.list_roster(ctx.cg) |> Enum.filter(&(&1.student.id == ctx.s3.id))

    {:ok, _} = Enrollment.transfer(ctx.head, e3, ctx.cg2)

    cell = cell(grid(ctx), ctx.cg, "Maths")
    assert {cell.entered, cell.expected, cell.pct} == {4, 4, 100}
  end

  test "a mark of a student who left before the séquence is not counted (A3, A7)", ctx do
    for a <- [ctx.a1, ctx.a2], s <- [ctx.s1, ctx.s2, ctx.s3], do: mark(ctx, a, s)

    [%{enrollment: e3}] =
      ctx.head |> Enrollment.list_roster(ctx.cg) |> Enum.filter(&(&1.student.id == ctx.s3.id))

    {:ok, _} =
      Enrollment.leave(ctx.head, e3, %{departure_reason: :transfer, left_on: ctx.seq.start_date})

    cell = cell(grid(ctx), ctx.cg, "Maths")
    assert {cell.entered, cell.expected, cell.pct} == {4, 4, 100}
  end

  test "the grid reads no mark rows (A3)", ctx do
    for a <- [ctx.a1, ctx.a2], s <- [ctx.s1, ctx.s2], do: mark(ctx, a, s)

    assert count_queries(fn -> grid(ctx) end, "marks") == 0
    assert cell(grid(ctx), ctx.cg, "Maths").entered == 4
  end

  test "no assessment = 0 %, no course = nil cell, empty class = nil pct", ctx do
    grid = grid(ctx)
    assert cell(grid, ctx.cg, "Anglais").pct == 0
    assert cell(grid, ctx.cg, "Allemand") == nil
    assert cell(grid, ctx.cg2, "Allemand").pct == 100
    assert cell(grid, ctx.empty_cg, "Maths").pct == nil
    assert cell(grid, ctx.empty_cg, "Maths").expected == 0
  end

  test "pct rounds down: 119/120 is 99" do
    assert EntryProgress.pct(119, 120) == 99
    assert EntryProgress.pct(0, 0) == nil
  end

  test "KPIs: complete classes, late teachers grouped with their classes", ctx do
    mark(ctx, ctx.a1, ctx.s1)
    mark(ctx, ctx.a2, ctx.s1)
    mark(ctx, ctx.a1, ctx.s2, %{status: :absent})

    grid = grid(ctx)
    assert Enum.map(grid.subjects, & &1.label) |> Enum.sort() == ["Allemand", "Anglais", "Maths"]
    # level order: 5ème, 4ème, 3ème
    assert Enum.map(grid.rows, & &1.class_group.label) == ["5e C", "4e B", "3e A"]
    # 3e A: Maths 50, Anglais 0; 4e B: Anglais 0, Allemand 100; 5e C: nil (no students)
    assert grid.complete_classes == {0, 3}
    english = ctx.english_teacher.id
    head_id = ctx.head.current_user.id

    assert [%{teacher_id: ^english, courses: en}, %{teacher_id: ^head_id, courses: mine}] =
             Enum.sort_by(grid.late, &(&1.teacher_id != english))

    assert Enum.map(en, &{&1.class, &1.pct}) == [{"4e B", 0}, {"3e A", 0}]
    assert [%{subject: "Maths", class: "3e A", pct: 50}] = mine
    assert grid.late_teacher_count == 2

    assert grid.overall_pct == div(50 + 0 + 0 + 100, 4)
    assert grid.council_date == nil
  end

  test "council date is the séquence's term class council date", ctx do
    date = Date.add(ctx.seq.end_date, 7)

    {:ok, _} =
      ctx.seq.term
      |> Ash.Changeset.for_update(:update, %{class_council_date: date}, scope: ctx.head)
      |> Ash.update()

    unloaded = %{ctx.seq | term: %Ash.NotLoaded{field: :term, type: :relationship}}
    assert Assessment.sequence_entry_grid(ctx.head, ctx.year, unloaded).council_date == date
  end

  test "a class whose every course is complete counts as complete", ctx do
    {:ok, cg} = Enrollment.create_class_group(ctx.head, ctx.year, %{label: "6e A", level: "6ème"})
    {:ok, s} = Enrollment.add_student(ctx.head, cg, %{full_name: "Eva", sex: :f})

    {:ok, tc} =
      Curriculum.assign_teacher(ctx.head, cg, ctx.head.current_user, %{subject: "Maths"})

    {:ok, a} = Assessment.create_assessment(ctx.head, tc, ctx.seq, %{label: "Devoir 1"})
    mark(ctx, a, s)

    assert grid(ctx).complete_classes == {1, 4}
  end

  test "the number of queries does not grow with the number of classes", ctx do
    before = count_queries(fn -> grid(ctx) end)

    for n <- 1..3 do
      {:ok, cg} =
        Enrollment.create_class_group(ctx.head, ctx.year, %{label: "2nde #{n}", level: "2nde"})

      {:ok, s} = Enrollment.add_student(ctx.head, cg, %{full_name: "S#{n}", sex: :f})

      {:ok, tc} =
        Curriculum.assign_teacher(ctx.head, cg, ctx.head.current_user, %{subject: "Maths"})

      {:ok, a} = Assessment.create_assessment(ctx.head, tc, ctx.seq, %{label: "D"})
      mark(ctx, a, s)
    end

    assert count_queries(fn -> grid(ctx) end) == before
  end

  test "default_sequence picks the current, else last started, else first" do
    seqs = [seq(~D[2026-09-07], ~D[2026-10-02]), seq(~D[2026-10-05], ~D[2026-11-06])]
    assert EntryProgress.default_sequence(seqs, ~D[2026-09-20]) == hd(seqs)
    assert EntryProgress.default_sequence(seqs, ~D[2026-10-03]) == hd(seqs)
    assert EntryProgress.default_sequence(seqs, ~D[2026-10-10]) == List.last(seqs)
    assert EntryProgress.default_sequence(seqs, ~D[2026-12-10]) == List.last(seqs)
    assert EntryProgress.default_sequence(seqs, ~D[2026-08-01]) == hd(seqs)
    assert EntryProgress.default_sequence([], ~D[2026-08-01]) == nil
    # Without deadlines loaded, the marks default is the same.
    assert Assessment.default_sequence(seqs, ~D[2026-10-10]) == List.last(seqs)
  end

  test "the marks default is the séquence open for entry with the nearest deadline" do
    # Séquences 1–2 close on 13 Dec; séquence 3 started on 5 Dec but opens on 19 Jan.
    [s1, s2, s3] =
      seqs = [
        seq(~D[2026-09-07], ~D[2026-10-16], deadline: ~D[2026-12-13]),
        seq(~D[2026-10-19], ~D[2026-12-04], deadline: ~D[2026-12-13]),
        seq(~D[2026-12-05], ~D[2027-02-09], deadline: ~D[2027-02-20], opens: ~D[2027-01-19])
      ]

    assert Assessment.default_sequence(seqs, ~D[2026-12-13]) == s1
    earlier = %{s1 | grade_entry_deadline: ~D[2026-12-06]}
    assert Assessment.default_sequence([earlier, s2, s3], ~D[2026-12-10]) == s2
    # None open: the last one whose entry opened, not the one not open yet.
    assert Assessment.default_sequence(seqs, ~D[2026-12-20]) == s2
    assert Assessment.default_sequence(seqs, ~D[2027-01-19]) == s3
    # Before any opens: the first.
    assert Assessment.default_sequence(seqs, ~D[2026-09-01]) == s1

    # No opening date: a séquence opens on its start, and the older deadline goes first.
    [a, b] = [
      seq(~D[2026-09-07], ~D[2026-10-16], deadline: ~D[2026-10-23]),
      seq(~D[2026-10-19], ~D[2026-12-04], deadline: ~D[2026-12-11])
    ]

    assert Assessment.default_sequence([a, b], ~D[2026-10-20]) == a
    assert Assessment.default_sequence([a, b], ~D[2026-10-24]) == b
  end

  defp seq(from, to, opts \\ []),
    do: %TeacherAssistant.Academics.Sequence{
      start_date: from,
      end_date: to,
      grade_entry_deadline: Keyword.get(opts, :deadline, %Ash.NotLoaded{}),
      entry_opening_date: opts[:opens],
      id: Ecto.UUID.generate()
    }

  # Queries run by this process during `fun`; with `table`, only those reading it.
  defp count_queries(fun, table \\ nil) do
    ref = make_ref()
    parent = self()
    handler = "entry-progress-#{inspect(ref)}"
    needle = table && ~s(FROM "#{table}")

    :telemetry.attach(
      handler,
      [:teacher_assistant, :repo, :query],
      fn _event, _measurements, %{query: query}, _ ->
        if self() == parent and (is_nil(needle) or query =~ needle),
          do: send(parent, {ref, :query})
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler)
    end

    drain(ref, 0)
  end

  defp drain(ref, n) do
    receive do
      {^ref, :query} -> drain(ref, n + 1)
    after
      0 -> n
    end
  end

  describe "class_rate/4" do
    test "mean of the class's course cells over the séquences", ctx do
      [seq1, seq2 | _] = Organization.list_sequences(ctx.head, ctx.year)
      # 4e B: Allemand complete in S1 (100), Anglais without assessment (0); nothing in S2
      assert EntryProgress.class_rate(ctx.head, ctx.year, ctx.cg2, [seq1, seq2]) == 25
      assert EntryProgress.class_rate(ctx.head, ctx.year, ctx.cg2, [seq1]) == 50
    end

    test "nil when no cell has a %", ctx do
      {:ok, bare} =
        Enrollment.create_class_group(ctx.head, ctx.year, %{label: "6e Z", level: "6ème"})

      assert EntryProgress.class_rate(ctx.head, ctx.year, bare, [ctx.seq]) == nil
      # students-less class: its course cell has no %
      assert EntryProgress.class_rate(ctx.head, ctx.year, ctx.empty_cg, [ctx.seq]) == nil
    end
  end

  test "class_rates gives every class's rate in one pass", ctx do
    [seq1, seq2 | _] = Organization.list_sequences(ctx.head, ctx.year)
    rates = EntryProgress.class_rates(ctx.head, ctx.year, [seq1, seq2])

    for cg <- [ctx.cg, ctx.cg2, ctx.empty_cg] do
      assert Map.get(rates, cg.id) ==
               EntryProgress.class_rate(ctx.head, ctx.year, cg, [seq1, seq2])
    end

    assert rates[ctx.cg2.id] == 25
  end

  test "context_cells/4 matches the grid cell for each given context", ctx do
    mark(ctx, ctx.a1, ctx.s1)
    grid = EntryProgress.grid(ctx.head, ctx.year, ctx.seq)
    expected = cell(grid, ctx.cg, "Maths")
    cells = EntryProgress.context_cells(ctx.head, ctx.year, ctx.seq, [ctx.tc])

    assert cells[ctx.tc.id] == %{
             entered: expected.entered,
             expected: expected.expected,
             pct: expected.pct,
             assessments: length(expected.assessments)
           }

    assert cells[ctx.tc.id].entered == 1
    assert cells[ctx.tc.id].assessments >= 1
    assert map_size(cells) == 1
  end

  describe "teacher_summary/1 (the censeur's printed report)" do
    test "each teacher's rate is the mean of their courses; unfinished courses are listed", ctx do
      for st <- [ctx.s1, ctx.s2, ctx.s3], do: mark(ctx, ctx.a1, st)
      summary = EntryProgress.teacher_summary(grid(ctx))
      head_id = ctx.head.current_user.id

      head = Enum.find(summary, &(&1.teacher_id == head_id))
      english = Enum.find(summary, &(&1.teacher_id == ctx.english_teacher.id))

      # Maths 3e A 3/6 = 50 %, Allemand 4e B 1/1 = 100 %; Maths 5e C has no student.
      assert {head.pct, head.entered, head.expected} == {75, 4, 7}
      # Two measurable courses (Maths 5e C has no student), one up to date.
      assert {head.complete, head.measurable} == {1, 2}
      assert [%{class: "3e A", subject: "Maths", missing: 3, pct: 50, assessments: 2}] = head.late

      # No assessment at all: 0 % on both courses, nothing to count as missing yet.
      assert english.pct == 0
      assert [%{assessments: 0, missing: nil}, %{assessments: 0, missing: nil}] = english.late
      # In the grid's row order (the school's class order).
      rows =
        for r <- grid(ctx).rows, r.class_group.label in ["3e A", "4e B"], do: r.class_group.label

      assert Enum.map(english.late, & &1.class) == rows
    end

    test "a teacher whose every course is complete has no late course", ctx do
      for a <- [ctx.a1, ctx.a2], st <- [ctx.s1, ctx.s2, ctx.s3], do: mark(ctx, a, st)
      head_id = ctx.head.current_user.id

      head =
        ctx |> grid() |> EntryProgress.teacher_summary() |> Enum.find(&(&1.teacher_id == head_id))

      assert {head.pct, head.late} == {100, []}
    end
  end
end
