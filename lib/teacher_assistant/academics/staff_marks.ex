defmodule TeacherAssistant.Academics.StaffMarks do
  @moduledoc "Preview, independently approve when required, and apply school staff grading changes."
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
    TeachingContext
  }

  alias TeacherAssistant.Academics.Assessment, as: Evaluation
  alias TeacherAssistant.Academics.Mark.Journal

  @operations ~w(create marks move archive restore)

  def manage?(scope),
    do: Assessment.can_decide_corrections?(scope) and Scope.school_verified?(scope)

  def courses(scope, year) do
    if manage?(scope) do
      TeachingContext
      |> Ash.Query.filter(academic_year_id == ^year.id and not is_nil(class_group_id))
      |> Ash.Query.load([:class_group, :teacher])
      |> Ash.read!(scope: scope)
      |> Enum.sort_by(&{&1.class_group.label, &1.subject, &1.id})
    else
      []
    end
  end

  def history(scope) do
    StaffMarkChange
    |> Ash.Query.sort(inserted_at: :desc, id: :desc)
    |> Ash.Query.limit(60)
    |> Ash.read!(scope: scope)
  end

  def fetch_history(scope, id), do: Ash.get(StaffMarkChange, id, scope: scope)

  def sheet(scope, context_id, sequence_id, assessment_id) do
    with {:ok, context, _year, sequence, contexts} <-
           course_and_sequence(scope, context_id, sequence_id) do
      evaluations = evaluations(scope, contexts, [sequence], false)
      selected = Enum.find(evaluations, &(&1.id == assessment_id))

      active = Enum.filter(evaluations, &is_nil(&1.archive_batch_id))
      archived = Enum.reject(evaluations, &is_nil(&1.archive_batch_id))

      {:ok,
       %{
         context: context,
         sequence: sequence,
         active: distinct_evaluations(active),
         archived: distinct_evaluations(archived),
         selected: selected,
         rows:
           if(selected && is_nil(selected.archive_batch_id),
             do: mark_rows(scope, evaluation_group(selected, evaluations), contexts, sequence),
             else: []
           )
       }}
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
            do: {:ok, change, []},
            else: execute(scope, change, fresh)
        end
      end)
    end
  end

  def approve(scope, id) do
    if manage?(scope) do
      transact(fn ->
        with {:ok, %{status: "pending"} = change} <- pending_change(scope, id),
             true <- change.requester_id != scope.current_user.id || {:error, :self_approval},
             {:ok, fresh} <- build(scope, change.details.request, true),
             :ok <- unchanged(fresh, change.details.fingerprint) do
          execute(scope, change, fresh)
        else
          {:ok, _} -> {:error, :already_decided}
          error -> error
        end
      end)
    else
      {:error, :forbidden}
    end
  end

  def reverse_preview(scope, id) do
    with true <- manage?(scope) || {:error, :forbidden},
         {:ok, %{status: "applied"} = change} <- fetch_history(scope, id) do
      request = change.details.request

      case change.operation do
        "move" ->
          preview(scope, %{
            request
            | sequence_id: request.destination_id,
              destination_id: request.sequence_id
          })

        "archive" ->
          preview(scope, Map.merge(request, %{operation: "restore", archive_batch_id: change.id}))

        _ ->
          {:error, :invalid}
      end
    else
      {:ok, _} -> {:error, :invalid}
      error -> error
    end
  end

  defp build(
         scope,
         %{operation: operation, context_id: context_id, sequence_id: sequence_id} = request,
         lock?
       )
       when operation in @operations do
    with {:ok, context, year, source, contexts, destination} <-
           grading_context(scope, context_id, sequence_id, request, lock?),
         :ok <- available(request.operation, source, destination),
         evaluations =
           evaluations(scope, contexts, Enum.reject([source, destination], &is_nil/1), lock?),
         {:ok, plan} <- plan(scope, request, contexts, source, destination, evaluations),
         :ok <- protected_corrections(scope, operation, plan.assessments) do
      impacted = publication_contexts(operation, contexts, plan)
      publications = publications(scope, impacted, source, destination, year)
      targets = targets(operation, contexts, source, destination, plan)
      sequences = Enum.reject([source, destination], &is_nil/1)

      needs_approval? =
        Enum.any?(publications, fn publication ->
          Enum.any?(sequences, fn sequence ->
            Lock.locked?(sequence) and
              (is_nil(publication.term_id) or publication.term_id == sequence.term_id)
          end)
        end)

      details = %{
        request: request,
        assessment_ids: Enum.map(plan.assessments, & &1.id),
        targets: targets,
        teacher_id: context.teacher_user_id,
        teacher_name: context.teacher.name,
        subject: context.subject,
        class_labels: affected_class_labels(contexts, plan, operation),
        source: source.number,
        destination: destination && destination.number,
        published: Enum.map(publications, &publication_view/1),
        label: plan.label,
        given_on: plan.given_on,
        counts: plan.counts,
        delta: plan.delta,
        approval_required?: needs_approval?
      }

      fingerprint =
        {details, plan.state, plan.attrs,
         Enum.map(
           sequences,
           &{&1.id, &1.start_date, &1.entry_opening_date, &1.grade_entry_deadline}
         ), Enum.map(contexts, &{&1.id, &1.teacher_user_id})}
        |> :erlang.term_to_binary([:deterministic])
        |> then(&:crypto.hash(:sha256, &1))

      {:ok,
       Map.merge(details, %{
         fingerprint: fingerprint,
         attrs: plan.attrs,
         assessments: plan.assessments
       })}
    end
  end

  defp build(_scope, _request, _lock?), do: {:error, :invalid}

  defp grading_context(scope, context_id, sequence_id, request, lock?) do
    with {:ok, context, year, source, contexts} <-
           course_and_sequence(scope, context_id, sequence_id),
         {:ok, destination} <- destination(scope, request, year, source) do
      result = {:ok, context, year, source, contexts, destination}

      if lock?,
        do: lock_context(scope, request, result),
        else: result
    end
  end

  # Re-read after locking changes to the course, school year, and entry windows.
  # The class advisory locks are shared with publication and assessment changes.
  defp lock_context(scope, request, {:ok, context, year, source, contexts, destination}) do
    class_ids = Enum.map(contexts, & &1.class_group_id)
    context_ids = Enum.map(contexts, & &1.id)
    sequence_ids = if destination, do: [source.id, destination.id], else: [source.id]

    AssessmentWriteLock.classes(class_ids)
    lock_rows(scope, Ash.Query.filter(AcademicYear, id == ^year.id))

    lock_rows(
      scope,
      Ash.Query.filter(
        TeacherAssistant.Accounts.SchoolProfile,
        workspace_id == ^year.workspace_id
      )
    )

    lock_rows(scope, Ash.Query.filter(Sequence, id in ^sequence_ids))
    lock_rows(scope, Ash.Query.filter(TeachingContext, id in ^context_ids))

    lock_rows(
      scope,
      Ash.Query.filter(TeacherAssistant.Academics.Enrollment, class_group_id in ^class_ids)
    )

    with {:ok, fresh, fresh_year, fresh_source, fresh_contexts, fresh_destination} <-
           grading_context(scope, context.id, source.id, request, false),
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
    |> Ash.read!(scope: scope)
  end

  defp course_and_sequence(scope, context_id, sequence_id) do
    with true <- manage?(scope) || {:error, :forbidden},
         {:ok, %{class_group_id: class_id} = context} when is_binary(class_id) <-
           Ash.get(TeachingContext, context_id, scope: scope, load: [:class_group, :teacher]),
         %{status: status} = year when status != :closed <-
           Organization.class_year(scope, context),
         {:ok, sequence} <- sequence(scope, year, sequence_id),
         contexts when contexts != [] <- course_contexts(scope, context) do
      {:ok, context, year, sequence, contexts}
    else
      %{status: :closed} -> {:error, :closed_year}
      {:error, _} = error -> error
      _ -> {:error, :invalid}
    end
  end

  defp course_contexts(_scope, %{combined_course_id: nil} = context), do: [context]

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
    |> Ash.read!(scope: scope)
  end

  defp sequence(scope, year, id) do
    case Lock.fetch_sequence(id, scope) do
      {:ok, sequence} ->
        with {:ok, %{term: %{academic_year_id: year_id}} = seq} <-
               Ash.load(sequence, :term, scope: scope),
             true <- year.id == year_id do
          {:ok, seq}
        else
          _ -> {:error, :invalid}
        end

      _ ->
        {:error, :invalid}
    end
  end

  defp destination(scope, %{operation: "move", destination_id: id}, year, source)
       when id != source.id,
       do: sequence(scope, year, id)

  defp destination(_scope, %{operation: "move"}, _year, _source), do: {:error, :invalid}
  defp destination(_scope, _request, _year, _source), do: {:ok, nil}

  defp available(operation, source, destination) do
    sequence = destination || source

    if operation in ["archive", "restore"] or Lock.entry_open?(sequence) or Lock.locked?(sequence),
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
    |> Ash.read!(scope: scope)
  end

  defp distinct_evaluations(evaluations) do
    evaluations
    |> Enum.uniq_by(&{&1.label, &1.archive_batch_id})
    |> Enum.sort_by(&{&1.label, &1.id})
  end

  defp evaluation_group(selected, evaluations) do
    Enum.filter(
      evaluations,
      &(&1.label == selected.label and &1.sequence_id == selected.sequence_id and
          &1.archive_batch_id == selected.archive_batch_id)
    )
  end

  defp plan(scope, %{operation: "create"} = request, _contexts, source, _destination, evaluations) do
    label = String.trim(request[:label] || "")
    raw_max = request[:max_score] || ""

    with true <- (label != "" and String.length(label) <= 120) || {:error, :invalid},
         {:ok, max} <- maximum(scope, raw_max),
         {:ok, date} <- entry_date(request[:given_on]),
         :ok <- no_conflict(evaluations, source.id, label) do
      {:ok, make_plan(label, date, [], [], [], %{label: label, max_score: max, given_on: date})}
    end
  end

  defp plan(scope, request, contexts, source, destination, evaluations) do
    with %{} = selected <-
           Enum.find(
             evaluations,
             &(&1.id == request[:assessment_id] and &1.sequence_id == source.id)
           ),
         true <- archive_target?(request, selected) || {:error, :invalid},
         group = evaluation_group(selected, evaluations),
         :ok <- group_valid(group),
         :ok <- check_destination(request.operation, selected, source, destination, evaluations),
         marks = list_marks(scope, group),
         :ok <-
           check_roster(scope, request.operation, marks, group, contexts, destination || source),
         {:ok, delta} <- changes(scope, request, group, contexts, source, marks) do
      {:ok, make_plan(selected.label, selected.given_on, group, marks, delta, %{})}
    else
      nil -> {:error, :invalid}
      error -> error
    end
  end

  defp maximum(scope, "") do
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

  defp entry_date(value) when value in [nil, ""], do: {:ok, nil}

  defp entry_date(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      _ -> {:error, :invalid}
    end
  end

  defp archive_target?(%{operation: "restore"} = request, selected) do
    not is_nil(selected.archive_batch_id) and
      (is_nil(request[:archive_batch_id]) or request.archive_batch_id == selected.archive_batch_id)
  end

  defp archive_target?(_request, selected), do: is_nil(selected.archive_batch_id)

  defp group_valid(group) do
    context_ids = Enum.map(group, & &1.teaching_context_id)
    if length(context_ids) == length(Enum.uniq(context_ids)), do: :ok, else: {:error, :conflict}
  end

  defp check_destination("move", selected, _source, destination, evaluations),
    do: no_conflict(evaluations, destination.id, selected.label)

  defp check_destination("restore", selected, source, _destination, evaluations),
    do: no_conflict(evaluations, source.id, selected.label)

  defp check_destination(_operation, _selected, _source, _destination, _evaluations), do: :ok

  defp no_conflict(evaluations, sequence_id, label) do
    if Enum.any?(
         evaluations,
         &(&1.sequence_id == sequence_id and is_nil(&1.archive_batch_id) and
             normalized_label(&1.label) == normalized_label(label))
       ),
       do: {:error, :conflict},
       else: :ok
  end

  defp normalized_label(label), do: label |> String.trim() |> String.downcase()

  defp check_roster(scope, operation, marks, group, contexts, period)
       when operation in ["move", "restore"] do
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
    marks = list_marks(scope, group) |> Map.new(&{{&1.assessment_id, &1.student_id}, &1})

    scope
    |> roster(group, contexts, sequence)
    |> Enum.map(fn row ->
      mark = marks[{row.assessment.id, row.student.id}]
      Map.put(row, :value, if(mark, do: MarkEntry.format(mark.status, mark.score), else: ""))
    end)
  end

  defp list_marks(_scope, []), do: []

  defp list_marks(scope, group) do
    ids = Enum.map(group, & &1.id)

    Mark
    |> Ash.Query.for_read(:for_assessments, %{assessment_ids: ids}, scope: scope)
    |> Ash.Query.sort(assessment_id: :asc, student_id: :asc)
    |> Ash.read!()
  end

  defp changes(scope, %{operation: "marks", marks: requested}, group, contexts, sequence, marks)
       when is_map(requested) do
    eligible =
      roster(scope, group, contexts, sequence)
      |> Map.new(&{{&1.assessment.id, &1.student.id}, &1})

    current = Map.new(marks, &{{&1.assessment_id, &1.student_id}, &1})

    with {:ok, entries} <- submitted_entries(requested) do
      entries
      |> Enum.reduce_while({:ok, []}, fn {target, raw}, {:ok, delta} ->
        case mark_change(target, raw, eligible, current) do
          {:ok, nil} -> {:cont, {:ok, delta}}
          {:ok, change} -> {:cont, {:ok, [change | delta]}}
          {:error, _} = error -> {:halt, error}
        end
      end)
      |> case do
        {:ok, []} -> {:error, :unchanged}
        {:ok, changes} -> {:ok, Enum.sort_by(changes, &{&1.class, &1.name, &1.student_id})}
        error -> error
      end
    end
  end

  defp changes(_scope, %{operation: "marks"}, _group, _contexts, _sequence, _marks),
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
         {:ok, parsed} <- MarkEntry.parse(raw),
         {:ok, latest} <- mark_value(parsed, row.assessment.max_score) do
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
      marked_assessment_ids: MapSet.new(marks, & &1.assessment_id),
      assessments: group,
      delta: delta,
      counts: counts,
      attrs: attrs,
      state: state
    }
  end

  defp protected_corrections(scope, operation, group)
       when operation in ["move", "archive", "restore"] do
    ids = Enum.map(group, & &1.id)

    if MarkCorrection
       |> Ash.Query.filter(assessment_id in ^ids and status == :pending)
       |> Ash.exists?(scope: scope),
       do: {:error, :pending_correction},
       else: :ok
  end

  defp protected_corrections(_scope, _operation, _group), do: :ok

  defp affected_class_labels(contexts, _plan, "create"),
    do: Enum.map(contexts, & &1.class_group.label)

  defp affected_class_labels(contexts, plan, operation) do
    affected_ids =
      if operation == "marks",
        do: MapSet.new(plan.delta, & &1.assessment_id),
        else: MapSet.new(plan.assessments, & &1.id)

    contexts
    |> contexts_for_assessments(plan.assessments, affected_ids)
    |> Enum.map(& &1.class_group.label)
  end

  defp publication_contexts("marks", contexts, plan) do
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

  defp publications(_scope, [], _source, _destination, _year), do: []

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
    |> Ash.read!(scope: scope)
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

  defp targets("create", contexts, source, _destination, _plan),
    do: Enum.map(contexts, &{&1.id, source.id})

  defp targets("marks", _contexts, _source, _destination, plan),
    do: Enum.map(plan.delta, &{&1.assessment_id, &1.student_id})

  defp targets("move", _contexts, _source, destination, plan),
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
    details = Map.drop(fresh, [:assessments, :attrs])

    StaffMarkChange
    |> Ash.Changeset.for_create(
      :record,
      %{
        operation: fresh.request.operation,
        status: "pending",
        requester_id: scope.current_user.id,
        teacher_id: fresh.teacher_id,
        reason: reason,
        details: Map.put(details, :requester_name, scope.current_user.name)
      },
      scope: scope,
      authorize?: false
    )
    |> Ash.create()
  end

  defp pending_change(scope, id) do
    StaffMarkChange
    |> Ash.Query.filter(id == ^id)
    |> Ash.Query.lock(:for_update)
    |> Ash.read_one(scope: scope)
  end

  defp execute(scope, change, fresh) do
    actor = scope.current_user
    details = Map.put(change.details, :applier_name, actor.name)

    with {:ok, applying} <-
           transition(scope, change, %{status: "applying", applier_id: actor.id, details: details}),
         {:ok, notifications} <- write(scope, applying, fresh),
         {:ok, done} <-
           transition(scope, applying, %{status: "applied", applied_at: DateTime.utc_now()}),
         :ok <- store_notification(scope, done) do
      {:ok, done, notifications}
    end
  end

  defp transition(scope, change, attrs) do
    change
    |> Ash.Changeset.for_update(:transition, attrs, scope: scope, authorize?: false)
    |> Ash.update()
  end

  defp write(scope, %{operation: "create"} = change, fresh) do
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

  defp write(scope, %{operation: "marks"} = change, fresh) do
    marks =
      list_marks(scope, fresh.assessments) |> Map.new(&{{&1.assessment_id, &1.student_id}, &1})

    each(fresh.delta, fn entry ->
      current = marks[{entry.assessment_id, entry.student_id}]
      apply_mark(scope, change, current, entry)
    end)
  end

  defp write(scope, change, fresh) do
    each(fresh.assessments, fn assessment ->
      attrs =
        case change.operation do
          "move" -> %{sequence_id: fresh.request.destination_id}
          "archive" -> %{archive_batch_id: change.id}
          "restore" -> %{archive_batch_id: nil}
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

  defp store_notification(scope, change) do
    Notifications.store(
      scope,
      :staff_mark_change,
      [change.teacher_id],
      %{
        assessment: change.details.label,
        subject: change.details.subject,
        by: change.details.applier_name,
        reason: change.reason,
        operation: change.operation
      },
      "/school/marks-history/#{change.id}"
    )
  end

  defp transact(fun) do
    Repo.transaction(fn ->
      case fun.() do
        {:ok, change, notifications} -> {change, notifications}
        {:error, error} -> Repo.rollback(error)
      end
    end)
    |> case do
      {:ok, {change, notifications}} ->
        Ash.Notifier.notify(notifications)
        if change.status == "applied", do: Notifications.announce([change.teacher_id])
        {:ok, change}

      {:error, _} = error ->
        error
    end
  end
end
