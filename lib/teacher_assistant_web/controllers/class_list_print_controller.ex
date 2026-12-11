defmodule TeacherAssistantWeb.ClassListPrintController do
  @moduledoc """
  Spec 2026-10-31 §1: the class list on paper. The official roster (A) and the
  working list (B) are for the people who manage the class — the register tab's rule;
  a teacher prints only the working list, for a course of their own, pre-filled.
  """
  use TeacherAssistantWeb, :controller

  plug TeacherAssistantWeb.Plug.SchoolAccess

  alias TeacherAssistant.{Curriculum, Enrollment, Organization, ReportCards}
  alias TeacherAssistant.Accounts.User
  alias TeacherAssistant.Academics.{SchoolTemplates, StaffMarks}
  alias TeacherAssistantWeb.School.ClassShell

  def roster(conn, %{"id" => id}) do
    with %{current_workspace: %{}} = scope <- conn.assigns.current_scope,
         {:ok, cg} <- Enrollment.fetch_owned_class_group(scope, id),
         true <- ClassShell.allowed?(scope, cg, :register) do
      render_rosters(conn, [roster_sheet(scope, cg)], list_title(cg))
    else
      _ -> redirect(conn, to: ~p"/school")
    end
  end

  @doc """
  Every class's official roster of the current year, one A4 page per class in the
  school's class order — for those who manage every class (head, censeur, surveillant).
  """
  def roster_all(conn, _params) do
    with %{current_workspace: %{}, current_academic_year: %{} = year} = scope <-
           conn.assigns.current_scope,
         true <- Enrollment.can_manage_register?(scope),
         [_ | _] = classes <- Enrollment.list_class_groups(scope, year) do
      sheets =
        classes
        |> Enum.sort_by(&SchoolTemplates.class_sort_key/1)
        |> Enum.map(&roster_sheet(scope, &1))

      render_rosters(conn, sheets, gettext("Listes de classe") <> " — " <> year.name)
    else
      [] ->
        conn
        |> put_flash(:info, gettext("Aucune classe cette année : pas de liste à imprimer."))
        |> redirect(to: ~p"/school/classes")

      _ ->
        redirect(conn, to: ~p"/school")
    end
  end

  # One class's page: its own header and language, as the single print.
  defp roster_sheet(scope, cg) do
    template = ReportCards.template(scope, cg)
    year = Organization.class_year(scope, cg)
    form_master = Enrollment.form_master(scope, cg)

    %{
      cg: cg,
      year: year && year.name,
      form_master: form_master && User.display_name(form_master),
      rows: numbered(Enrollment.list_roster(scope, cg)),
      template: template,
      lang: template.language,
      head_name: ReportCards.head_name(scope)
    }
  end

  defp render_rosters(conn, sheets, title) do
    conn
    |> put_layout(false)
    |> put_root_layout(false)
    |> render(:roster, sheets: sheets, title: title)
  end

  def working(conn, %{"id" => id}) do
    with %{current_workspace: %{}} = scope <- conn.assigns.current_scope,
         {:ok, cg} <- Enrollment.fetch_owned_class_group(scope, id),
         true <- ClassShell.allowed?(scope, cg, :register) do
      render_working(conn, scope, [sheet(scope, cg, nil)], list_title(cg))
    else
      _ -> redirect(conn, to: ~p"/school")
    end
  end

  def teacher(conn, %{"id" => ctx_id}) do
    with %{current_workspace: %{}} = scope <- conn.assigns.current_scope,
         {:ok, ctx} <- Curriculum.fetch_assigned_teaching_context(scope, ctx_id),
         {:ok, _cg} <- Enrollment.fetch_owned_class_group(scope, ctx.class_group_id) do
      # A combined course prints one page per member class, like « Mes listes ».
      {title, contexts} = Curriculum.course_of_context(scope, ctx)
      sheets = Enum.map(contexts, &sheet(scope, &1.class_group, &1.subject))
      render_working(conn, scope, sheets, gettext("Liste de classe") <> " — " <> title)
    else
      _ -> redirect(conn, to: ~p"/school")
    end
  end

  @doc """
  Every working list of the signed-in teacher's courses this year, one A4 page per
  course (a combined course gives one page per class), in class order — for their
  mark sheets.
  """
  def teacher_all(conn, _params) do
    with %{current_workspace: %{}} = scope <- conn.assigns.current_scope,
         [_ | _] = contexts <- my_contexts(scope) do
      sheets = Enum.map(contexts, &sheet(scope, &1.class_group, &1.subject))
      render_working(conn, scope, sheets, gettext("Mes listes de classe"))
    else
      [] ->
        conn
        |> put_flash(:info, gettext("Aucun cours attribué : pas de liste à imprimer."))
        |> redirect(to: ~p"/school/courses")

      _ ->
        redirect(conn, to: ~p"/school")
    end
  end

  @doc """
  « Fiche de notes » (spec 2026-12-11 B): the working list of a course (`course=`) or of
  every course of a class (`class=`), for the Proviseur/Censeur to hand to teachers who
  report marks on paper. One column per séquence of the year, the pupils taking the
  subject numbered as on « Saisie rapide », a line for the teacher's signature.
  """
  def marks_sheet(conn, params) do
    with %{current_workspace: %{}, current_academic_year: %{} = year} = scope <-
           conn.assigns.current_scope,
         true <- StaffMarks.manage?(scope),
         {:ok, courses} <- StaffMarks.courses(scope, year),
         [first | _] = picked <- pick_courses(courses, params) do
      sequences = Organization.list_sequences(scope, year)
      sheets = Enum.map(picked, &marks_sheet_page(scope, &1, sequences))

      title =
        if match?(%{"course" => _}, params),
          do:
            gettext("Fiche de notes") <> " — " <> first.class_group.label <> " " <> first.subject,
          else: gettext("Fiches de notes") <> " — " <> first.class_group.label

      render_working(conn, scope, sheets, title)
    else
      [] ->
        conn
        |> put_flash(:error, gettext("Aucun cours à imprimer pour ce choix."))
        |> redirect(to: ~p"/school/quick-entry")

      _ ->
        redirect(conn, to: ~p"/school")
    end
  end

  # `course=` wins over `class=`, as in the title.
  defp pick_courses(courses, %{"course" => id}), do: Enum.filter(courses, &(&1.id == id))

  defp pick_courses(courses, %{"class" => id}),
    do:
      courses
      |> Enum.filter(&(&1.class_group_id == id))
      |> Enum.sort_by(&String.downcase(&1.subject || ""))

  defp pick_courses(_courses, _params), do: []

  defp marks_sheet_page(scope, course, sequences) do
    exempt = Curriculum.exempt_student_ids(scope, course)

    rows =
      scope
      |> Enrollment.list_roster(course.class_group)
      |> Enum.reject(&MapSet.member?(exempt, &1.student.id))
      |> numbered()

    scope
    |> sheet(course.class_group, course.subject)
    |> Map.merge(%{
      teacher: course.teacher && User.display_name(course.teacher),
      rows: rows,
      density: density(length(rows)),
      heading: gettext("FICHE DE NOTES"),
      columns: Enum.map(sequences, &"S#{&1.number}"),
      signature?: true
    })
  end

  defp my_contexts(scope) do
    scope
    |> Curriculum.list_units_for_scope()
    |> Enum.flat_map(fn
      {:solo, tc} -> [tc]
      {:course, course} -> Curriculum.contexts_of_course!(course.id, scope: scope)
    end)
    # `:class_group` is multitenant: the load needs the scope.
    |> Ash.load!(:class_group, scope: scope)
    |> Enum.reject(&is_nil(&1.class_group))
    |> Enum.sort_by(&{SchoolTemplates.class_sort_key(&1.class_group), &1.subject})
  end

  defp sheet(scope, cg, subject) do
    year = Organization.class_year(scope, cg)
    rows = numbered(Enrollment.list_roster(scope, cg))

    %{
      cg: cg,
      year: year && year.name,
      subject: subject,
      teacher: subject && User.display_name(scope.current_user),
      rows: rows,
      density: density(length(rows)),
      heading: gettext("LISTE DE CLASSE"),
      columns: List.duplicate("", 6),
      signature?: false
    }
  end

  defp list_title(cg), do: gettext("Liste de classe") <> " — " <> cg.label

  defp render_working(conn, scope, sheets, title) do
    conn
    |> put_layout(false)
    |> put_root_layout(false)
    |> render(:working, school: scope.current_workspace.name, sheets: sheets, title: title)
  end

  # Spec §1 B: one A4 page up to 70 students.
  defp density(count) when count <= 40, do: "normal"
  defp density(count) when count <= 55, do: "compact"
  defp density(_count), do: "dense"

  defp numbered(rows), do: Enum.with_index(rows, 1)
end
