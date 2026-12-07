defmodule TeacherAssistant.Academics.PassCounts do
  @moduledoc """
  The pass counts behind a success rate, shared by Classes → Résultats and the
  school's results report so both count and round the same way.

  A pupil passes with a general average of at least 10/20 (`Appreciations.pass_mark/0`).
  Pupils without an average are enrolled but out of the rate's denominator.
  """

  alias TeacherAssistant.Academics.Appreciations

  @groups [:all, :f, :m, :unspecified]
  @zero %{enrolled: 0, with_average: 0, passed: 0}

  @doc "The count groups, in display order."
  def groups, do: @groups

  @doc """
  One `%{id, sex, average}` per pupil of `roster` (`%{student: %{id, sex}}` rows, live or
  from a snapshot), with the pupil's general average in `results` (nil: none, or no
  results at all). A pupil listed twice counts once.
  """
  def pupils(results, roster) do
    averages = if results, do: results.per_student, else: %{}

    roster
    |> Enum.map(& &1.student)
    |> Enum.uniq_by(& &1.id)
    |> Enum.map(fn student ->
      %{
        id: student.id,
        sex: Map.get(student, :sex),
        average: averages |> Map.get(student.id, %{}) |> Map.get(:moyenne_generale)
      }
    end)
  end

  @doc "`%{all | f | m | unspecified => %{enrolled, with_average, passed}}` of `pupils`."
  def counts(pupils) do
    pass_mark = Appreciations.pass_mark()
    empty = Map.new(@groups, &{&1, @zero})

    Enum.reduce(pupils, empty, fn pupil, counts ->
      with_average = if is_nil(pupil.average), do: 0, else: 1

      passed =
        if with_average == 1 and Decimal.compare(pupil.average, pass_mark) != :lt,
          do: 1,
          else: 0

      counts
      |> Map.update!(:all, &add(&1, with_average, passed))
      |> Map.update!(sex_group(pupil.sex), &add(&1, with_average, passed))
    end)
  end

  @doc """
  The success rate in whole percent, rounded half up from the exact counts (no float
  error: 29 of 200 is 15 %), or nil when no pupil has an average.
  """
  def percent(%{with_average: 0}), do: nil

  def percent(%{passed: passed, with_average: graded}) when graded > 0,
    do: div(200 * passed + graded, 2 * graded)

  defp sex_group(sex) when sex in [:f, :m], do: sex
  defp sex_group(_), do: :unspecified

  defp add(counts, with_average, passed),
    do: %{
      enrolled: counts.enrolled + 1,
      with_average: counts.with_average + with_average,
      passed: counts.passed + passed
    }
end
