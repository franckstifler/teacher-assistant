defmodule TeacherAssistant.Academics.MarksBacklog do
  @moduledoc """
  « Reste à saisir » (2026-12-09): one teacher's marks still to enter in a séquence,
  course by course — each evaluation with the pupils still without a mark, the
  courses with no evaluation yet, the APC competence still to write. The censeur and
  the teacher see the same list.

  Expected pupils are exactly `EntryProgress.missing_entries/4`'s: the class on the
  séquence's first day still there today, minus exemptions; any saved mark (ABS, ABJ
  included) counts as entered. A combined course comes class by class.
  """
  use Gettext, backend: TeacherAssistantWeb.Gettext

  require Ash.Query

  alias TeacherAssistant.{Accounts, Assessment, Organization, Scope}
  alias TeacherAssistant.Accounts.{SchoolRole, User}

  alias TeacherAssistant.Academics.{
    AcademicYear,
    EntryProgress,
    Lock,
    SchoolTemplates,
    Sequence,
    Student,
    TeachingContext
  }

  @doc "Whether `scope` may see any teacher's list (who opens Suivi des séquences)."
  def staff?(%Scope{} = scope), do: Organization.can_manage_calendar?(scope)

  @doc """
  The séquence shown: `id` if it is one of `sequences`, else the first open for entry
  on `today`, else the calendar's default; nil without séquences.
  """
  def pick_sequence([], _id, _today), do: nil

  def pick_sequence(sequences, id, today) when is_binary(id),
    do: Enum.find(sequences, &(&1.id == id)) || pick_sequence(sequences, nil, today)

  def pick_sequence(sequences, _id, today),
    do:
      Enum.find(sequences, &Lock.entry_open?(&1, today)) ||
        Assessment.default_sequence(sequences, today)

  @doc """
  Whose list `scope` sees: for staff, the active member whose user id is
  `teacher_id`; anyone else (or an unknown id) gets their own.
  """
  def visible_teacher(%Scope{current_user: me} = scope, teacher_id) do
    with true <- is_binary(teacher_id) and teacher_id != me.id,
         true <- staff?(scope),
         %{user: %User{} = user} <-
           Enum.find(Accounts.list_members(scope), &(&1.user_id == teacher_id)) do
      user
    else
      _ -> me
    end
  end

  @doc """
  `teacher`'s backlog in `seq`:

      %{teacher, sequence, missing, no_assessment, competences, courses: [course]}

  `course` is `%{context_id, class_group, class_label, subject, students, competence_missing?,
  evaluations: [%{id, label, max_score, missing: [%{id, name}], complete?}]}`, by
  class then subject; evaluations in date order, pupils by name. `missing` counts the
  marks still to enter, `no_assessment` the courses with pupils and no evaluation,
  `competences` the competences still to write.
  """
  def for_teacher(%Scope{} = scope, %AcademicYear{} = year, %Sequence{} = seq, %User{} = teacher) do
    contexts = teacher_contexts(scope, year, teacher)
    entries = EntryProgress.missing_entries(scope, year, seq, contexts)
    competences = Assessment.competences_due(scope, seq, Enum.map(contexts, & &1.id))
    max_scores = max_scores(scope, entries)
    names = names(scope, entries)

    courses =
      Enum.map(contexts, fn tc ->
        %{students: students, assessments: pending} = Map.fetch!(entries, tc.id)
        count = MapSet.size(students)

        %{
          context_id: tc.id,
          class_group: tc.class_group,
          class_label: tc.class_group.label,
          subject: subject_name(tc),
          students: count,
          competence_missing?: competences != nil and count > 0 and is_nil(competences[tc.id]),
          evaluations: Enum.map(pending, &evaluation(&1, names, max_scores))
        }
      end)

    %{
      teacher: teacher,
      sequence: seq,
      courses: courses,
      missing: courses |> Enum.flat_map(& &1.evaluations) |> Enum.sum_by(&length(&1.missing)),
      no_assessment: Enum.count(courses, &(&1.evaluations == [] and &1.students > 0)),
      competences: Enum.count(courses, & &1.competence_missing?)
    }
  end

  @doc """
  The teacher's backlog in the first séquence of the year open for entry on `today`
  that still has something left; nil when every open séquence is done (or none is
  open). Two séquences can be open at once: the older one, about to lock, first.
  """
  def first_pending(%Scope{current_academic_year: year} = scope, %User{} = teacher, today) do
    scope
    |> Organization.list_sequences(year)
    |> Enum.filter(&Lock.entry_open?(&1, today))
    |> Enum.find_value(fn seq ->
      backlog = for_teacher(scope, year, seq, teacher)
      if not done?(backlog), do: backlog
    end)
  end

  @doc "How many courses have marks still to enter."
  def courses_short(%{courses: courses}),
    do: Enum.count(courses, fn c -> Enum.any?(c.evaluations, &(not &1.complete?)) end)

  @doc "Whether « Relancer » has something to send: marks missing or a course without evaluation."
  def remindable?(%{missing: missing, no_assessment: none}), do: missing + none > 0

  @doc "Whether nothing is left: every mark entered, every course evaluated and its competence written."
  def done?(%{missing: 0, no_assessment: 0, competences: 0}), do: true
  def done?(_backlog), do: false

  @doc """
  The ready-to-send message (WhatsApp): greeting, the séquence and its deadline, one
  line per unfinished evaluation or course, the link, then `sender` and their role.
  """
  def message(backlog, sender, role, url) do
    %{teacher: teacher, sequence: seq} = backlog

    header =
      gettext(
        "Bonjour %{name},\nvoici ce qui reste à saisir pour la Séquence %{number} (date limite : %{date}) :",
        name: User.display_name(teacher),
        number: seq.number,
        date: Calendar.strftime(seq.grade_entry_deadline, "%d/%m/%Y")
      )

    lines = Enum.flat_map(backlog.courses, &message_lines/1)

    signature =
      [sender, role]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(", ")

    [header, "", Enum.join(lines, "\n"), "", url, "", signature]
    |> Enum.join("\n")
    |> String.trim_trailing()
  end

  @doc "The role shown after the sender's name: their school role's label, nil without one."
  def role_label(%Scope{current_role: nil}), do: nil
  def role_label(%Scope{current_role: role}), do: SchoolRole.label(role)

  # --- Lines of the message --------------------------------------------------------

  defp message_lines(%{students: 0}), do: []

  defp message_lines(%{evaluations: [], competence_missing?: competence?} = course) do
    ["• #{course_title(course)} : #{gettext("aucune évaluation créée")}"] ++
      competence_line(course, competence?)
  end

  defp message_lines(course) do
    evaluations =
      for %{missing: [_ | _] = missing} = ev <- course.evaluations do
        "• #{course_title(course)} – #{ev.label} : #{who(missing, course.students)}"
      end

    evaluations ++ competence_line(course, course.competence_missing?)
  end

  defp competence_line(course, true),
    do: ["• #{course_title(course)} : #{gettext("compétence non renseignée")}"]

  defp competence_line(_course, _), do: []

  defp who(missing, students) when length(missing) == students,
    do:
      ngettext(
        "aucune note saisie (%{count} élève)",
        "aucune note saisie (%{count} élèves)",
        students
      )

  defp who(missing, _students), do: Enum.map_join(missing, ", ", & &1.name)

  defp course_title(course), do: "#{course.class_label} #{course.subject}"

  # --- Loading -----------------------------------------------------------------------

  # The teacher's courses this year that have a class, class order then subject.
  defp teacher_contexts(scope, %AcademicYear{id: year_id}, %User{id: user_id}) do
    TeachingContext
    |> Ash.Query.filter(
      academic_year_id == ^year_id and teacher_user_id == ^user_id and not is_nil(class_group_id)
    )
    |> Ash.Query.load([:class_group, :catalog_subject])
    |> Ash.read!(scope: scope)
    |> Enum.sort_by(&{SchoolTemplates.class_sort_key(&1.class_group), subject_name(&1)})
  end

  defp subject_name(%{catalog_subject: %{name: name}}), do: name
  defp subject_name(%{subject: subject}), do: subject

  defp evaluation(%{assessment: a, missing: missing}, names, max_scores) do
    pupils =
      missing
      |> Enum.map(&%{id: &1, name: Map.get(names, &1, "")})
      |> Enum.sort_by(&String.downcase(&1.name))

    %{
      id: a.id,
      label: a.label,
      max_score: Map.get(max_scores, a.id),
      missing: pupils,
      complete?: pupils == []
    }
  end

  defp max_scores(scope, entries) do
    case for(%{assessments: list} <- Map.values(entries), %{assessment: a} <- list, do: a.id) do
      [] ->
        %{}

      ids ->
        TeacherAssistant.Academics.Assessment
        |> Ash.Query.filter(id in ^ids)
        |> Ash.Query.select([:id, :max_score])
        |> Ash.read!(scope: scope)
        |> Map.new(&{&1.id, &1.max_score})
    end
  end

  defp names(scope, entries) do
    ids =
      for %{assessments: list} <- Map.values(entries),
          %{missing: missing} <- list,
          id <- missing,
          uniq: true,
          do: id

    case ids do
      [] ->
        %{}

      ids ->
        Student
        |> Ash.Query.filter(id in ^ids)
        |> Ash.Query.select([:id, :full_name])
        |> Ash.read!(scope: scope)
        |> Map.new(&{&1.id, &1.full_name})
    end
  end
end
