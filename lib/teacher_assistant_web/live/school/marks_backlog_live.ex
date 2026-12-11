defmodule TeacherAssistantWeb.School.MarksBacklogLive do
  @moduledoc """
  « Reste à saisir » (2026-12-09): one teacher's marks still to enter in a séquence
  (`MarksBacklog`), course → evaluation → the pupils without a mark, the courses with
  no evaluation, the competence to write. `?seq=` picks the séquence (else the first
  open one, else the calendar's default); `?teacher=` (a user id) is read for the
  administration only — anyone else sees their own list.

  The administration copies it as a message, prints it, or sends « Relancer »; the
  teacher gets « Saisir » on each evaluation (the marks page on its missing pupils).
  """
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.{Assessment, Organization, Scope}
  alias TeacherAssistant.Accounts.User
  alias TeacherAssistant.Academics.{Lock, MarksBacklog, Reference, StaffMarks}
  alias TeacherAssistantWeb.Dates

  # Names shown before « et N autres » on screen; the message and the print list all.
  @shown_names 8

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    if scope.current_workspace != nil and scope.current_academic_year != nil and
         Scope.module?(scope, :notes) do
      year = scope.current_academic_year

      {:ok,
       assign(socket,
         page_title: gettext("Reste à saisir"),
         year: year,
         sequences: Organization.list_sequences(scope, year),
         staff?: MarksBacklog.staff?(scope),
         quick_entry?: StaffMarks.manage?(scope),
         today: Reference.today(),
         backlog: nil,
         seq: nil
       )}
    else
      {:ok, push_navigate(socket, to: ~p"/school")}
    end
  end

  def handle_params(params, _uri, socket) do
    %{current_scope: scope, sequences: sequences, year: year, today: today} = socket.assigns
    teacher = MarksBacklog.visible_teacher(scope, params["teacher"])

    case MarksBacklog.pick_sequence(sequences, params["seq"], today) do
      nil ->
        {:noreply,
         assign(socket,
           teacher: teacher,
           own?: teacher.id == scope.current_user.id,
           seq: nil,
           switch: [],
           backlog: nil,
           message: nil
         )}

      seq ->
        backlog = MarksBacklog.for_teacher(scope, year, seq, teacher)

        {:noreply,
         assign(socket,
           teacher: teacher,
           own?: teacher.id == scope.current_user.id,
           seq: seq,
           switch: switch(sequences, seq, today),
           backlog: backlog,
           message: message(scope, backlog)
         )}
    end
  end

  def handle_event("remind", _params, %{assigns: %{staff?: true}} = socket) do
    %{current_scope: scope, year: year, seq: seq, teacher: teacher} = socket.assigns
    {:ok, sent} = Assessment.remind_teachers(scope, year, seq, [teacher.id])

    message =
      if sent == 0,
        do: gettext("Déjà relancé aujourd'hui, ou rien à relancer."),
        else: ngettext("%{count} rappel envoyé.", "%{count} rappels envoyés.", sent)

    {:noreply, put_flash(socket, :info, message)}
  end

  def handle_event("remind", _params, socket), do: {:noreply, socket}

  # The séquences to switch between: the open ones (and the one shown), when more
  # than one.
  defp switch(sequences, seq, today) do
    case Enum.filter(sequences, &(&1.id == seq.id or Lock.entry_open?(&1, today))) do
      [_, _ | _] = several -> several
      _ -> []
    end
  end

  defp message(%Scope{} = scope, backlog) do
    url = url(~p"/school/reste-a-saisir?#{[seq: backlog.sequence.id]}")

    MarksBacklog.message(
      backlog,
      User.display_name(scope.current_user),
      MarksBacklog.role_label(scope),
      url
    )
  end

  defp backlog_path(seq, teacher, own?) do
    query = if own?, do: [seq: seq.id], else: [seq: seq.id, teacher: teacher.id]
    ~p"/school/reste-a-saisir?#{query}"
  end

  defp print_path(seq, teacher),
    do: ~p"/school/reste-a-saisir/print?#{[seq: seq.id, teacher: teacher.id]}"

  defp marks_path(course, seq, nil),
    do: ~p"/teacher/contexts/#{course.context_id}/marks?#{[seq: seq.id]}"

  defp marks_path(course, seq, evaluation),
    do:
      ~p"/teacher/contexts/#{course.context_id}/marks?#{[seq: seq.id, assessment: evaluation.id, missing: "1"]}"

  defp max_score(nil), do: nil

  defp max_score(%Decimal{} = d),
    do: "/" <> (d |> Decimal.normalize() |> Decimal.to_string(:normal))

  def render(assigns) do
    {done, pending} =
      Enum.split_with((assigns.backlog && assigns.backlog.courses) || [], &course_done?/1)

    assigns = assign(assigns, shown_names: @shown_names, pending: pending, done: done)

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section id="backlog" class="mx-auto max-w-3xl space-y-4">
        <header class="space-y-1">
          <.link
            :if={@staff? and not @own?}
            navigate={~p"/school/sequences?#{[seq: @seq && @seq.id]}"}
            class="inline-flex min-h-11 items-center gap-1 text-sm text-base-content/75 hover:text-base-content sm:min-h-0"
          >
            <.icon name="hero-arrow-left" class="size-4" /> {gettext("Suivi de la saisie")}
          </.link>
          <h1 class="text-2xl font-semibold leading-tight sm:text-[2rem]">
            {gettext("Reste à saisir")}
          </h1>
          <p id="backlog-teacher" class="text-[0.95rem] text-base-content/75">
            {User.display_name(@teacher)}
            <span :if={@seq}>
              · {gettext("Séquence %{n}", n: @seq.number)}
              <span :if={@seq.grade_entry_deadline} class="whitespace-nowrap">
                · {gettext("saisie jusqu'au %{date}", date: Dates.short(@seq.grade_entry_deadline))}
              </span>
            </span>
          </p>
        </header>

        <div :if={@seq == nil} id="backlog-no-sequence">
          <.empty_state
            icon="hero-calendar"
            title={gettext("Aucune séquence")}
            message={gettext("Le calendrier de l'année n'a pas encore de séquence.")}
          />
        </div>

        <div :if={@seq} class="space-y-4">
          <nav :if={@switch != []} id="backlog-switch" class="flex flex-wrap gap-2">
            <.link
              :for={s <- @switch}
              id={"backlog-seq-#{s.id}"}
              patch={backlog_path(s, @teacher, @own?)}
              class={[
                "btn btn-sm min-h-11 rounded-full sm:min-h-0",
                if(s.id == @seq.id, do: "btn-primary", else: "btn-outline")
              ]}
            >
              {gettext("Séq. %{n}", n: s.number)}
            </.link>
          </nav>

          <div id="backlog-totals" class="flex flex-wrap gap-2">
            <span :if={MarksBacklog.done?(@backlog)} class="badge badge-success badge-lg">
              {gettext("Tout est saisi ✓")}
            </span>
            <span :if={@backlog.missing > 0} class="badge badge-warning badge-lg">
              {ngettext("%{count} note manquante", "%{count} notes manquantes", @backlog.missing)}
            </span>
            <span :if={@backlog.no_assessment > 0} class="badge badge-warning badge-lg">
              {ngettext(
                "%{count} cours sans évaluation",
                "%{count} cours sans évaluation",
                @backlog.no_assessment
              )}
            </span>
            <span :if={@backlog.competences > 0} class="badge badge-warning badge-lg">
              {ngettext(
                "%{count} compétence à renseigner",
                "%{count} compétences à renseigner",
                @backlog.competences
              )}
            </span>
          </div>

          <div :if={@staff? and not MarksBacklog.done?(@backlog)} class="space-y-2">
            <div class="flex flex-wrap gap-2">
              <button
                id="backlog-copy"
                type="button"
                class="btn btn-primary btn-sm min-h-11 gap-1.5 sm:min-h-0"
                phx-click={
                  JS.dispatch("phx:copy",
                    detail: %{
                      text: @message,
                      status: "backlog-copy-status",
                      success: gettext("Message copié : collez-le dans WhatsApp."),
                      failure: gettext("Copie impossible : sélectionnez le message ci-dessous.")
                    }
                  )
                  |> JS.set_attribute({"open", ""}, to: "#backlog-message")
                }
              >
                <.icon name="hero-clipboard-document" class="size-4" />
                {gettext("Copier le message")}
              </button>
              <a
                id="backlog-print"
                href={print_path(@seq, @teacher)}
                target="_blank"
                class="btn btn-outline btn-sm min-h-11 gap-1.5 sm:min-h-0"
              >
                <.icon name="hero-printer" class="size-4" /> {gettext("Imprimer")}
              </a>
              <button
                :if={not @own? and MarksBacklog.remindable?(@backlog)}
                id="backlog-remind"
                type="button"
                phx-click="remind"
                class="btn btn-outline btn-sm min-h-11 gap-1.5 sm:min-h-0"
              >
                <.icon name="hero-bell" class="size-4" /> {gettext("Relancer")}
              </button>
            </div>
            <p id="backlog-copy-status" class="text-sm text-base-content/75" aria-live="polite"></p>
            <details id="backlog-message" class="ta-section px-4 py-3">
              <summary class="cursor-pointer text-sm font-medium">
                {gettext("Voir le message")}
              </summary>
              <pre class="mt-2 whitespace-pre-wrap break-words font-sans text-sm">{@message}</pre>
            </details>
          </div>

          <div :if={@backlog.courses == []} id="backlog-empty">
            <.empty_state
              icon="hero-academic-cap"
              title={gettext("Aucun cours attribué")}
              message={gettext("Aucune classe n'est attribuée à cet enseignant cette année.")}
            />
          </div>

          <.course_card
            :for={course <- @pending}
            course={course}
            seq={@seq}
            own?={@own?}
            quick_entry?={@quick_entry? and not @own?}
            shown_names={@shown_names}
          />

          <details :if={@done != []} id="backlog-done" class="ta-section px-4 py-3">
            <summary class="cursor-pointer text-sm font-medium text-success">
              {ngettext("%{count} cours complet ✓", "%{count} cours complets ✓", length(@done))}
            </summary>
            <div class="mt-3 space-y-3">
              <.course_card
                :for={course <- @done}
                course={course}
                seq={@seq}
                own?={@own?}
                quick_entry?={@quick_entry? and not @own?}
                shown_names={@shown_names}
              />
            </div>
          </details>

          <p :if={@backlog.courses != []} class="text-xs text-base-content/70">
            {gettext("Les élèves notés ABS ou ABJ comptent comme saisis.")}
          </p>
        </div>
      </section>
    </Layouts.app>
    """
  end

  # Nothing left in a course: every evaluation complete, its competence written (or
  # no pupil at all).
  defp course_done?(%{students: 0}), do: true

  defp course_done?(course),
    do:
      course.evaluations != [] and Enum.all?(course.evaluations, & &1.complete?) and
        not course.competence_missing?

  attr :course, :map, required: true
  attr :seq, :map, required: true
  attr :own?, :boolean, required: true
  attr :quick_entry?, :boolean, default: false
  attr :shown_names, :integer, required: true

  defp course_card(assigns) do
    ~H"""
    <article
      id={"backlog-course-#{@course.context_id}"}
      class="ta-section overflow-hidden"
    >
      <header class="flex items-start justify-between gap-3 px-4 pt-3 pb-2">
        <div>
          <h2 class="font-semibold">{@course.class_label} · {@course.subject}</h2>
          <p class="text-xs text-base-content/70">
            {ngettext("%{count} élève", "%{count} élèves", @course.students)}
          </p>
        </div>
        <.link
          :if={@quick_entry?}
          navigate={
            ~p"/school/quick-entry?#{[class: @course.class_group.id, course: @course.context_id]}"
          }
          class="btn btn-ghost btn-sm min-h-11 shrink-0 sm:min-h-0"
        >
          {gettext("Saisir à sa place")}
        </.link>
      </header>

      <div
        :if={@course.evaluations == [] and @course.students > 0}
        class="flex items-center justify-between gap-3 border-t border-base-content/10 px-4 py-3"
      >
        <span class="text-sm font-medium text-warning">{gettext("Aucune évaluation créée")}</span>
        <.link
          :if={@own?}
          navigate={marks_path(@course, @seq, nil)}
          class="btn btn-outline btn-sm min-h-11 sm:min-h-0"
        >
          {gettext("Créer")}
        </.link>
      </div>

      <div
        :for={ev <- @course.evaluations}
        id={"backlog-eval-#{ev.id}"}
        class="border-t border-base-content/10 px-4 py-3"
      >
        <div class="flex items-center justify-between gap-3">
          <span class="font-medium">
            {ev.label}
            <span :if={max_score(ev.max_score)} class="ta-num text-sm text-base-content/60">
              {max_score(ev.max_score)}
            </span>
          </span>
          <span :if={ev.complete?} class="text-sm font-semibold text-success">
            {gettext("complet ✓")}
          </span>
          <.link
            :if={not ev.complete? and @own?}
            navigate={marks_path(@course, @seq, ev)}
            class="btn btn-primary btn-sm min-h-11 sm:min-h-0"
          >
            {gettext("Saisir")}
          </.link>
          <span
            :if={not ev.complete? and not @own?}
            class="ta-num text-sm font-semibold text-warning"
          >
            {ngettext("%{count} manquante", "%{count} manquantes", length(ev.missing))}
          </span>
        </div>
        <p
          :if={ev.missing != [] and length(ev.missing) == @course.students}
          class="mt-1 text-sm text-base-content/75"
        >
          {ngettext(
            "Aucune note saisie (%{count} élève)",
            "Aucune note saisie (%{count} élèves)",
            @course.students
          )}
        </p>
        <div
          :if={ev.missing != [] and length(ev.missing) < @course.students}
          class="mt-1 text-sm text-base-content/75"
        >
          {ev.missing |> Enum.take(@shown_names) |> Enum.map_join(", ", & &1.name)}
          <details :if={length(ev.missing) > @shown_names} class="inline">
            <summary class="inline cursor-pointer font-medium text-base-content">
              {gettext("et %{count} autres", count: length(ev.missing) - @shown_names)}
            </summary>
            {ev.missing |> Enum.drop(@shown_names) |> Enum.map_join(", ", & &1.name)}
          </details>
        </div>
      </div>

      <div
        :if={@course.competence_missing?}
        class="border-t border-base-content/10 px-4 py-3 text-sm font-medium text-warning"
      >
        {gettext("Compétence non renseignée")}
      </div>
    </article>
    """
  end
end
