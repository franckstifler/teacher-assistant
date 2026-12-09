defmodule TeacherAssistantWeb.School.CoursesLive do
  @moduledoc """
  "Mes cours" (UX refonte 2026-11-03): the signed-in teacher's courses in the
  current school as compact rows grouped by subject (« Anglais · 8 cours »), one
  per solo assignment or combined course. A row opens the course's marks page and
  shows its classes, its séquence state (« 3/39 », « 0 éval. ») and, small, the
  coefficient and the form-master badge; results and roster are the course's tabs.
  Filter pills: all, marks to enter, competence to enter (APC schools).

  Above them (spec audit follow-ups A5, from the teacher's former Bulletins view):
  the trimester / year pills and the road to the period's bulletins — each
  séquence's marks with its deadline, the councils, the publication — collapsed to
  the current step on phones. A row links to the course's statistics.
  """
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.{Organization, ReportCards, Scope}
  alias TeacherAssistant.Academics.{EntryProgress, Lock, Reference, TeacherCourses}
  alias TeacherAssistantWeb.{BulletinTimeline, Dates}

  @filters ~w(all marks competence)

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    if scope.current_workspace != nil do
      today = Reference.today()
      seq = TeacherCourses.current_sequence(scope, today)
      courses = TeacherCourses.list(scope, seq)

      {:ok,
       assign(socket,
         page_title: gettext("Mes cours"),
         courses: courses,
         resume: if(connected?(socket), do: resume_entry(scope, seq, today, courses)),
         backlog: backlog(scope, seq, courses),
         seq: seq,
         today: today,
         # Each class once, even when the teacher has it in two subjects.
         student_total: TeacherCourses.student_total(courses),
         counts: %{
           "all" => length(courses),
           "marks" => Enum.count(courses, &TeacherCourses.to_enter?/1),
           "competence" => Enum.count(courses, &(&1.competence == :missing))
         },
         apc?: Enum.any?(courses, &(&1.competence != nil)),
         notes?: Scope.module?(scope, :notes),
         periods: bulletin_periods(scope)
       )}
    else
      {:ok, push_navigate(socket, to: ~p"/school")}
    end
  end

  # The « Reste à saisir » card's figures, from the courses' séquence progress; nil
  # when nothing is left (or no séquence, no Notes module).
  defp backlog(_scope, nil, _courses), do: nil

  defp backlog(scope, _seq, courses) do
    with true <- Scope.module?(scope, :notes),
         measured = Enum.filter(courses, &(&1.students > 0)),
         evaluated = Enum.filter(measured, &(&1.progress.assessments > 0)),
         figures = %{
           missing: Enum.sum_by(evaluated, &max(&1.progress.expected - &1.progress.entered, 0)),
           courses: Enum.count(evaluated, &(&1.progress.entered < &1.progress.expected)),
           no_assessment: length(measured) - length(evaluated),
           competences: Enum.count(courses, &(&1.competence == :missing))
         },
         true <- figures.missing + figures.no_assessment + figures.competences > 0 do
      figures
    else
      _ -> nil
    end
  end

  # « 58 notes manquantes dans 2 cours · 1 cours sans évaluation ».
  defp backlog_text(figures) do
    [
      figures.missing > 0 &&
        ngettext(
          "%{count} note manquante",
          "%{count} notes manquantes",
          figures.missing
        ) <>
          " " <>
          ngettext("dans %{count} cours", "dans %{count} cours", figures.courses),
      figures.no_assessment > 0 &&
        ngettext(
          "%{count} cours sans évaluation",
          "%{count} cours sans évaluation",
          figures.no_assessment
        ),
      figures.competences > 0 &&
        ngettext(
          "%{count} compétence à renseigner",
          "%{count} compétences à renseigner",
          figures.competences
        )
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp resume_entry(_scope, nil, _today, _courses), do: nil

  defp resume_entry(scope, seq, today, courses) do
    if Scope.module?(scope, :notes) and Scope.school_verified?(scope) and
         Lock.entry_open?(seq, today) do
      # Only courses with an assessment still short of marks can be resumed.
      candidates =
        Enum.filter(courses, fn %{progress: p} ->
          p.assessments > 0 and p.entered < p.expected
        end)

      contexts = Enum.flat_map(candidates, & &1.contexts)
      entries = EntryProgress.missing_entries(scope, scope.current_academic_year, seq, contexts)

      Enum.find_value(candidates, fn course ->
        assessments = Enum.flat_map(course.contexts, &entries[&1.id].assessments)

        case Enum.find(assessments, &(MapSet.size(&1.missing) > 0)) do
          nil -> nil
          next -> %{course: course, assessment: next.assessment, count: count(next, assessments)}
        end
      end)
    end
  end

  # A combined course shares one column across its classes (one assessment per member
  # class, by label): its missing marks add up. A solo course may repeat a label.
  defp count(next, assessments) do
    [next | assessments]
    |> Enum.filter(&(&1.assessment.label == next.assessment.label))
    |> Enum.uniq_by(& &1.assessment.teaching_context_id)
    |> Enum.sum_by(&MapSet.size(&1.missing))
  end

  def handle_params(params, _uri, socket) do
    filter = if params["f"] in @filters, do: params["f"], else: "all"
    {:noreply, socket |> assign(:filter, filter) |> assign_timeline(params["period"])}
  end

  # Trimesters and the year (the séquences have their own row states), with the
  # Notes module only.
  defp bulletin_periods(%Scope{current_academic_year: nil}), do: []

  defp bulletin_periods(%Scope{current_academic_year: year} = scope) do
    if Scope.module?(scope, :notes),
      do: scope |> ReportCards.periods(year) |> Enum.reject(&match?({_, _, {:sequence, _}}, &1)),
      else: []
  end

  defp assign_timeline(%{assigns: %{periods: []}} = socket, _param),
    do: assign(socket, period_param: nil, chosen_period: nil, steps: [])

  defp assign_timeline(socket, param) do
    %{periods: periods, seq: seq, courses: courses, current_scope: scope, today: today} =
      socket.assigns

    chosen = Enum.find(periods, &(elem(&1, 0) == param))
    {param, _label, period} = chosen || default_period(periods, seq)

    published = ReportCards.published_class_ids(scope, period)
    classes = courses |> Enum.flat_map(& &1.classes) |> Enum.uniq_by(& &1.id)
    published? = classes != [] and Enum.all?(classes, &MapSet.member?(published, &1.id))

    assign(socket,
      period_param: param,
      # Kept in the filter links only when the teacher picked it.
      chosen_period: chosen && param,
      steps: BulletinTimeline.steps(period_sequences(scope, period), published?, today)
    )
  end

  # The trimester of the current séquence, else the year.
  defp default_period(periods, seq) do
    (seq &&
       Enum.find(periods, &match?({_, _, {:trimester, %{id: id}}} when id == seq.term_id, &1))) ||
      List.last(periods)
  end

  # `list_sequences` loads each séquence's grade-entry deadline.
  defp period_sequences(scope, {:trimester, term}),
    do:
      scope
      |> Organization.list_sequences(term_year(scope))
      |> Enum.filter(&(&1.term_id == term.id))

  defp period_sequences(scope, {:annual, year}), do: Organization.list_sequences(scope, year)

  defp term_year(%Scope{current_academic_year: year}), do: year

  defp period_path(params) do
    case Enum.reject(params, fn {_k, v} -> v in [nil, "all"] end) do
      [] -> ~p"/school/courses"
      query -> ~p"/school/courses?#{query}"
    end
  end

  defp filtered(courses, "marks"), do: Enum.filter(courses, &TeacherCourses.to_enter?/1)
  defp filtered(courses, "competence"), do: Enum.filter(courses, &(&1.competence == :missing))
  defp filtered(courses, _all), do: courses

  # Subjects in the order the courses come, each with its courses.
  defp by_subject(courses) do
    grouped = Enum.group_by(courses, & &1.subject)
    courses |> Enum.map(& &1.subject) |> Enum.uniq() |> Enum.map(&{&1, grouped[&1]})
  end

  defp filter_path(f, period_param), do: period_path(f: f, period: period_param)

  defp coef_label(n), do: TeacherAssistantWeb.Numbers.decimal(n, trim: true)

  defp subtitle(courses, students, seq, today) do
    base =
      ngettext("%{count} cours", "%{count} cours", length(courses)) <>
        " · " <> ngettext("%{count} élève", "%{count} élèves", students)

    cond do
      is_nil(seq) or Lock.locked?(seq, today) ->
        base

      # Entry opens later (start or `entry_opening_date`): no deadline to count to yet.
      Lock.entry_not_open?(seq, today) ->
        base <>
          " · " <>
          gettext("Séq. %{n} · saisie à partir du %{date}",
            n: seq.number,
            date: Dates.day_month(Lock.entry_opens_on(seq))
          )

      true ->
        base <>
          " · " <>
          gettext("Séq. %{n} jusqu'au %{date}",
            n: seq.number,
            date: Dates.day_month(seq.grade_entry_deadline)
          )
    end
  end

  # « Niveau 2 · 5 classes » for a combined course over several classes.
  defp row_title(%{classes: [_, _ | _] = classes, name: name}),
    do: name <> " · " <> ngettext("%{count} classe", "%{count} classes", length(classes))

  defp row_title(course), do: course.name

  # « COME 2 · ELEQ 2 — 39 él. » for a combined course, « 6 élèves » for one class.
  defp classes_line(%{classes: [_, _ | _] = classes, students: n}),
    do:
      Enum.map_join(classes, " · ", & &1.label) <>
        " — " <> ngettext("%{count} él.", "%{count} él.", n)

  defp classes_line(%{students: n}), do: ngettext("%{count} élève", "%{count} élèves", n)

  def render(assigns) do
    assigns = assign(assigns, :shown, filtered(assigns.courses, assigns.filter))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section id="courses" class="mx-auto max-w-3xl space-y-4">
        <header class="space-y-1">
          <p :if={@current_scope.current_academic_year} class="ta-eyebrow hidden sm:block">
            {gettext("Enseignement")} · {@current_scope.current_academic_year.name}
          </p>
          <h1 class="text-2xl font-semibold leading-tight sm:text-[2rem]">{gettext("Mes cours")}</h1>
          <p :if={@courses != []} id="courses-subtitle" class="text-[0.95rem] text-base-content/75">
            {subtitle(@courses, @student_total, @seq, @today)}
            <span
              :if={
                @seq && Lock.entry_open?(@seq, @today) &&
                  Dates.countdown(@seq.grade_entry_deadline, @today)
              }
              class="ta-num whitespace-nowrap font-semibold text-warning"
            >
              · {Dates.countdown(@seq.grade_entry_deadline, @today)}
            </span>
          </p>
          <a
            :if={@courses != []}
            id="print-all-class-lists"
            href={~p"/teacher/class-lists/print"}
            target="_blank"
            class="btn btn-outline btn-sm mt-2 min-h-11 gap-1.5 sm:min-h-0"
          >
            <.icon name="hero-printer" class="size-4" />
            {gettext("Imprimer mes listes de classe")}
          </a>
        </header>

        <.link
          :if={@resume}
          id="resume-mark-entry"
          navigate={
            ~p"/teacher/contexts/#{@resume.course.context_id}/marks?#{[seq: @seq.id, assessment: @resume.assessment.id, missing: "1"]}"
          }
          class="ta-section flex min-h-14 items-center justify-between gap-3 px-4 py-3 hover:bg-base-content/5"
        >
          <span class="min-w-0 space-y-1">
            <span class="block text-sm font-semibold text-primary">{gettext("Reprendre la saisie")}</span>
            <span class="block text-sm font-medium">{@resume.course.title} · {@resume.assessment.label}</span>
            <span class="block text-xs text-base-content/75">
              {ngettext("%{count} note à saisir", "%{count} notes à saisir", @resume.count)} · {gettext(
                "Échéance le %{date}",
                date: Dates.short(@seq.grade_entry_deadline)
              )}
            </span>
          </span>
          <.icon name="hero-arrow-right" class="size-4 shrink-0 text-primary" />
        </.link>

        <.link
          :if={@backlog}
          id="backlog-card"
          navigate={~p"/school/reste-a-saisir?#{[seq: @seq.id]}"}
          class="ta-section flex min-h-14 items-center justify-between gap-3 border-warning/40 bg-warning/5 px-4 py-3 hover:bg-warning/10"
        >
          <span class="min-w-0 space-y-1">
            <span class="block text-sm font-semibold">
              {gettext("Reste à saisir")} · {gettext("Séquence %{n}", n: @seq.number)}
            </span>
            <span class="block text-xs text-base-content/75">{backlog_text(@backlog)}</span>
          </span>
          <span class="flex shrink-0 items-center gap-1 text-sm font-semibold text-primary">
            {gettext("Voir la liste")} <.icon name="hero-arrow-right" class="size-4" />
          </span>
        </.link>

        <div :if={@courses == []} id="courses-empty">
          <.empty_state
            icon="hero-academic-cap"
            title={gettext("Aucun cours attribué")}
            message={
              gettext(
                "Un administrateur de l'établissement doit vous attribuer une matière dans une classe."
              )
            }
          />
        </div>

        <section :if={@courses != [] and @steps != []} id="courses-bulletins" class="space-y-3">
          <BulletinTimeline.period_pills
            id="courses-period-tabs"
            periods={@periods}
            current={@period_param}
            patch={&period_path(f: @filter, period: &1)}
          />
          <BulletinTimeline.timeline id="bulletin-timeline" steps={@steps} />
        </section>

        <.filter_pills :if={@courses != [] && @seq} id="course-filters">
          <:pill
            id="filter-all"
            patch={filter_path("all", @chosen_period)}
            count={@counts["all"]}
            current={@filter == "all"}
          >
            {gettext("Tous")}
          </:pill>
          <:pill
            id="filter-marks"
            patch={filter_path("marks", @chosen_period)}
            count={@counts["marks"]}
            current={@filter == "marks"}
          >
            {gettext("Notes à saisir")}
          </:pill>
          <:pill
            :if={@apc?}
            id="filter-competence"
            patch={filter_path("competence", @chosen_period)}
            count={@counts["competence"]}
            current={@filter == "competence"}
          >
            {gettext("Compétence")}
          </:pill>
        </.filter_pills>

        <p
          :if={@courses != [] && @shown == []}
          id="courses-filtered-empty"
          class="ta-leaf text-sm text-base-content/75"
        >
          {gettext("Aucun cours dans ce filtre.")}
        </p>

        <section
          :for={{subject, rows} <- by_subject(@shown)}
          aria-label={subject}
          class="space-y-1.5"
        >
          <h2 class="px-1 text-xs font-semibold uppercase tracking-wide text-base-content/70">
            {subject} · {ngettext("%{count} cours", "%{count} cours", length(rows))}
          </h2>
          <ul class="ta-section">
            <li
              :for={course <- rows}
              id={"course-#{course.id}"}
              class="ta-list-row !gap-0 !p-0 max-sm:flex-wrap"
            >
              <.link
                navigate={course_path(course, @seq)}
                class="flex min-h-14 min-w-0 flex-1 items-center gap-3 px-4 py-2 transition-colors hover:bg-base-content/5"
              >
                <span class="flex min-w-0 flex-1 flex-col gap-0.5">
                  <span class="flex items-center gap-2">
                    <span class="truncate text-[0.95rem] font-semibold">{row_title(course)}</span>
                    <span
                      :if={course.pp?}
                      data-role="pp"
                      title={gettext("Professeur principal")}
                      class="badge badge-xs shrink-0 border-0 bg-warning/20 font-semibold text-warning"
                    >
                      PP
                    </span>
                  </span>
                  <span class="ta-num truncate text-[0.72rem] text-base-content/70">
                    {classes_line(course)}<span :if={course.coefficient}> · {gettext("coef. %{n}",
                      n: coef_label(course.coefficient)
                    )}</span>
                  </span>
                  <span
                    :if={@seq && course.competence}
                    data-role="competence"
                    class={[
                      "text-[0.72rem]",
                      if(course.competence == :missing,
                        do: "font-semibold text-warning",
                        else: "text-base-content/70"
                      )
                    ]}
                  >
                    <%= if course.competence == :missing do %>
                      {gettext("Compétence Séq. %{n} : à saisir", n: @seq.number)}
                    <% else %>
                      {gettext("Compétence Séq. %{n} ✓", n: @seq.number)}
                    <% end %>
                  </span>
                </span>
                <.state_pill :if={@seq} progress={course.progress} />
                <.icon name="hero-chevron-right" class="size-4 shrink-0 text-base-content/70" />
              </.link>
              <%!-- Phones: the actions get their own line, labelled (no hover titles on a
              touch screen); from `sm` they sit at the row's end. --%>
              <div
                :if={Scope.module?(@current_scope, :appel) or (@seq && @notes?)}
                data-role="course-actions"
                class="flex shrink-0 max-sm:w-full max-sm:border-t max-sm:border-base-300/60"
              >
                <.link
                  :if={Scope.module?(@current_scope, :appel)}
                  id={"course-roll-calls-#{course.id}"}
                  navigate={roll_calls_path(course, @seq)}
                  aria-label={gettext("Historique des appels")}
                  class="flex min-h-11 shrink-0 items-center justify-center gap-1.5 px-3 text-xs font-medium text-primary transition-colors hover:bg-base-content/5 max-sm:flex-1 sm:min-h-14 sm:border-l sm:border-base-300/60"
                >
                  <.icon name="hero-clipboard-document-check" class="size-4" />
                  <span>{gettext("Appels")}</span>
                </.link>
                <.link
                  :if={@seq && @notes?}
                  id={"course-stats-#{course.id}"}
                  navigate={
                    ~p"/school/statistics/me?#{[period: "seq:#{@seq.id}"]}" <>
                      "#stats-row-#{course.id}"
                  }
                  aria-label={gettext("Statistiques du cours")}
                  class="flex min-h-11 shrink-0 items-center justify-center gap-1.5 border-base-300/60 px-3 text-xs font-medium text-primary transition-colors hover:bg-base-content/5 max-sm:flex-1 max-sm:border-l sm:min-h-14 sm:border-l"
                >
                  <.icon name="hero-chart-bar" class="size-4" />
                  <span>{gettext("Stats")}</span>
                </.link>
              </div>
            </li>
          </ul>
        </section>
      </section>
    </Layouts.app>
    """
  end

  # The course's marks page. A missing competence is about `seq`: its link names that
  # séquence (an explicit target, opened as is) so the competence form opens on it.
  # Any other row is a general link, so the marks page can offer the open séquences.
  defp course_path(%{competence: :missing, context_id: id}, %{id: seq_id}),
    do: ~p"/teacher/contexts/#{id}/marks?#{[seq: seq_id]}"

  defp course_path(%{context_id: id}, _seq), do: ~p"/teacher/contexts/#{id}/marks"

  # The history opens on the séquence chosen here.
  defp roll_calls_path(course, nil), do: ~p"/school/courses/#{course.context_id}/roll-calls"

  defp roll_calls_path(course, seq),
    do: ~p"/school/courses/#{course.context_id}/roll-calls?#{[seq: seq.id]}"

  @doc "« 3/39 » (amber while incomplete, green ✓ once complete) or « 0 éval. »."
  attr :progress, :map, required: true

  def state_pill(assigns) do
    ~H"""
    <span
      data-role="progress"
      class={[
        "ta-num shrink-0 whitespace-nowrap rounded-full px-2 py-1 text-[0.72rem] font-semibold",
        state_tone(@progress)
      ]}
    >
      <%= cond do %>
        <% @progress.assessments == 0 -> %>
          {gettext("0 éval.")}
        <% @progress.expected > 0 and @progress.entered >= @progress.expected -> %>
          {@progress.entered}/{@progress.expected} ✓
        <% true -> %>
          {@progress.entered}/{@progress.expected}
      <% end %>
    </span>
    """
  end

  defp state_tone(%{assessments: 0}), do: "bg-warning/15 text-warning"

  defp state_tone(%{entered: e, expected: x}) when x > 0 and e >= x,
    do: "bg-success/15 text-success"

  defp state_tone(_progress), do: "bg-warning/15 text-warning"
end
