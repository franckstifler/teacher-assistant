defmodule TeacherAssistant.Academics.SchoolResultsTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{
    Assessment,
    Curriculum,
    Enrollment,
    Organization,
    ReportCards,
    TeacherFixtures
  }

  alias TeacherAssistant.Academics.{BulletinPublication, PassCounts, SchoolResults}

  setup do
    %{scope: scope, head_user: head} = TeacherFixtures.school_fixture()
    :ok = TeacherFixtures.verify_school!(scope)

    {:ok, year} =
      Organization.create_academic_year(scope, %{
        name: "Année du relevé",
        start_date: ~D[2025-09-08],
        end_date: ~D[2026-07-31],
        active: true
      })

    :ok = Organization.build_default_calendar(scope, year)
    [term | _] = Organization.list_terms(scope, year)
    [seq | _] = term.sequences
    a = class!(scope, head, year, seq, "6e Résultats A", "6ème", [{:f, 10}, {:m, 9}])
    b = class!(scope, head, year, seq, "6e Résultats B", "6ème", [{:f, 11}, {:m, 12}, {:f, nil}])

    {:ok, ungraded} =
      Enrollment.create_class_group(scope, year, %{label: "5e Sans notes", level: "5ème"})

    {:ok, _} =
      Enrollment.add_student(scope, ungraded, %{full_name: "Élève sans moyenne", sex: :m})

    %{scope: scope, head: head, year: year, term: term, seq: seq, a: a, b: b, ungraded: ungraded}
  end

  def handle_query(_event, _measurements, %{query: query}, {pid, ref}) do
    if self() == pid or pid in (Process.get(:"$callers") || []),
      do: send(pid, {:query, ref, query})
  end

  # The SQL of every query `fun` runs, and its result.
  defp capture_queries(fun) do
    ref = make_ref()
    id = "school-results-queries-#{inspect(ref)}"
    event = [:teacher_assistant, :repo, :query]
    :ok = :telemetry.attach(id, event, &__MODULE__.handle_query/4, {self(), ref})

    result =
      try do
        fun.()
      after
        :telemetry.detach(id)
      end

    {collect(ref, []), result}
  end

  defp collect(ref, queries) do
    receive do
      {:query, ^ref, query} -> collect(ref, [query | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end

  test "counts pupils, including exactly 10, in unequal classes and by sex", c do
    report = report!(c, {:sequence, c.seq})

    assert report.published_count == 0
    assert report.class_count == 3
    assert report.school.all == %{enrolled: 6, with_average: 4, passed: 3}
    assert report.school.f == %{enrolled: 3, with_average: 2, passed: 2}
    assert report.school.m == %{enrolled: 3, with_average: 2, passed: 1}
    refute report.unspecified?

    assert [sixth, fifth] = report.levels
    assert sixth.level == "6ème"
    assert sixth.counts.all == %{enrolled: 5, with_average: 4, passed: 3}
    assert fifth.counts.all == %{enrolled: 1, with_average: 0, passed: 0}

    assert class_row(report, c.a.class).counts.all == %{enrolled: 2, with_average: 2, passed: 1}
    assert class_row(report, c.b.class).counts.all == %{enrolled: 3, with_average: 2, passed: 2}
  end

  test "class figures match the class results in all three periods", c do
    for period <- [{:sequence, c.seq}, {:trimester, c.term}, {:annual, c.year}] do
      report = report!(c, period)
      {:draft, view} = ReportCards.class_view(c.scope, c.b.class, period)
      row = class_row(report, c.b.class)

      assert row.counts.all.enrolled == view.results.effectif
      assert row.counts.all.with_average == view.results.graded_count
      assert row.counts.all.passed / row.counts.all.with_average == view.results.pass_rate
      assert row.counts.f.passed / row.counts.f.with_average == view.results.by_sex.f.pass_rate
      assert row.counts.m.passed / row.counts.m.with_average == view.results.by_sex.m.pass_rate
    end
  end

  test "a published and a live row count what each class's Résultats page shows", c do
    {:ok, _} = TeacherFixtures.publish_trimester(c.scope, c.a.class, c.term)

    for period <- [{:sequence, c.seq}, {:trimester, c.term}, {:annual, c.year}],
        class <- [c.a.class, c.b.class] do
      report = report!(c, period)
      row = class_row(report, class)
      shown = ReportCards.results_and_roster(c.scope, class, period)

      assert row.source == shown.source
      assert row.counts == PassCounts.counts(PassCounts.pupils(shown.results, shown.roster))
      assert row.counts.all.enrolled == shown.results.effectif
      assert row.counts.all.with_average == shown.results.graded_count
    end

    # The class page's live figures are the report card's.
    for period <- [{:sequence, c.seq}, {:trimester, c.term}, {:annual, c.year}] do
      {:draft, view} = ReportCards.class_view(c.scope, c.b.class, period)
      shown = ReportCards.results_and_roster(c.scope, c.b.class, period)
      assert shown.source == :live
      assert shown.results == view.results
      assert Enum.map(shown.roster, & &1.student.id) == Enum.map(view.roster, & &1.student.id)
    end

    {:published, _pub, snapshot} =
      ReportCards.class_view(c.scope, c.a.class, {:trimester, c.term})

    shown = ReportCards.results_and_roster(c.scope, c.a.class, {:trimester, c.term})
    assert shown.source == :published
    assert shown.results == snapshot.results
  end

  test "reads a published class's pupils without loading its snapshot", c do
    {:ok, publication} = TeacherFixtures.publish_trimester(c.scope, c.a.class, c.term)

    assert publication.pupil_results ==
             PassCounts.pupils(publication.snapshot.results, publication.snapshot.roster)

    period = Organization.period_param({:trimester, c.term})

    {queries, {:ok, report}} =
      capture_queries(fn -> SchoolResults.build(c.scope, c.year, period) end)

    assert %{source: :published, counts: %{all: %{enrolled: 2, passed: 1}}} =
             class_row(report, c.a.class)

    refute Enum.any?(queries, &(&1 =~ ~s("snapshot")))
  end

  test "reads a fixed number of queries whatever the number of live classes", c do
    period = fn p -> Organization.period_param(p) end
    periods = [{:sequence, c.seq}, {:trimester, c.term}, {:annual, c.year}]

    count = fn ->
      for p <- periods do
        {queries, {:ok, _}} =
          capture_queries(fn -> SchoolResults.build(c.scope, c.year, period.(p)) end)

        length(queries)
      end
    end

    three_classes = count.()

    for i <- 1..7,
        do: class!(c.scope, c.head, c.year, c.seq, "6e Mesure #{i}", "6ème", [{:f, 12}, {:m, 8}])

    ten_classes = count.()
    assert ten_classes == three_classes
  end

  test "uses an issued snapshot for that class and period alongside live results", c do
    {:ok, _publication} = TeacherFixtures.publish_trimester(c.scope, c.a.class, c.term)
    [student | _] = c.a.students

    :ok =
      Assessment.upsert_marks(c.scope, c.a.assessment, [
        %{student_id: student.id, score: Decimal.new(8)}
      ])

    report = report!(c, {:trimester, c.term})
    assert report.published_count == 1
    assert %{source: :published, counts: %{all: %{passed: 1}}} = class_row(report, c.a.class)
    assert %{source: :live, counts: %{all: %{passed: 2}}} = class_row(report, c.b.class)
    assert report.school.all.passed == 3

    assert report!(c, {:sequence, c.seq}).school.all.passed == 2
    assert report!(c, {:annual, c.year}).school.all.passed == 2
  end

  test "uses the canonical enrolment for a transfer between a published and a live class", c do
    {:ok, _} = TeacherFixtures.publish_trimester(c.scope, c.a.class, c.term)
    [student | _] = c.a.students
    entry = Enum.find(Enrollment.list_roster(c.scope, c.a.class), &(&1.student.id == student.id))
    assert {:ok, _} = Enrollment.transfer(c.scope, entry.enrollment, c.b.class)

    report = report!(c, {:trimester, c.term})
    assert report.resolved_duplicate_count == 1
    assert report.unresolved_pupil_count == 0
    assert report.school.all == %{enrolled: 6, with_average: 3, passed: 2}
    assert class_row(report, c.a.class).counts.all.enrolled == 2
    assert class_row(report, c.b.class).counts.all.enrolled == 4
  end

  test "flags an unresolved duplicate and keeps an unspecified snapshot sex in the totals", c do
    {:draft, snapshot} = ReportCards.class_view(c.scope, c.a.class, {:trimester, c.term})
    [student | _] = c.a.students

    roster =
      Enum.map(snapshot.roster, fn row ->
        if row.student.id == student.id, do: put_in(row.student.sex, nil), else: row
      end)

    snapshot!(c, c.a.class, %{snapshot | roster: roster})
    report = report!(c, {:trimester, c.term})
    assert report.unspecified?
    assert report.school.unspecified == %{enrolled: 1, with_average: 1, passed: 1}

    # A legacy publication can retain a pupil before canonical records are repaired.
    {:draft, other} = ReportCards.class_view(c.scope, c.b.class, {:trimester, c.term})
    duplicate = Enum.find(roster, &(&1.student.id == student.id))
    snapshot!(c, c.b.class, %{other | roster: [duplicate | other.roster]})

    entry = Enum.find(Enrollment.list_roster(c.scope, c.a.class), &(&1.student.id == student.id))
    {:ok, moved} = Enrollment.transfer(c.scope, entry.enrollment, c.ungraded)

    {:ok, _left} =
      Enrollment.leave(c.scope, moved, %{departure_reason: :transfer, left_on: c.seq.start_date})

    report = report!(c, {:trimester, c.term})
    assert report.unresolved_pupil_count == 1
    assert report.resolved_duplicate_count == 0
    assert Enum.find(report.levels, &(&1.level == "6ème")).unresolved == 1
    assert Enum.find(report.levels, &(&1.level == "5ème")).unresolved == 0
  end

  test "requires an administrator of the current school and accepts only its active year", c do
    censeur = TeacherFixtures.member_scope_fixture(c.scope, %{roles: [:vice_principal]})
    teacher = TeacherFixtures.member_scope_fixture(c.scope)
    period = Organization.period_param({:sequence, c.seq})

    assert {:ok, _} = SchoolResults.build(censeur, c.year, period)
    assert {:error, :forbidden} = SchoolResults.build(teacher, c.year, period)

    other = TeacherFixtures.setup_complete_school_fixture()
    [foreign_sequence | _] = Organization.list_sequences(other.scope, other.year)
    foreign_period = Organization.period_param({:sequence, foreign_sequence})

    assert {:error, :invalid_period} = SchoolResults.build(c.scope, c.year, foreign_period)
    assert {:error, :invalid_period} = SchoolResults.build(c.scope, other.year, foreign_period)

    %{next: next} = TeacherFixtures.close_year!(c.scope, c.year)
    assert {:error, :invalid_period} = SchoolResults.build(c.scope, c.year, period)
    assert {:error, :invalid_period} = SchoolResults.build(c.scope, next, period)
  end

  defp class!(scope, head, year, seq, label, level, entries) do
    {:ok, class} = Enrollment.create_class_group(scope, year, %{label: label, level: level})
    {:ok, context} = Curriculum.assign_teacher(scope, class, head, %{subject: "Mathématiques"})
    {:ok, assessment} = Assessment.create_assessment(scope, context, seq, %{label: "Devoir 1"})

    students =
      Enum.map(Enum.with_index(entries, 1), fn {{sex, score}, i} ->
        {:ok, student} =
          Enrollment.add_student(scope, class, %{full_name: "Élève #{label} #{i}", sex: sex})

        if score,
          do:
            :ok =
              Assessment.upsert_marks(scope, assessment, [
                %{student_id: student.id, score: Decimal.new(score)}
              ])

        student
      end)

    %{class: class, assessment: assessment, students: students}
  end

  defp report!(c, period) do
    assert {:ok, report} = SchoolResults.build(c.scope, c.year, Organization.period_param(period))
    report
  end

  defp class_row(report, class) do
    report.levels |> Enum.flat_map(& &1.classes) |> Enum.find(&(&1.class.id == class.id))
  end

  defp snapshot!(c, class, snapshot) do
    BulletinPublication
    |> Ash.Changeset.for_create(
      :publish,
      %{
        class_group_id: class.id,
        academic_year_id: c.year.id,
        term_id: c.term.id,
        period_kind: :trimester,
        period_key: Organization.period_param({:trimester, c.term}),
        snapshot: snapshot
      },
      scope: c.scope
    )
    |> Ash.create!()
  end
end
