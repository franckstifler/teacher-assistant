defmodule TeacherAssistant.Academics.SequenceCleanup do
  @moduledoc """
  Tidies evaluations filed in the wrong séquence, once, from the server
  (`TeacherAssistant.Release.tidy_sequences/3`).

  Why (Dec 2026): the app showed séquence 3 from its first day while séquences 1–2
  were still being entered, so teachers typed séquence 1–2 marks in séquence 3; others
  named their evaluations « Séquence 1 », « Séquence 2 » inside a single séquence, or
  typed one test twice. Where the school chose so, each pupil keeps their best mark.

  Each change is a « Gestion des notes » change by `scope`'s member (`StaffMarks`):
  it is in the history with its reason, the teacher is told, and it is undone there
  (« Annuler »). Nothing is deleted. A combined course's evaluation is handled once,
  with all its classes.

  Each function takes the change's reason, or `:preview` to change nothing, and returns
  one `{outcome, description}` per evaluation, `outcome` being `:would_apply` (preview),
  `:applied`, `:pending` (a published bulletin needs a second approver) or
  `{:error, reason}` (a preview also says what would be refused).
  """
  require Ash.Query

  alias TeacherAssistant.{Organization, Scope}
  alias TeacherAssistant.Academics.Assessment, as: Evaluation
  alias TeacherAssistant.Academics.{MarkEntry, StaffMarks}

  @actions %{marks: "best marks", archive: "archive", move: "move"}

  @named ~r/^\s*s[ée]q(?:uence)?\.?\s*(\d)\s*$/iu

  @doc "Archives every evaluation of séquence `number`."
  def archive_sequence(%Scope{} = scope, number, reason) do
    case sequence(scope, number) do
      nil ->
        []

      seq ->
        scope
        |> active_evaluations()
        |> Enum.filter(&(&1.sequence_id == seq.id))
        |> distinct()
        |> Enum.map(&apply_change(scope, %{operation: :archive}, &1, seq, reason))
    end
  end

  @doc """
  Moves each evaluation named after a séquence (« Séquence 1 », « Seq 1 ») that sits in
  another séquence to the one it names, when that séquence has no evaluation of the
  course yet. Any other case is left for the censeur.
  """
  def move_named(%Scope{} = scope, reason) do
    sequences = Map.new(sequences(scope), &{&1.number, &1})
    evaluations = active_evaluations(scope)
    by_course = Enum.group_by(evaluations, &course_key/1)

    for evaluation <- distinct(evaluations),
        target = named_sequence(evaluation, sequences),
        target != nil and target.id != evaluation.sequence_id,
        not Enum.any?(by_course[course_key(evaluation)], &(&1.sequence_id == target.id)) do
      source = Enum.find(Map.values(sequences), &(&1.id == evaluation.sequence_id))

      apply_change(
        scope,
        %{operation: :move, destination_id: target.id},
        evaluation,
        source,
        reason
      )
    end
  end

  @doc "Moves one evaluation (with its combined course's classes) to séquence `number`."
  def move(%Scope{} = scope, assessment_id, number, reason) do
    evaluation = Enum.find(active_evaluations(scope), &(&1.id == assessment_id))
    sequences = sequences(scope)

    with %{} <- evaluation,
         %{} = target <- Enum.find(sequences, &(&1.number == number)) do
      source = Enum.find(sequences, &(&1.id == evaluation.sequence_id))

      [
        apply_change(
          scope,
          %{operation: :move, destination_id: target.id},
          evaluation,
          source,
          reason
        )
      ]
    else
      _ -> [{{:error, :not_found}, assessment_id}]
    end
  end

  @doc """
  For each course of the teachers `teacher_ids` with several evaluations in one
  séquence (except séquences `skip`), keeps one evaluation in which each pupil gets
  their best mark of them all (compared on /20, written on its scale), then archives the
  others. The one kept is the one named after its séquence, else the one with the most
  marks, else the first created. A pupil with no mark anywhere keeps an absence noted in any of them.
  """
  def keep_best(%Scope{} = scope, teacher_ids, reason, skip \\ []) do
    sequences = Map.new(sequences(scope), &{&1.id, &1})

    scope
    |> active_evaluations()
    |> Enum.filter(&(&1.teaching_context.teacher_user_id in teacher_ids))
    |> distinct()
    |> Enum.group_by(&{course_key(&1), &1.sequence_id})
    |> Enum.filter(fn {{_, seq}, group} ->
      length(group) > 1 and sequences[seq].number not in skip
    end)
    |> Enum.sort_by(fn {_, [first | _]} -> describe(first, sequences[first.sequence_id]) end)
    |> Enum.flat_map(fn {{_, seq}, group} -> merge(scope, group, sequences[seq], reason) end)
  end

  defp merge(scope, group, seq, reason) do
    sheets = Map.new(group, &{&1.id, sheet_rows(scope, &1)})
    # On a tie, the first created (ids are time-ordered; max_by keeps the first).
    kept =
      group |> Enum.sort_by(& &1.id) |> Enum.max_by(&{named?(&1, seq), graded(sheets[&1.id])})

    best = best_values(Map.values(sheets))

    marks =
      for row <- sheets[kept.id],
          value = best[row.student.id],
          value != nil and not same_mark?(row.value, scaled(value, row)),
          reduce: %{} do
        acc ->
          put_in(acc, [Access.key(row.assessment.id, %{}), row.student.id], scaled(value, row))
      end

    entry =
      if marks == %{},
        do: [],
        else: [apply_change(scope, %{operation: :marks, marks: marks}, kept, seq, reason)]

    archive_reason =
      if reason == :preview,
        do: :preview,
        else: "#{reason} Notes reprises dans « #{kept.label} »."

    entry ++
      for evaluation <- group, evaluation.id != kept.id do
        apply_change(scope, %{operation: :archive}, evaluation, seq, archive_reason)
      end
  end

  defp sheet_rows(scope, evaluation) do
    {:ok, %{rows: rows}} =
      StaffMarks.sheet(
        scope,
        evaluation.teaching_context_id,
        evaluation.sequence_id,
        evaluation.id
      )

    rows
  end

  defp named?(evaluation, seq) do
    case Regex.run(@named, evaluation.label) do
      [_, n] -> String.to_integer(n) == seq.number
      _ -> false
    end
  end

  defp graded(rows), do: Enum.count(rows, &match?({:ok, {:graded, _}}, MarkEntry.parse(&1.value)))

  # Per pupil: the best mark on /20 (as a Decimal), else the first absence noted.
  defp best_values(sheets) do
    for rows <- sheets, row <- rows, reduce: %{} do
      acc ->
        case {MarkEntry.parse(row.value), acc[row.student.id]} do
          {{:ok, {:graded, score}}, current} ->
            on_20 = score |> Decimal.mult(20) |> Decimal.div(row.assessment.max_score)

            if match?(%Decimal{}, current) and Decimal.compare(current, on_20) != :lt,
              do: acc,
              else: Map.put(acc, row.student.id, on_20)

          {{:ok, status}, nil} when status in [:absent, :excused] ->
            Map.put(acc, row.student.id, row.value)

          _ ->
            acc
        end
    end
  end

  defp same_mark?(current, new) do
    case {MarkEntry.parse(current), MarkEntry.parse(new)} do
      {{:ok, {:graded, a}}, {:ok, {:graded, b}}} -> Decimal.equal?(a, b)
      {a, b} -> a == b
    end
  end

  defp scaled(%Decimal{} = on_20, row) do
    on_20
    |> Decimal.mult(row.assessment.max_score)
    |> Decimal.div(20)
    |> Decimal.round(2)
    |> then(&MarkEntry.format(:graded, &1))
  end

  defp scaled(status, _row), do: status

  defp apply_change(scope, request, evaluation, seq, reason) do
    request =
      Map.merge(request, %{
        context_id: evaluation.teaching_context_id,
        sequence_id: seq.id,
        assessment_id: evaluation.id
      })

    outcome =
      with {:ok, preview} <- StaffMarks.preview(scope, request) do
        submit(scope, preview, reason)
      end

    {outcome, "#{@actions[request.operation]} · #{describe(evaluation, seq)}"}
  end

  defp submit(_scope, _preview, :preview), do: :would_apply

  defp submit(scope, preview, reason) do
    with {:ok, change} <- StaffMarks.submit(scope, preview, reason), do: change.status
  end

  defp describe(evaluation, seq) do
    tc = evaluation.teaching_context

    "#{tc.teacher && tc.teacher.name} · #{tc.subject} · #{tc.class_group.label} · " <>
      "Séq. #{seq.number} « #{evaluation.label} »"
  end

  defp sequences(%Scope{current_academic_year: nil}), do: []
  defp sequences(scope), do: Organization.list_sequences(scope, scope.current_academic_year)

  defp sequence(scope, number), do: Enum.find(sequences(scope), &(&1.number == number))

  defp named_sequence(evaluation, sequences) do
    case Regex.run(@named, evaluation.label) do
      [_, n] -> sequences[String.to_integer(n)]
      _ -> nil
    end
  end

  defp active_evaluations(%Scope{current_academic_year: nil}), do: []

  defp active_evaluations(%Scope{current_academic_year: year} = scope) do
    Evaluation
    |> Ash.Query.filter(
      is_nil(archive_batch_id) and teaching_context.academic_year_id == ^year.id and
        not is_nil(teaching_context.class_group_id)
    )
    |> Ash.Query.load(teaching_context: [:class_group, :teacher])
    |> Ash.Query.sort(id: :asc)
    |> Ash.read!(scope: scope)
  end

  # A combined course's members share séquence and label: one change covers them all.
  # A solo course's evaluations are each their own, even two with the same label.
  defp distinct(evaluations) do
    Enum.uniq_by(evaluations, fn e ->
      case e.teaching_context.combined_course_id do
        nil -> e.id
        course -> {course, e.sequence_id, e.label |> String.trim() |> String.downcase()}
      end
    end)
  end

  defp course_key(%{teaching_context: %{combined_course_id: nil, id: id}}), do: {:solo, id}
  defp course_key(%{teaching_context: %{combined_course_id: id}}), do: {:combined, id}
end
