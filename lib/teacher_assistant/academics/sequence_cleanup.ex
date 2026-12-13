defmodule TeacherAssistant.Academics.SequenceCleanup do
  @moduledoc """
  Tidies evaluations filed in the wrong séquence, once, from the server
  (`TeacherAssistant.Release.tidy_sequences/3`).

  Why (Dec 2026): the app showed séquence 3 from its first day while séquences 1–2
  were still being entered, so teachers typed séquence 1–2 marks in séquence 3; others
  named their evaluations « Séquence 1 », « Séquence 2 » inside a single séquence.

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
  alias TeacherAssistant.Academics.StaffMarks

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

    {outcome, describe(evaluation, seq)}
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
