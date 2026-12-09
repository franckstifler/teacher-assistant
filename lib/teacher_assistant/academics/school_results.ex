defmodule TeacherAssistant.Academics.SchoolResults do
  @moduledoc """
  Résultats de l’établissement (spec 2026-12-07): school and level totals derived from
  the pupils behind each class's Classes → Résultats (`ReportCards.class_pupils/4`), so
  both pages count the same pupils and averages.
  """

  require Ash.Query

  alias TeacherAssistant.{Assessment, Enrollment, Organization, ReportCards, Scope}
  alias TeacherAssistant.Academics.{AcademicYear, PassCounts, Reference}
  alias TeacherAssistant.Academics.Enrollment, as: Enrolment

  @doc """
  The report for the school's current year and `period_param` (nil: the calendar's
  séquence). `opts`: `:sequences` and `:terms` of `year`, when the caller has them, so
  the period resolves without reading them again.
  """
  def build(scope, year, period_param, opts \\ [])

  def build(%Scope{} = scope, %AcademicYear{id: id}, period_param, opts) do
    with true <- ReportCards.can_publish?(scope) || {:error, :forbidden},
         %AcademicYear{id: ^id} = year <- Organization.current_academic_year(scope),
         {:ok, period} <- resolve_period(scope, year, period_param, opts) do
      {:ok, report(scope, year, period, opts)}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_period}
    end
  end

  def build(%Scope{} = scope, nil, _period_param, _opts) do
    if ReportCards.can_publish?(scope), do: {:error, :no_calendar}, else: {:error, :forbidden}
  end

  defp resolve_period(scope, year, nil, opts) do
    sequences =
      Keyword.get_lazy(opts, :sequences, fn -> Organization.list_sequences(scope, year) end)

    case Assessment.default_sequence(sequences, Reference.today()) do
      nil -> {:error, :no_calendar}
      sequence -> {:ok, {:sequence, sequence}}
    end
  end

  defp resolve_period(scope, year, param, opts) do
    case known_period(year, param, opts) || Organization.resolve_period(scope, year, param) do
      nil -> {:error, :invalid_period}
      period -> {:ok, period}
    end
  end

  # The period among the calendar the caller already read; nil to read it.
  defp known_period(_year, "seq:" <> id, opts) do
    with [_ | _] = sequences <- opts[:sequences],
         %{} = sequence <- Enum.find(sequences, &(&1.id == id)),
         do: {:sequence, sequence}
  end

  defp known_period(_year, "trim:" <> id, opts) do
    with [_ | _] = terms <- opts[:terms],
         %{} = term <- Enum.find(terms, &(&1.id == id)),
         do: {:trimester, term}
  end

  defp known_period(_year, _param, _opts), do: nil

  defp report(scope, year, period, opts) do
    classes = Enrollment.list_class_groups(scope, year)
    sources = ReportCards.class_pupils(scope, classes, period, period_opts(period, opts))
    rows = Enum.map(classes, &class_row(&1, Map.fetch!(sources, &1.id)))
    {pupils, unresolved} = unique_pupils(scope, year, Enum.flat_map(rows, & &1.pupils))

    duplicates =
      Enum.count(Enum.frequencies_by(Enum.flat_map(rows, & &1.pupils), & &1.id), fn {_, n} ->
        n > 1
      end)

    pupils_by_level = Enum.group_by(pupils, & &1.level)
    unresolved_by_level = Enum.frequencies(Enum.flat_map(unresolved, & &1))

    levels =
      Enum.map(Enum.uniq_by(classes, & &1.level), fn class ->
        level = class.level

        %{
          level: level,
          counts: PassCounts.counts(Map.get(pupils_by_level, level, [])),
          unresolved: Map.get(unresolved_by_level, level, 0),
          classes: for(row <- rows, row.class.level == level, do: Map.drop(row, [:pupils]))
        }
      end)

    %{
      period: period,
      school: PassCounts.counts(pupils),
      levels: levels,
      published_count: Enum.count(rows, &(&1.source == :published)),
      class_count: length(classes),
      unresolved_pupil_count: length(unresolved),
      resolved_duplicate_count: duplicates - length(unresolved),
      unspecified?: Enum.any?(rows, &(&1.counts.unspecified.enrolled > 0))
    }
  end

  # The year's séquences the caller read serve the annual report as they are.
  defp period_opts({:annual, _}, opts), do: Keyword.take(opts, [:sequences])
  defp period_opts(_period, _opts), do: []

  defp class_row(class, %{source: source, pupils: pupils}) do
    pupils = Enum.map(pupils, &Map.merge(&1, %{class_id: class.id, level: class.level}))
    %{class: class, source: source, counts: PassCounts.counts(pupils), pupils: pupils}
  end

  @doc """
  One copy per pupil of `pupils` (`%{id, class_id, level, …}`, from every class's
  roster): a pupil listed in two classes (moved during the period) keeps the copy of
  the class they are enrolled in this year. `{pupils, unresolved}`, `unresolved` being
  the levels of each pupil that could not be settled (left out of totals).
  """
  def unique_pupils(scope, year, pupils) do
    groups = Enum.group_by(pupils, & &1.id)
    duplicates = for {id, [_, _ | _]} <- groups, do: id
    resolve_pupils(groups, canonical_classes(scope, year, duplicates))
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
        with [class_id] <- Map.get(canonical, id),
             %{} = pupil <- Enum.find(duplicates, &(&1.class_id == class_id)) do
          {[pupil | pupils], unresolved}
        else
          _ -> {pupils, [levels_of(duplicates) | unresolved]}
        end
    end)
  end

  defp levels_of(pupils), do: pupils |> Enum.map(& &1.level) |> Enum.uniq()
end
