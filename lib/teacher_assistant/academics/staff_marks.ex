defmodule TeacherAssistant.Academics.StaffMarks do
  @moduledoc """
  Preview, independently approve when required, and apply school staff grading
  changes (« Gestion des notes »).

  A solo course's evaluation is the assessment itself; a combined course's is one
  assessment per member class, linked as `Assessment.combined_for/2` links them: same
  séquence and same label. Reads in user paths return `{:error, _}` instead of raising.
  """
  require Ash.Query

  alias TeacherAssistant.{
    Assessment,
    Curriculum,
    Enrollment,
    Notifications,
    Organization,
    Repo,
    Scope
  }

  alias TeacherAssistant.Academics.{
    AcademicYear,
    AssessmentWriteLock,
    BulletinPublication,
    Lock,
    Mark,
    MarkCorrection,
    MarkEntry,
    Sequence,
    StaffMarkChange,
    StaffMarkOperation,
    StaffMarkSummary,
    TeachingContext
  }

  alias TeacherAssistant.Academics.Assessment, as: Evaluation
  alias TeacherAssistant.Academics.Mark.Journal

  @request_keys [
    :operation,
    :context_id,
    :sequence_id,
    :assessment_id,
    :destination_id,
    :archive_batch_id,
    :reverses_id,
    :label,
    :given_on,
    :max_score,
    :marks
  ]

  @history_limit 100

  def manage?(scope),
    do: Assessment.can_decide_corrections?(scope) and Scope.school_verified?(scope)

  @doc """
  Whether `scope`'s user is the school's only head or censeur: nobody else can approve
  their request, so they approve it themselves, and history and the teacher's notice
  say it had no second approver.
  """
  def sole_approver?(scope),
    do: manage?(scope) and others(scope, Notifications.admin_ids(scope)) == []

  @doc "Every class course of the year, for staff."
  def courses(scope, year) do
    if manage?(scope) do
      TeachingContext
      |> Ash.Query.filter(academic_year_id == ^year.id and not is_nil(class_group_id))
      |> Ash.Query.load([:class_group, :teacher])
      |> Ash.read(scope: scope)
      |> case do
        {:ok, courses} -> {:ok, Enum.sort_by(courses, &{&1.class_group.label, &1.subject, &1.id})}
        error -> error
      end
    else
      {:ok, []}
    end
  end

  @doc "The scope's own class courses of the year (a teacher's history filter)."
  def own_courses(%{current_user: %{id: user_id}} = scope, year) do
    TeachingContext
    |> Ash.Query.filter(
      academic_year_id == ^year.id and teacher_user_id == ^user_id and not is_nil(class_group_id)
    )
    |> Ash.Query.load([:class_group])
    |> Ash.read(scope: scope)
    |> case do
      {:ok, courses} -> {:ok, Enum.sort_by(courses, &{&1.class_group.label, &1.subject, &1.id})}
      error -> error
    end
  end

  @doc """
  The newest changes the scope may read, optionally for one course (`course:`, any of
  its member contexts) or one class (`class:`).
  """
  def history(scope, filters \\ []) do
    StaffMarkChange
    |> filter_history(:course, uuid(filters[:course]))
    |> filter_history(:class, uuid(filters[:class]))
    |> Ash.Query.sort(inserted_at: :desc, id: :desc)
    |> Ash.Query.limit(@history_limit)
    |> Ash.read(scope: scope)
  end

  defp filter_history(query, _key, nil), do: query

  defp filter_history(query, :course, id),
    do: Ash.Query.filter(query, fragment("? = ANY(?)", type(^id, :uuid), context_ids))

  defp filter_history(query, :class, id),
    do: Ash.Query.filter(query, fragment("? = ANY(?)", type(^id, :uuid), class_group_ids))

  defp uuid(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> id
      :error -> nil
    end
  end

  defp uuid(_), do: nil

  def fetch_history(scope, id) do
    case uuid(id) do
      nil -> {:error, :not_found}
      id -> Ash.get(StaffMarkChange, id, scope: scope)
    end
  end

  @doc "Whether a pending reversal of the change `id` exists."
  def reversal_pending?(scope, id) do
    StaffMarkChange
    |> Ash.Query.filter(reverses_id == ^id and status == :pending)
    |> Ash.exists?(scope: scope)
  end

  @doc "Pending requests the scope may decide, oldest first."
  def awaiting(%{current_user: %{id: user_id}} = scope) do
    if manage?(scope) do
      StaffMarkChange
      |> Ash.Query.filter(status == :pending and requester_id != ^user_id)
      |> Ash.Query.sort(inserted_at: :asc, id: :asc)
      |> Ash.Query.limit(@history_limit)
      |> Ash.read(scope: scope)
    else
      {:ok, []}
    end
  end

  @doc "Pending requests the scope may decide: menu badge."
  def awaiting_count(%{current_user: %{id: user_id}} = scope) do
    if manage?(scope) do
      StaffMarkChange
      |> Ash.Query.filter(status == :pending and requester_id != ^user_id)
      |> Ash.count(scope: scope)
      |> case do
        {:ok, count} -> count
        _ -> 0
      end
    else
      0
    end
  end

  def awaiting_count(_scope), do: 0

  @doc "The display summary of a preview or a stored change."
  def summary(%StaffMarkChange{summary: summary}), do: StaffMarkSummary.from(summary)
  def summary(preview), do: StaffMarkSummary.from(preview)

  def sheet(scope, context_id, sequence_id, assessment_id) do
    with {:ok, context, _year, sequence, contexts} <-
           course_and_sequence(scope, context_id, sequence_id),
         {:ok, evaluations} <- evaluations(scope, contexts, [sequence], false) do
      selected = Enum.find(evaluations, &(&1.id == assessment_id))
      active = Enum.filter(evaluations, &is_nil(&1.archive_batch_id))
      archived = Enum.reject(evaluations, &is_nil(&1.archive_batch_id))

      rows =
        if selected && is_nil(selected.archive_batch_id),
          do:
            mark_rows(
              scope,
              evaluation_group(selected, evaluations, contexts),
              contexts,
              sequence
            ),
          else: {:ok, []}

      with {:ok, rows} <- rows do
        {:ok,
         %{
           context: context,
           contexts: contexts,
           combined?: length(contexts) > 1,
           sequence: sequence,
           active: distinct_evaluations(active, contexts),
           archived: distinct_evaluations(archived, contexts),
           selected: selected,
           rows: rows
         }}
      end
    end
  end

  def preview(scope, request), do: build(scope, request, false)

  def submit(scope, %{request: request, fingerprint: fingerprint}, reason) do
    with true <- manage?(scope) || {:error, :forbidden},
         {:ok, reason} <- reason_value(reason) do
      transact(fn ->
        with {:ok, fresh} <- build(scope, request, true),
             :ok <- unchanged(fresh, fingerprint),
             {:ok, change} <- record(scope, fresh, reason) do
          if fresh.approval_required?,
            do: request_approval(scope, change),
            else: execute(scope, change, fresh)
        end
      end)
    end
  end

  def submit(_scope, _preview, _reason), do: {:error, :invalid}

  def approve(scope, id) do
    with true <- manage?(scope) || {:error, :forbidden} do
      transact(fn ->
        with {:ok, change} <- pending_change(scope, id),
             true <-
               (change.requester_id != scope.current_user.id or sole_approver?(scope)) ||
                 {:error, :self_approval},
             {:ok, fresh} <- build(scope, change.request, true),
             :ok <- unchanged(fresh, change.fingerprint) do
          execute(scope, change, fresh)
        end
      end)
    end
  end

  @doc "An approver turns down a pending request, with a reason; nothing is written."
  def refuse(scope, id, reason) do
    with true <- manage?(scope) || {:error, :forbidden},
         {:ok, reason} <- reason_value(reason) do
      transact(fn ->
        with {:ok, change} <- pending_change(scope, id),
             true <- change.requester_id != scope.current_user.id || {:error, :self_approval} do
          decide(scope, change, :refused, reason)
        end
      end)
    end
  end

  @doc "The requester withdraws their own pending request."
  def cancel(scope, id) do
    with true <- manage?(scope) || {:error, :forbidden} do
      transact(fn ->
        with {:ok, change} <- pending_change(scope, id),
             true <- change.requester_id == scope.current_user.id || {:error, :forbidden} do
          decide(scope, change, :cancelled, nil)
        end
      end)
    end
  end

  @doc "Closes a pending request whose data changed since; a fresh request can follow."
  def close(scope, id) do
    with true <- manage?(scope) || {:error, :forbidden} do
      transact(fn ->
        with {:ok, change} <- pending_change(scope, id),
             :stale <- stale_now(scope, change) do
          decide(scope, change, :closed, nil)
        end
      end)
    end
  end

  @doc "`:ready` when a pending request still applies as previewed, else `{:stale, why}`."
  def pending_state(scope, %StaffMarkChange{status: :pending} = change) do
    case build(scope, change.request, false) do
      {:ok, %{fingerprint: fingerprint}} when fingerprint == change.fingerprint -> :ready
      {:ok, _} -> {:stale, :stale}
      {:error, reason} -> {:stale, reason}
    end
  end

  def pending_state(_scope, _change), do: :not_pending

  defp stale_now(scope, change) do
    case build(scope, change.request, true) do
      {:ok, %{fingerprint: fingerprint}} when fingerprint == change.fingerprint ->
        {:error, :not_stale}

      {:ok, _} ->
        :stale

      {:error, reason} when reason in [:forbidden, :closed_year] ->
        {:error, reason}

      {:error, _} ->
        :stale
    end
  end

  def reverse_preview(scope, id) do
    with true <- manage?(scope) || {:error, :forbidden},
         {:ok, change} <- fetch_history(scope, id),
         :ok <- reversible(change) do
      request = normalize_request(change.request)

      case change.operation do
        :move ->
          preview(
            scope,
            Map.merge(request, %{
              sequence_id: request[:destination_id],
              destination_id: request[:sequence_id],
              reverses_id: change.id
            })
          )

        :archive ->
          preview(scope, %{
            operation: :restore,
            context_id: request[:context_id],
            sequence_id: request[:sequence_id],
            assessment_id: request[:assessment_id],
            archive_batch_id: change.id
          })
      end
    end
  end

  defp reversible(%{status: :applied, reversed_by_id: nil, operation: operation})
       when operation in [:move, :archive],
       do: :ok

  defp reversible(%{status: :applied, operation: operation}) when operation in [:move, :archive],
    do: {:error, :already_reversed}

  defp reversible(_change), do: {:error, :invalid}

  @doc false
  def normalize_request(request) when is_map(request) do
    Enum.reduce(@request_keys, %{}, fn key, acc ->
      case request_value(key, field(request, key)) do
        nil -> acc
        value -> Map.put(acc, key, value)
      end
    end)
  end

  def normalize_request(_request), do: %{}

  defp field(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  defp request_value(:operation, value) when is_atom(value) or is_binary(value) do
    case StaffMarkOperation.match(value) do
      {:ok, operation} -> operation
      _ -> nil
    end
  end

  defp request_value(:marks, value) when is_map(value), do: value
  defp request_value(_key, value) when is_binary(value) and value != "", do: value
  defp request_value(_key, _value), do: nil

  defp build(scope, request, lock?) do
    case normalize_request(request) do
      %{operation: _, context_id: _, sequence_id: _} = request ->
        build_request(scope, request, lock?)

      _ ->
        {:error, :invalid}
    end
  end

  defp build_request(scope, %{operation: operation} = request, lock?) do
    with {:ok, context, year, source, contexts, destination} <-
           grading_context(scope, request, lock?),
         :ok <- available(operation, source, destination),
         sequences = Enum.reject([source, destination], &is_nil/1),
         {:ok, evaluations} <- evaluations(scope, contexts, sequences, lock?),
         {:ok, plan} <- plan(scope, request, contexts, source, destination, evaluations),
         :ok <- protected_corrections(scope, operation, plan.assessments),
         impacted = publication_contexts(operation, contexts, plan),
         {:ok, publications} <- publications(scope, impacted, source, destination, year) do
      # An issued report card is changed: approval, even if the séquence's deadline was
      # pushed back after publication and entry is open again.
      needs_approval? =
        Enum.any?(publications, fn publication ->
          Enum.any?(sequences, fn sequence ->
            is_nil(publication.term_id) or publication.term_id == sequence.term_id
          end)
        end)

      affected = affected_contexts(contexts, plan, operation)

      details = %{
        label: plan.label,
        subject: context.subject,
        teacher_name: context.teacher.name,
        class_labels: Enum.map(affected, & &1.class_group.label),
        source: source.number,
        destination: destination && destination.number,
        term: source.term && source.term.position,
        destination_term: destination && destination.term && destination.term.position,
        published: Enum.map(publications, &publication_view/1),
        given_on: plan.given_on,
        max_score:
          plan.max_score && Decimal.to_string(Decimal.normalize(plan.max_score), :normal),
        counts: plan.counts,
        counts_after: counts_after(operation, plan),
        delta: plan.delta,
        impact: impact(operation, contexts, plan),
        approval_required?: needs_approval?,
        reversal?: operation == :move and is_binary(request[:reverses_id])
      }

      fingerprint =
        {request, details, plan.state, plan.attrs,
         Enum.map(
           sequences,
           &{&1.id, &1.start_date, &1.entry_opening_date, &1.grade_entry_deadline}
         ), Enum.map(contexts, &{&1.id, &1.teacher_user_id})}
        |> :erlang.term_to_binary([:deterministic])
        |> then(&:crypto.hash(:sha256, &1))
        |> Base.encode16(case: :lower)

      {:ok,
       Map.merge(details, %{
         request: request,
         fingerprint: fingerprint,
         attrs: plan.attrs,
         assessments: plan.assessments,
         assessment_ids: Enum.map(plan.assessments, & &1.id),
         targets: targets(operation, contexts, source, destination, plan),
         context_id: context.id,
         context_ids: Enum.map(contexts, & &1.id),
         class_group_ids: Enum.map(affected, & &1.class_group_id),
         sequence_id: source.id,
         destination_sequence_id: destination && destination.id,
         teacher_id: context.teacher_user_id,
         reverses_id: reverses_id(request, plan)
       })}
    end
  end

  defp reverses_id(%{operation: :restore}, %{assessments: [first | _]}),
    do: first.archive_batch_id

  defp reverses_id(%{operation: :move} = request, _plan), do: request[:reverses_id]
  defp reverses_id(_request, _plan), do: nil

  defp grading_context(scope, request, lock?) do
    with {:ok, context, year, source, contexts} <-
           course_and_sequence(scope, request.context_id, request.sequence_id),
         {:ok, destination} <- destination(scope, request, year, source) do
      result = {:ok, context, year, source, contexts, destination}

      if lock?,
        do: lock_context(scope, request, result),
        else: result
    end
  end

  # Re-read after locking changes to the course, school year, and entry windows.
  # The class advisory locks are shared with publication and assessment changes.
  defp lock_context(scope, request, {:ok, _context, year, source, contexts, destination}) do
    class_ids = Enum.map(contexts, & &1.class_group_id)
    context_ids = Enum.map(contexts, & &1.id)
    sequence_ids = if destination, do: [source.id, destination.id], else: [source.id]

    AssessmentWriteLock.classes(class_ids)

    with :ok <- lock_rows(scope, Ash.Query.filter(AcademicYear, id == ^year.id)),
         :ok <-
           lock_rows(
             scope,
             Ash.Query.filter(
               TeacherAssistant.Accounts.SchoolProfile,
               workspace_id == ^year.workspace_id
             )
           ),
         :ok <- lock_rows(scope, Ash.Query.filter(Sequence, id in ^sequence_ids)),
         :ok <- lock_rows(scope, Ash.Query.filter(TeachingContext, id in ^context_ids)),
         :ok <-
           lock_rows(
             scope,
             Ash.Query.filter(TeacherAssistant.Academics.Enrollment, class_group_id in ^class_ids)
           ),
         {:ok, fresh, fresh_year, fresh_source, fresh_contexts, fresh_destination} <-
           grading_context(scope, request, false),
         true <-
           Enum.map(fresh_contexts, &{&1.id, &1.class_group_id}) ==
             Enum.map(contexts, &{&1.id, &1.class_group_id}) do
      {:ok, fresh, fresh_year, fresh_source, fresh_contexts, fresh_destination}
    else
      false -> {:error, :stale}
      error -> error
    end
  end

  defp lock_rows(scope, query) do
    query
    |> Ash.Query.select([:id])
    |> Ash.Query.sort(id: :asc)
    |> Ash.Query.lock("FOR SHARE")
    |> Ash.read(scope: scope)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp course_and_sequence(scope, context_id, sequence_id) do
    with true <- manage?(scope) || {:error, :forbidden},
         {:ok, %{class_group_id: class_id} = context} when is_binary(class_id) <-
           get_context(scope, context_id),
         %{status: status} = year when status != :closed <-
           Organization.class_year(scope, context),
         {:ok, sequence} <- sequence(scope, year, sequence_id),
         {:ok, [_ | _] = contexts} <- course_contexts(scope, context) do
      {:ok, context, year, sequence, contexts}
    else
      %{status: :closed} -> {:error, :closed_year}
      {:error, :forbidden} -> {:error, :forbidden}
      _ -> {:error, :invalid}
    end
  end

  defp get_context(scope, id) do
    case uuid(id) do
      nil -> {:error, :invalid}
      id -> Ash.get(TeachingContext, id, scope: scope, load: [:class_group, :teacher])
    end
  end

  defp course_contexts(_scope, %{combined_course_id: nil} = context), do: {:ok, [context]}

  defp course_contexts(scope, %{
         combined_course_id: id,
         academic_year_id: year_id,
         teacher_user_id: teacher_id
       }) do
    TeachingContext
    |> Ash.Query.filter(
      combined_course_id == ^id and academic_year_id == ^year_id and
        teacher_user_id == ^teacher_id and
        not is_nil(class_group_id)
    )
    |> Ash.Query.load([:class_group])
    |> Ash.Query.sort(id: :asc)
    |> Ash.read(scope: scope)
  end

  defp sequence(scope, year, id) do
    with id when is_binary(id) <- uuid(id),
         {:ok, sequence} <- Lock.fetch_sequence(id, scope),
         {:ok, %{term: %{academic_year_id: year_id}} = seq} <-
           Ash.load(sequence, :term, scope: scope),
         true <- year.id == year_id do
      {:ok, seq}
    else
      _ -> {:error, :invalid}
    end
  end

  defp destination(scope, %{operation: :move, destination_id: id}, year, source)
       when id != source.id,
       do: sequence(scope, year, id)

  defp destination(_scope, %{operation: :move}, _year, _source), do: {:error, :invalid}
  defp destination(_scope, _request, _year, _source), do: {:ok, nil}

  defp available(operation, source, destination) do
    sequence = destination || source

    if operation in [:archive, :restore] or Lock.entry_open?(sequence) or Lock.locked?(sequence),
      do: :ok,
      else: {:error, :not_open}
  end

  defp evaluations(scope, contexts, sequences, lock?) do
    ids = Enum.map(contexts, & &1.id)
    sequence_ids = Enum.map(sequences, & &1.id)

    Evaluation
    |> Ash.Query.filter(teaching_context_id in ^ids and sequence_id in ^sequence_ids)
    |> Ash.Query.sort(id: :asc)
    |> then(&if(lock?, do: Ash.Query.lock(&1, :for_update), else: &1))
    |> Ash.read(scope: scope)
  end

  # A solo course lists every evaluation; a combined one lists each logical
  # evaluation once (its member assessments share the séquence and label).
  defp distinct_evaluations(evaluations, [_single]),
    do: Enum.sort_by(evaluations, &{&1.label, &1.id})

  defp distinct_evaluations(evaluations, _contexts) do
    evaluations
    |> Enum.uniq_by(&{&1.label, &1.sequence_id, &1.archive_batch_id})
    |> Enum.sort_by(&{&1.label, &1.id})
  end

  defp evaluation_group(selected, _evaluations, [_single]), do: [selected]

  defp evaluation_group(selected, evaluations, contexts) do
    for context <- contexts,
        member =
          if(context.id == selected.teaching_context_id,
            do: selected,
            else:
              Enum.find(
                evaluations,
                &(&1.teaching_context_id == context.id and &1.label == selected.label and
                    &1.sequence_id == selected.sequence_id and
                    &1.archive_batch_id == selected.archive_batch_id)
              )
          ),
        member != nil,
        do: member
  end

  defp plan(scope, %{operation: :create} = request, _contexts, source, _destination, evaluations) do
    label = String.trim(request[:label] || "")

    with true <- (label != "" and String.length(label) <= 120) || {:error, :invalid},
         {:ok, max} <- maximum(scope, request[:max_score]),
         {:ok, date} <- entry_date(request[:given_on]),
         :ok <- no_conflict(evaluations, source.id, label, :conflict) do
      plan = make_plan(label, date, [], [], [], %{label: label, max_score: max, given_on: date})
      {:ok, %{plan | max_score: max}}
    end
  end

  defp plan(scope, request, contexts, source, destination, evaluations) do
    with %{} = selected <-
           Enum.find(
             evaluations,
             &(&1.id == request[:assessment_id] and &1.sequence_id == source.id)
           ),
         true <- archive_target?(request, selected) || {:error, :invalid},
         group = evaluation_group(selected, evaluations, contexts),
         :ok <- check_destination(request.operation, selected, source, destination, evaluations),
         {:ok, marks} <- list_marks(scope, group),
         :ok <-
           check_roster(scope, request.operation, marks, group, contexts, destination || source),
         {:ok, delta} <- changes(scope, request, group, contexts, source, marks) do
      plan = make_plan(selected.label, selected.given_on, group, marks, delta, %{})
      {:ok, %{plan | max_score: selected.max_score}}
    else
      nil -> {:error, :invalid}
      error -> error
    end
  end

  defp maximum(scope, raw) when raw in [nil, ""] do
    with {:ok, profile} <- TeacherAssistant.Accounts.fetch_school_profile(scope),
         do: {:ok, profile.default_max_score}
  end

  defp maximum(_scope, raw) do
    case MarkEntry.parse(raw) do
      {:ok, {:graded, value}} ->
        if Decimal.compare(value, 0) == :gt, do: {:ok, value}, else: {:error, :invalid_score}

      _ ->
        {:error, :invalid_score}
    end
  end

  defp entry_date(nil), do: {:ok, nil}

  defp entry_date(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      _ -> {:error, :invalid}
    end
  end

  defp archive_target?(%{operation: :restore} = request, selected) do
    not is_nil(selected.archive_batch_id) and
      (is_nil(request[:archive_batch_id]) or request.archive_batch_id == selected.archive_batch_id)
  end

  defp archive_target?(_request, selected), do: is_nil(selected.archive_batch_id)

  defp check_destination(:move, selected, _source, destination, evaluations),
    do: no_conflict(evaluations, destination.id, selected.label, :destination_conflict)

  defp check_destination(:restore, selected, source, _destination, evaluations),
    do: no_conflict(evaluations, source.id, selected.label, :restore_conflict)

  defp check_destination(_operation, _selected, _source, _destination, _evaluations), do: :ok

  defp no_conflict(evaluations, sequence_id, label, error) do
    if Enum.any?(
         evaluations,
         &(&1.sequence_id == sequence_id and is_nil(&1.archive_batch_id) and
             normalized_label(&1.label) == normalized_label(label))
       ),
       do: {:error, error},
       else: :ok
  end

  defp normalized_label(label), do: label |> String.trim() |> String.downcase()

  defp check_roster(scope, operation, marks, group, contexts, period)
       when operation in [:move, :restore] do
    eligible =
      roster(scope, group, contexts, period)
      |> MapSet.new(&{&1.assessment.id, &1.student.id})

    if Enum.all?(marks, &MapSet.member?(eligible, {&1.assessment_id, &1.student_id})),
      do: :ok,
      else: {:error, :roster_mismatch}
  end

  defp check_roster(_scope, _operation, _marks, _group, _contexts, _period), do: :ok

  defp roster(scope, group, contexts, sequence) do
    by_context = Map.new(contexts, &{&1.id, &1})

    for evaluation <- group,
        context = Map.fetch!(by_context, evaluation.teaching_context_id),
        exempt = Curriculum.exempt_student_ids(scope, context),
        %{student: student} <-
          Enrollment.list_roster(scope, context.class_group, on: sequence.start_date),
        not MapSet.member?(exempt, student.id) do
      %{assessment: evaluation, student: student, class: context.class_group.label}
    end
  end

  defp mark_rows(scope, group, contexts, sequence) do
    with {:ok, marks} <- list_marks(scope, group) do
      marks = Map.new(marks, &{{&1.assessment_id, &1.student_id}, &1})

      {:ok,
       scope
       |> roster(group, contexts, sequence)
       |> Enum.map(fn row ->
         mark = marks[{row.assessment.id, row.student.id}]
         Map.put(row, :value, if(mark, do: MarkEntry.format(mark.status, mark.score), else: ""))
       end)}
    end
  end

  defp list_marks(_scope, []), do: {:ok, []}

  defp list_marks(scope, group) do
    ids = Enum.map(group, & &1.id)

    Mark
    |> Ash.Query.for_read(:for_assessments, %{assessment_ids: ids}, scope: scope)
    |> Ash.Query.sort(assessment_id: :asc, student_id: :asc)
    |> Ash.read()
  end

  defp changes(scope, %{operation: :marks, marks: requested}, group, contexts, sequence, marks)
       when is_map(requested) do
    eligible =
      roster(scope, group, contexts, sequence)
      |> Map.new(&{{&1.assessment.id, &1.student.id}, &1})

    current = Map.new(marks, &{{&1.assessment_id, &1.student_id}, &1})

    with {:ok, entries} <- submitted_entries(requested) do
      results =
        Enum.map(entries, fn {target, raw} -> mark_change(target, raw, eligible, current) end)

      cond do
        Enum.any?(results, &match?({:error, :invalid}, &1)) ->
          {:error, :invalid}

        Enum.any?(results, &match?({:error, {:invalid_mark, _}}, &1)) ->
          names =
            for {:error, {:invalid_mark, row}} <- results do
              {row.class, row.student.full_name}
            end
            |> Enum.sort()
            |> Enum.map(&elem(&1, 1))

          {:error, {:invalid_marks, names}}

        true ->
          case for({:ok, change} <- results, change != nil, do: change) do
            [] -> {:error, :unchanged}
            changes -> {:ok, Enum.sort_by(changes, &{&1.class, &1.name, &1.student_id})}
          end
      end
    end
  end

  defp changes(_scope, %{operation: :marks}, _group, _contexts, _sequence, _marks),
    do: {:error, :invalid}

  defp changes(_scope, _request, _group, _contexts, _sequence, _marks), do: {:ok, []}

  defp submitted_entries(requested) do
    if Enum.all?(requested, fn {_id, marks} -> is_map(marks) end) do
      {:ok,
       for(
         {evaluation, marks} <- requested,
         {student, raw} <- marks,
         do: {{evaluation, student}, raw}
       )}
    else
      {:error, :invalid}
    end
  end

  defp mark_change({evaluation_id, student_id} = target, raw, eligible, current)
       when is_binary(raw) do
    with {:ok, row} <- Map.fetch(eligible, target),
         {:ok, latest} <- parsed_value(raw, row) do
      original = Journal.snapshot(current[target])

      if original == latest do
        {:ok, nil}
      else
        {:ok,
         %{
           assessment_id: evaluation_id,
           student_id: student_id,
           name: row.student.full_name,
           class: row.class,
           before: original,
           after: latest
         }}
      end
    else
      :error -> {:error, :invalid}
      {:error, _} = error -> error
    end
  end

  defp mark_change(_target, _raw, _eligible, _current), do: {:error, :invalid}

  defp parsed_value(raw, row) do
    with {:ok, parsed} <- MarkEntry.parse(raw),
         {:ok, value} <- mark_value(parsed, row.assessment.max_score) do
      {:ok, value}
    else
      _ -> {:error, {:invalid_mark, row}}
    end
  end

  defp mark_value(:blank, _max), do: {:ok, nil}

  defp mark_value(status, _max) when status in [:absent, :excused],
    do: {:ok, %{status: status, score: nil}}

  defp mark_value({:graded, score}, max) do
    if Decimal.compare(score, 0) != :lt and Decimal.compare(score, max) != :gt,
      do: {:ok, Journal.snapshot(%{status: :graded, score: score})},
      else: {:error, :invalid_score}
  end

  defp make_plan(label, date, group, marks, delta, attrs) do
    counts = Enum.frequencies_by(marks, & &1.status)

    state = {
      Enum.map(group, &{&1.id, &1.teaching_context_id, &1.updated_at, &1.archive_batch_id}),
      Enum.map(
        marks,
        &{&1.id, &1.assessment_id, &1.student_id, Journal.snapshot(&1), &1.updated_at}
      )
    }

    %{
      label: label,
      given_on: date,
      max_score: nil,
      marks: marks,
      marked_assessment_ids: MapSet.new(marks, & &1.assessment_id),
      assessments: group,
      delta: delta,
      counts: counts,
      attrs: attrs,
      state: state
    }
  end

  # The marks and absences once the entry is applied.
  defp counts_after(:marks, plan) do
    Enum.reduce(plan.delta, plan.counts, fn entry, counts ->
      counts
      |> bump(entry.before, -1)
      |> bump(entry.after, 1)
    end)
  end

  defp counts_after(_operation, _plan), do: nil

  defp bump(counts, nil, _step), do: counts

  defp bump(counts, %{status: status}, step),
    do: Map.update(counts, status, max(step, 0), &(&1 + step))

  # Per class, the marks and absences that join or leave the results.
  defp impact(operation, contexts, plan) when operation in [:move, :archive, :restore] do
    class_of = Map.new(plan.assessments, &{&1.id, &1.teaching_context_id})
    label_of = Map.new(contexts, &{&1.id, &1.class_group.label})

    plan.marks
    |> Enum.group_by(&label_of[class_of[&1.assessment_id]])
    |> Enum.map(fn {class, marks} ->
      %{
        class: class,
        graded: Enum.count(marks, &(&1.status == :graded)),
        absences: Enum.count(marks, &(&1.status in [:absent, :excused]))
      }
    end)
    |> Enum.sort_by(& &1.class)
  end

  defp impact(_operation, _contexts, _plan), do: []

  defp protected_corrections(scope, operation, group)
       when operation in [:move, :archive, :restore] do
    ids = Enum.map(group, & &1.id)

    MarkCorrection
    |> Ash.Query.filter(assessment_id in ^ids and status == :pending)
    |> Ash.exists?(scope: scope)
    |> if(do: {:error, :pending_correction}, else: :ok)
  end

  defp protected_corrections(_scope, _operation, _group), do: :ok

  defp affected_contexts(contexts, _plan, :create), do: contexts

  defp affected_contexts(contexts, plan, operation) do
    affected_ids =
      if operation == :marks,
        do: MapSet.new(plan.delta, & &1.assessment_id),
        else: MapSet.new(plan.assessments, & &1.id)

    contexts_for_assessments(contexts, plan.assessments, affected_ids)
  end

  defp publication_contexts(:marks, contexts, plan) do
    contexts_for_assessments(
      contexts,
      plan.assessments,
      MapSet.new(plan.delta, & &1.assessment_id)
    )
  end

  defp publication_contexts(_operation, contexts, plan) do
    contexts_for_assessments(contexts, plan.assessments, plan.marked_assessment_ids)
  end

  defp contexts_for_assessments(contexts, assessments, assessment_ids) do
    context_ids =
      for assessment <- assessments,
          MapSet.member?(assessment_ids, assessment.id),
          into: MapSet.new(),
          do: assessment.teaching_context_id

    Enum.filter(contexts, &MapSet.member?(context_ids, &1.id))
  end

  defp publications(_scope, [], _source, _destination, _year), do: {:ok, []}

  defp publications(scope, contexts, source, destination, year) do
    class_ids = Enum.map(contexts, & &1.class_group_id)
    term_ids = if destination, do: [source.term_id, destination.term_id], else: [source.term_id]

    BulletinPublication
    |> Ash.Query.filter(
      academic_year_id == ^year.id and class_group_id in ^class_ids and status == :published and
        (is_nil(term_id) or term_id in ^term_ids)
    )
    |> Ash.Query.select([:id, :term_id, :class_group_id, :period_key])
    |> Ash.Query.load([:class_group, :term])
    |> Ash.Query.sort(class_group_id: :asc, period_key: :asc)
    |> Ash.read(scope: scope)
  end

  defp publication_view(publication) do
    %{
      id: publication.id,
      class: publication.class_group.label,
      class_id: publication.class_group_id,
      period: publication.period_key,
      term: publication.term && publication.term.position
    }
  end

  defp targets(:create, contexts, source, _destination, _plan),
    do: Enum.map(contexts, &{&1.id, source.id})

  defp targets(:marks, _contexts, _source, _destination, plan),
    do: Enum.map(plan.delta, &{&1.assessment_id, &1.student_id})

  defp targets(:move, _contexts, _source, destination, plan),
    do: Enum.map(plan.assessments, &{&1.id, destination.id})

  defp targets(_operation, _contexts, _source, _destination, plan),
    do: Enum.map(plan.assessments, & &1.id)

  defp unchanged(%{fingerprint: fingerprint}, fingerprint), do: :ok
  defp unchanged(_fresh, _fingerprint), do: {:error, :stale}

  defp reason_value(reason) when is_binary(reason) do
    reason = String.trim(reason)
    if String.length(reason) in 1..500, do: {:ok, reason}, else: {:error, :reason}
  end

  defp reason_value(_), do: {:error, :reason}

  defp record(scope, fresh, reason) do
    details =
      fresh
      |> StaffMarkSummary.to_store()
      |> Map.put("requester_name", user_name(scope))

    StaffMarkChange
    |> Ash.Changeset.for_create(
      :record,
      %{
        operation: fresh.request.operation,
        status: :pending,
        requester_id: scope.current_user.id,
        teacher_id: fresh.teacher_id,
        reason: reason,
        context_id: fresh.context_id,
        context_ids: fresh.context_ids,
        class_group_ids: fresh.class_group_ids,
        sequence_id: fresh.sequence_id,
        destination_sequence_id: fresh.destination_sequence_id,
        assessment_ids: fresh.assessment_ids,
        targets: Enum.map(fresh.targets, &StaffMarkChange.target_key/1),
        reverses_id: fresh.reverses_id,
        fingerprint: fresh.fingerprint,
        request: fresh.request,
        summary: details
      },
      scope: scope,
      authorize?: false
    )
    |> Ash.create()
  end

  defp pending_change(scope, id) do
    with id when is_binary(id) <- uuid(id),
         {:ok, %StaffMarkChange{status: :pending} = change} <-
           StaffMarkChange
           |> Ash.Query.filter(id == ^id)
           |> Ash.Query.lock(:for_update)
           |> Ash.read_one(scope: scope) do
      {:ok, change}
    else
      nil -> {:error, :not_found}
      {:ok, nil} -> {:error, :not_found}
      {:ok, _decided} -> {:error, :already_decided}
      {:error, _} = error -> error
    end
  end

  defp request_approval(scope, change) do
    recipients = others(scope, Notifications.admin_ids(scope))
    summary = StaffMarkSummary.from(change.summary)

    :ok =
      Notifications.store(
        scope,
        :staff_mark_approval_requested,
        recipients,
        %{
          operation: change.operation,
          assessment: summary.label,
          subject: summary.subject,
          classes: Enum.join(summary.class_labels, ", "),
          by: summary.requester_name || ""
        },
        "/school/marks-history/#{change.id}"
      )

    {:ok, change, [], recipients}
  end

  defp decide(scope, change, status, reason) do
    details = Map.put(change.summary, "decider_name", user_name(scope))

    with {:ok, decided} <-
           transition(scope, change, %{
             status: status,
             decided_by_id: scope.current_user.id,
             decided_at: DateTime.utc_now(),
             decision_reason: reason,
             summary: details
           }) do
      recipients = others(scope, [change.requester_id])
      :ok = notify_requester(scope, decided, status, recipients)
      {:ok, decided, [], recipients}
    end
  end

  defp notify_requester(scope, change, decision, recipients) do
    summary = StaffMarkSummary.from(change.summary)

    Notifications.store(
      scope,
      :staff_mark_decided,
      recipients,
      %{
        decision: decision,
        operation: change.operation,
        assessment: summary.label,
        subject: summary.subject,
        by: user_name(scope),
        reason: change.decision_reason || ""
      },
      "/school/marks-history/#{change.id}"
    )
  end

  defp execute(scope, change, fresh) do
    actor = scope.current_user
    details = Map.put(change.summary, "applier_name", user_name(scope))

    with {:ok, applying} <-
           transition(scope, change, %{status: :applying, applier_id: actor.id, summary: details}),
         {:ok, notifications} <- write(scope, applying, fresh),
         :ok <- mark_reversed(scope, applying),
         {:ok, done} <-
           transition(scope, applying, %{status: :applied, applied_at: DateTime.utc_now()}) do
      teacher = others(scope, [done.teacher_id]) -- [done.requester_id]
      :ok = notify_teacher(scope, done, teacher)

      requester = others(scope, [done.requester_id])

      if requester != [] do
        :ok = notify_requester(scope, done, :approved, requester)
      end

      {:ok, done, notifications, teacher ++ requester}
    end
  end

  # A reversal applies once: the undone change names it.
  defp mark_reversed(_scope, %{reverses_id: nil}), do: :ok

  defp mark_reversed(scope, %{reverses_id: id} = change) do
    StaffMarkChange
    |> Ash.Query.filter(id == ^id)
    |> Ash.Query.lock(:for_update)
    |> Ash.read_one(scope: scope)
    |> case do
      {:ok, %{status: :applied, reversed_by_id: nil} = original} ->
        with {:ok, _} <- transition(scope, original, %{reversed_by_id: change.id}), do: :ok

      {:ok, %{status: :applied}} ->
        {:error, :already_reversed}

      {:ok, _} ->
        {:error, :invalid}

      error ->
        error
    end
  end

  defp transition(scope, change, attrs) do
    change
    |> Ash.Changeset.for_update(:transition, attrs, scope: scope, authorize?: false)
    |> Ash.update()
  end

  defp write(scope, %{operation: :create} = change, fresh) do
    each(fresh.targets, fn {context_id, sequence_id} ->
      Evaluation
      |> Ash.Changeset.for_create(
        :create,
        Map.merge(fresh.attrs, %{teaching_context_id: context_id, sequence_id: sequence_id}),
        write_opts(scope, change)
      )
      |> Ash.create(return_notifications?: true)
    end)
  end

  defp write(scope, %{operation: :marks} = change, fresh) do
    with {:ok, marks} <- list_marks(scope, fresh.assessments) do
      marks = Map.new(marks, &{{&1.assessment_id, &1.student_id}, &1})

      each(fresh.delta, fn entry ->
        current = marks[{entry.assessment_id, entry.student_id}]
        apply_mark(scope, change, current, entry)
      end)
    end
  end

  defp write(scope, change, fresh) do
    each(fresh.assessments, fn assessment ->
      attrs =
        case change.operation do
          :move -> %{sequence_id: fresh.destination_sequence_id}
          :archive -> %{archive_batch_id: change.id}
          :restore -> %{archive_batch_id: nil}
        end

      assessment
      |> Ash.Changeset.for_update(:staff_relocate, attrs, write_opts(scope, change))
      |> Ash.update(return_notifications?: true)
    end)
  end

  defp apply_mark(scope, change, nil, entry) do
    attrs = Map.merge(entry.after, Map.take(entry, [:assessment_id, :student_id]))

    Mark
    |> Ash.Changeset.for_create(:create, attrs, write_opts(scope, change))
    |> Ash.create(return_notifications?: true)
  end

  defp apply_mark(scope, change, mark, %{after: nil}) do
    opts = Keyword.put(write_opts(scope, change), :return_notifications?, true)
    Ash.destroy(mark, opts)
  end

  defp apply_mark(scope, change, mark, entry) do
    mark
    |> Ash.Changeset.for_update(:update, entry.after, write_opts(scope, change))
    |> Ash.update(return_notifications?: true)
  end

  defp write_opts(scope, change),
    do: [scope: scope, context: %{staff_mark_change_id: change.id, mark_batch_id: change.id}]

  defp each(items, write) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, notifications} ->
      case write.(item) do
        {:ok, _record, more} -> {:cont, {:ok, more ++ notifications}}
        {:ok, more} -> {:cont, {:ok, more ++ notifications}}
        :ok -> {:cont, {:ok, notifications}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # Grouped by action and teacher: one notice per applied change, without the pupils.
  defp notify_teacher(scope, change, recipients) do
    summary = StaffMarkSummary.from(change.summary)

    Notifications.store(
      scope,
      :staff_mark_change,
      recipients,
      %{
        operation: change.operation,
        assessment: summary.label,
        subject: summary.subject,
        classes: Enum.join(summary.class_labels, ", "),
        sequence: summary.source || "",
        destination: summary.destination || "",
        changed: if(change.operation == :marks, do: length(summary.delta), else: ""),
        marks: if(change.operation == :marks, do: "", else: summary.counts.graded),
        absences:
          if(change.operation == :marks,
            do: "",
            else: summary.counts.absent + summary.counts.excused
          ),
        by: summary.requester_name || "",
        approved_by:
          if(change.applier_id != change.requester_id, do: summary.applier_name || "", else: ""),
        sole_approver: if(self_approved?(change, summary), do: "1", else: ""),
        reason: change.reason
      },
      "/school/marks-history?course=#{change.context_id}"
    )
  end

  @doc "An approval-required change applied by its own requester (`sole_approver?/1`)."
  def self_approved?(change, summary \\ nil),
    do:
      (summary || StaffMarkSummary.from(change.summary)).approval_required? and
        change.applier_id == change.requester_id

  defp others(%Scope{current_user: %{id: actor_id}}, ids),
    do: ids |> Enum.reject(&(is_nil(&1) or &1 == actor_id)) |> Enum.uniq()

  defp user_name(%{current_user: user}), do: TeacherAssistant.Accounts.User.display_name(user)

  defp transact(fun) do
    Repo.transaction(fn ->
      case fun.() do
        {:ok, change, notifications, recipients} -> {change, notifications, recipients}
        {:error, error} -> Repo.rollback(error)
      end
    end)
    |> case do
      {:ok, {change, notifications, recipients}} ->
        Ash.Notifier.notify(notifications)
        Notifications.announce(recipients)
        {:ok, change}

      {:error, _} = error ->
        error
    end
  end
end
