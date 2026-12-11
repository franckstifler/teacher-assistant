defmodule TeacherAssistant.Academics.QuickEntry do
  @moduledoc """
  « Saisie rapide » (spec 2026-12-11 B): the Proviseur or Censeur types a teacher's paper
  sheet — one class, one subject, one column per séquence — for every séquence open for
  entry, on one grid.

  A séquence where the course has no evaluation yet shows one placeholder column
  (« Séquence N »); its first mark creates the evaluation (for every member class of a
  combined course). Marks go through `Assessment.upsert_marks/3`, so the mark policies,
  entry windows and journal apply as for the teacher. A séquence whose term already has a
  published bulletin for the class is read-only here: such changes go through « Gestion
  des notes » and its approval.
  """
  require Ash.Query

  alias TeacherAssistant.{
    Accounts,
    Assessment,
    Curriculum,
    Enrollment,
    Notifications,
    Organization,
    Repo
  }

  alias TeacherAssistant.Accounts.User

  alias TeacherAssistant.Academics.{
    AssessmentWriteLock,
    BulletinPublication,
    Lock,
    Mark,
    MarkEntry,
    StaffMarks,
    TeachingContext
  }

  @placeholder "new-"

  @doc """
  The grid of the course `course_id` (a class course of the year):
  `%{course, combined?, columns, closed, rows}`. `{:error, :forbidden}` for anyone but
  the Proviseur/Censeur of a verified school, `{:error, :invalid}` for an unknown course.
  """
  def grid(scope, course_id) do
    with :ok <- allowed(scope),
         {:ok, course, year} <- course(scope, course_id) do
      {:ok, build(scope, course, year)}
    end
  end

  @doc """
  Saves the value typed for `student_id` in the column `key` and returns the new grid.
  Errors: `:unreadable`, `:out_of_range`, `:read_only`, `:closed` (the séquence is no
  longer open), `:invalid`, `:forbidden`, or what the mark write refuses.
  """
  def save(scope, course_id, key, student_id, raw) do
    with {:ok, grid} <- grid(scope, course_id),
         {:ok, column} <- find_column(grid, key),
         :ok <- writable(column),
         :ok <- on_roster(grid, student_id),
         {:ok, entry} <- parse(raw, column.max),
         :write <- if(placeholder_blank?(column, entry), do: {:ok, grid}, else: :write),
         {:ok, assessment} <- assessment(scope, grid.course, column),
         :ok <-
           Assessment.upsert_marks(scope, assessment, [Map.put(entry, :student_id, student_id)]) do
      grid(scope, course_id)
    end
  end

  @doc """
  Tells the course's teacher that staff changed marks already in `column` (the same
  « Notes modifiées » notice as « Gestion des notes »), linking to their marks page.
  """
  def notify_teacher(scope, course, column) do
    recipients =
      Enum.reject([course.teacher_user_id], &(is_nil(&1) or &1 == scope.current_user.id))

    Notifications.deliver(
      scope,
      :staff_mark_change,
      recipients,
      %{
        operation: :marks,
        assessment: column.label,
        subject: course.subject,
        classes: course.class_group.label,
        sequence: column.sequence.number,
        by: User.display_name(scope.current_user)
      },
      "/teacher/contexts/#{course.id}/marks"
    )
  end

  # --- access ----------------------------------------------------------------------

  defp allowed(scope), do: if(StaffMarks.manage?(scope), do: :ok, else: {:error, :forbidden})

  defp course(scope, id) do
    with {:ok, id} <- Ecto.UUID.cast(id || ""),
         {:ok, %{class_group_id: class_id} = course} when is_binary(class_id) <-
           Ash.get(TeachingContext, id, scope: scope, load: [:class_group, :teacher]),
         %{status: status} = year when status != :closed <-
           Organization.class_year(scope, course) do
      {:ok, course, year}
    else
      _ -> {:error, :invalid}
    end
  end

  # --- the grid --------------------------------------------------------------------

  defp build(scope, course, year) do
    {open, closed} =
      scope |> Organization.list_sequences(year) |> Enum.split_with(&Lock.entry_open?/1)

    published = published_terms(scope, course, year)
    default_max = default_max(scope)

    columns =
      Enum.flat_map(open, fn seq ->
        read_only? = MapSet.member?(published, nil) or MapSet.member?(published, seq.term_id)

        case Assessment.list_assessments(scope, course, seq) do
          [] ->
            [column(@placeholder <> seq.id, seq, nil, label(seq), default_max, read_only?)]

          assessments ->
            for a <- assessments, do: column(a.id, seq, a, a.label, a.max_score, read_only?)
        end
      end)

    exempt = Curriculum.exempt_student_ids(scope, course)

    students =
      for %{student: student} <- Enrollment.list_roster(scope, course.class_group),
          not MapSet.member?(exempt, student.id),
          do: student

    marks = marks(scope, columns)

    rows =
      students
      |> Enum.with_index(1)
      |> Enum.map(fn {student, number} ->
        values =
          Map.new(columns, fn column ->
            {column.key, value(marks[{column.assessment && column.assessment.id, student.id}])}
          end)

        %{number: number, student: student, values: values}
      end)

    columns =
      Enum.map(columns, fn column ->
        %{column | filled: Enum.count(rows, &(&1.values[column.key] != ""))}
      end)

    %{
      course: course,
      combined?: not is_nil(course.combined_course_id),
      columns: columns,
      closed: closed,
      rows: rows
    }
  end

  defp column(key, seq, assessment, label, max, read_only?),
    do: %{
      key: key,
      sequence: seq,
      assessment: assessment,
      label: label,
      max: max,
      read_only?: read_only?,
      filled: 0
    }

  defp label(seq), do: "Séquence #{seq.number}"

  defp value(nil), do: ""
  defp value(mark), do: MarkEntry.format(mark.status, mark.score)

  defp marks(scope, columns) do
    case for(%{assessment: %{id: id}} <- columns, do: id) do
      [] ->
        %{}

      ids ->
        Mark
        |> Ash.Query.for_read(:for_assessments, %{assessment_ids: ids}, scope: scope)
        |> Ash.read!()
        |> Map.new(&{{&1.assessment_id, &1.student_id}, &1})
    end
  end

  # Term ids with a published bulletin for the class; `nil` = an annual one (all terms).
  defp published_terms(scope, course, year) do
    BulletinPublication
    |> Ash.Query.filter(
      academic_year_id == ^year.id and class_group_id == ^course.class_group_id and
        status == :published
    )
    |> Ash.Query.select([:term_id])
    |> Ash.read!(scope: scope)
    |> MapSet.new(& &1.term_id)
  end

  defp default_max(scope) do
    case Accounts.fetch_school_profile(scope) do
      {:ok, %{default_max_score: %Decimal{} = max}} -> max
      _ -> Decimal.new(20)
    end
  end

  # --- saving ----------------------------------------------------------------------

  # The page may still send a placeholder's key after its evaluation was created (two
  # quick saves): it then means the séquence's evaluation of that name.
  defp find_column(grid, @placeholder <> seq_id = key) do
    case Enum.find(grid.columns, &(&1.key == key)) ||
           Enum.find(grid.columns, &(&1.sequence.id == seq_id and &1.label == label(&1.sequence))) do
      nil -> {:error, :closed}
      column -> {:ok, column}
    end
  end

  defp find_column(grid, key) do
    case Enum.find(grid.columns, &(&1.key == key)) do
      nil -> {:error, :closed}
      column -> {:ok, column}
    end
  end

  # Nothing to clear in a séquence without evaluation: no empty « Séquence N » is created.
  defp placeholder_blank?(%{assessment: nil}, %{score: nil} = entry),
    do: not Map.has_key?(entry, :status)

  defp placeholder_blank?(_column, _entry), do: false

  defp writable(%{read_only?: true}), do: {:error, :read_only}
  defp writable(_column), do: :ok

  defp on_roster(grid, student_id),
    do:
      if(Enum.any?(grid.rows, &(&1.student.id == student_id)), do: :ok, else: {:error, :invalid})

  defp parse(raw, max) do
    case MarkEntry.parse(raw) do
      {:ok, :blank} ->
        {:ok, %{score: nil}}

      {:ok, status} when status in [:absent, :excused] ->
        {:ok, %{score: nil, status: status}}

      {:ok, {:graded, score}} ->
        if Decimal.compare(score, 0) == :lt or Decimal.compare(score, max) == :gt,
          do: {:error, :out_of_range},
          else: {:ok, %{score: score}}

      :error ->
        {:error, :unreadable}
    end
  end

  defp assessment(_scope, _course, %{assessment: %{} = assessment}), do: {:ok, assessment}

  # A placeholder's first mark creates « Séquence N ». Under the classes' write lock and
  # after a fresh look, so two people starting the same column at once make one evaluation.
  defp assessment(scope, course, column) do
    Repo.transaction(fn ->
      AssessmentWriteLock.classes(class_ids(scope, course))

      existing =
        scope
        |> Assessment.list_assessments(course, column.sequence)
        |> Enum.find(&(&1.label == column.label))

      case existing || create(scope, course, column) do
        {:error, reason} -> Repo.rollback(reason)
        {:ok, assessment} -> assessment
        assessment -> assessment
      end
    end)
  end

  defp class_ids(_scope, %{combined_course_id: nil, class_group_id: id}), do: [id]

  defp class_ids(scope, %{combined_course_id: id}),
    do: id |> Curriculum.contexts_of_course!(scope: scope) |> Enum.map(& &1.class_group_id)

  defp create(scope, %{combined_course_id: nil} = course, column),
    do: Assessment.create_assessment(scope, course, column.sequence, %{label: column.label})

  defp create(scope, course, column) do
    with {:ok, combined} <- Curriculum.get_course(scope, course.combined_course_id),
         {:ok, created} <-
           Assessment.create_combined_assessment(scope, combined, column.sequence, %{
             label: column.label
           }) do
      case Enum.find(created, &(&1.teaching_context_id == course.id)) do
        nil -> {:error, :invalid}
        assessment -> {:ok, assessment}
      end
    end
  end
end
