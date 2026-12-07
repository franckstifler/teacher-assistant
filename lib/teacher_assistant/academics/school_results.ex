defmodule TeacherAssistant.Academics.SchoolResults do
  @moduledoc "School and level totals derived from the pupil cohorts behind class results."

  require Ash.Query

  alias TeacherAssistant.{Assessment, Enrollment, Organization, ReportCards, Scope}

  alias TeacherAssistant.Academics.{
    AcademicYear,
    Appreciations,
    BulletinPublication,
    Reference,
    Student
  }

  alias TeacherAssistant.Academics.Enrollment, as: Enrolment

  @zero %{enrolled: 0, with_average: 0, passed: 0}
  @empty_counts Map.new([:all, :f, :m, :unspecified], &{&1, @zero})

  def build(%Scope{} = scope, %AcademicYear{id: id}, period_param) do
    with true <- ReportCards.can_publish?(scope) || {:error, :forbidden},
         %AcademicYear{id: ^id} = year <- Organization.current_academic_year(scope),
         {:ok, period} <- resolve_period(scope, year, period_param) do
      {:ok, report(scope, year, period)}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_period}
    end
  end

  def build(%Scope{} = scope, nil, _period_param) do
    if ReportCards.can_publish?(scope), do: {:error, :no_calendar}, else: {:error, :forbidden}
  end

  defp resolve_period(scope, year, nil) do
    case Assessment.default_sequence(Organization.list_sequences(scope, year), Reference.today()) do
      nil -> {:error, :no_calendar}
      sequence -> {:ok, {:sequence, sequence}}
    end
  end

  defp resolve_period(scope, year, param) do
    case Organization.resolve_period(scope, year, param) do
      nil -> {:error, :invalid_period}
      period -> {:ok, period}
    end
  end

  defp report(scope, year, period) do
    classes = Enrollment.list_class_groups(scope, year)
    rows = class_rows(scope, year, period, classes)
    groups = Enum.group_by(Enum.flat_map(rows, & &1.pupils), & &1.id)
    duplicates = for {id, [_, _ | _]} <- groups, do: id
    canonical = canonical_classes(scope, year, duplicates)
    {pupils, unresolved} = resolve_pupils(groups, canonical)
    pupils_by_level = Enum.group_by(pupils, & &1.level)
    unresolved_by_level = Enum.frequencies(Enum.flat_map(unresolved, & &1))

    levels =
      Enum.map(Enum.uniq_by(classes, & &1.level), fn class ->
        level = class.level

        %{
          level: level,
          counts: counts(Map.get(pupils_by_level, level, [])),
          unresolved: Map.get(unresolved_by_level, level, 0),
          classes: for(row <- rows, row.class.level == level, do: Map.drop(row, [:pupils]))
        }
      end)

    school = counts(pupils)

    %{
      period: period,
      school: school,
      levels: levels,
      published_count: Enum.count(rows, &(&1.source == :published)),
      class_count: length(classes),
      unresolved_pupil_count: length(unresolved),
      resolved_duplicate_count: length(duplicates) - length(unresolved),
      unspecified?: Enum.any?(rows, &(&1.counts.unspecified.enrolled > 0))
    }
  end

  defp class_rows(_scope, _year, _period, []), do: []

  defp class_rows(scope, year, period, classes) do
    ids = Enum.map(classes, & &1.id)
    published = published_snapshots(scope, year, period, ids)
    live_ids = Enum.reject(ids, &Map.has_key?(published, &1))
    roster = live_rosters(scope, period, live_ids)
    inputs = if live_ids == [], do: nil, else: live_inputs(scope, period)

    Enum.map(classes, fn class ->
      case Map.fetch(published, class.id) do
        {:ok, snapshot} ->
          students = Enum.map(snapshot.roster, & &1.student)
          class_row(class, :published, students, snapshot.results)

        :error ->
          students = Map.get(roster, class.id, [])
          results = live_results(scope, class, period, inputs, students)
          class_row(class, :live, students, results)
      end
    end)
  end

  defp published_snapshots(_scope, _year, {:sequence, _}, _ids), do: %{}

  defp published_snapshots(scope, year, period, ids) do
    period_key = Organization.period_param(period)

    BulletinPublication
    |> Ash.Query.filter(
      academic_year_id == ^year.id and class_group_id in ^ids and
        period_key == ^period_key and status == :published
    )
    |> Ash.Query.select([:class_group_id, :snapshot])
    |> Ash.read!(scope: scope)
    |> Map.new(&{&1.class_group_id, &1.snapshot})
  end

  defp live_rosters(_scope, _period, []), do: %{}

  defp live_rosters(scope, period, ids) do
    # Same as Enrollment's for_class_group and the class results page. Batch
    # the cohort across classes and fetch only the fields used for the counts.
    first_day = Organization.period_first_day(scope, period)
    student = Ash.Query.select(Student, [:sex])

    Enrolment
    |> Ash.Query.filter(class_group_id in ^ids and (is_nil(left_on) or left_on > ^first_day))
    |> Ash.Query.select([:class_group_id, :student_id])
    |> Ash.Query.load(student: student)
    |> Ash.read!(scope: scope)
    |> Enum.group_by(& &1.class_group_id, & &1.student)
  end

  defp live_inputs(scope, period) do
    %{
      rules: Assessment.grading_rules(scope),
      sequences: Organization.period_sequences(scope, period)
    }
  end

  defp live_results(_scope, _class, _period, _inputs, []), do: nil

  defp live_results(scope, class, {:sequence, _} = period, inputs, students) do
    Assessment.class_results_for_period(scope, class, period,
      inputs: %{rules: inputs.rules, students: students}
    )
  end

  defp live_results(scope, class, period, inputs, students) do
    period_inputs =
      scope
      |> Assessment.period_inputs(class, inputs.sequences, inputs.rules)
      |> Map.merge(%{sequences: inputs.sequences, students: students})

    Assessment.class_results_for_period(scope, class, period, inputs: period_inputs)
  end

  defp class_row(class, source, students, results) do
    averages = if results, do: results.per_student, else: %{}

    pupils =
      students
      |> Enum.uniq_by(& &1.id)
      |> Enum.map(fn student ->
        %{
          id: student.id,
          class_id: class.id,
          level: class.level,
          sex: sex_group(Map.get(student, :sex)),
          average: get_in(averages, [student.id, :moyenne_generale])
        }
      end)

    %{class: class, source: source, counts: counts(pupils), pupils: pupils}
  end

  defp canonical_classes(_scope, _year, []), do: %{}

  defp canonical_classes(scope, year, ids) do
    Enrolment
    |> Ash.Query.filter(academic_year_id == ^year.id and student_id in ^ids)
    |> Ash.Query.select([:student_id, :class_group_id])
    |> Ash.read!(scope: scope)
    |> Enum.group_by(& &1.student_id, & &1.class_group_id)
  end

  defp resolve_pupils(groups, canonical) do
    Enum.reduce(groups, {[], []}, fn
      {_id, [pupil]}, {pupils, unresolved} ->
        {[pupil | pupils], unresolved}

      {id, duplicates}, {pupils, unresolved} ->
        case Map.get(canonical, id) do
          [class_id] ->
            case Enum.find(duplicates, &(&1.class_id == class_id)) do
              nil -> {pupils, [levels_of(duplicates) | unresolved]}
              pupil -> {[pupil | pupils], unresolved}
            end

          _ ->
            {pupils, [levels_of(duplicates) | unresolved]}
        end
    end)
  end

  defp levels_of(pupils), do: pupils |> Enum.map(& &1.level) |> Enum.uniq()

  defp sex_group(sex) when sex in [:f, :m], do: sex
  defp sex_group(_), do: :unspecified

  defp counts(pupils) do
    pass_mark = Appreciations.pass_mark()

    Enum.reduce(pupils, @empty_counts, fn pupil, counts ->
      with_average = if is_nil(pupil.average), do: 0, else: 1

      passed =
        if with_average == 1 and Decimal.compare(pupil.average, pass_mark) != :lt,
          do: 1,
          else: 0

      counts
      |> Map.update!(:all, &add_pupil(&1, with_average, passed))
      |> Map.update!(pupil.sex, &add_pupil(&1, with_average, passed))
    end)
  end

  defp add_pupil(counts, with_average, passed),
    do: %{
      enrolled: counts.enrolled + 1,
      with_average: counts.with_average + with_average,
      passed: counts.passed + passed
    }
end
