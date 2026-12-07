defmodule TeacherAssistantWeb.School.StaffMarksLive do
  @moduledoc """
  Censorat grading desk, with an explicit preview before each staff action. Typed
  marks live in the assigns (`typed`, only the values that differ from the sheet),
  so they survive « Annuler » and a stale refresh.
  """
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.Accounts
  alias TeacherAssistant.Academics.{MarkEntry, StaffMarks}
  alias TeacherAssistant.Organization
  alias TeacherAssistantWeb.{Dates, NotificationText}

  @recent 8

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    if StaffMarks.manage?(scope) do
      year = Organization.current_academic_year(scope)

      with {:ok, profile} <- Accounts.fetch_school_profile(scope),
           {:ok, courses} <- if(year, do: StaffMarks.courses(scope, year), else: {:ok, []}) do
        {:ok,
         assign(socket,
           page_title: gettext("Gestion des notes"),
           year: year,
           courses: courses,
           classes: classes(courses),
           sequences: if(year, do: Organization.list_sequences(scope, year), else: []),
           default_max: profile.default_max_score,
           class_id: nil,
           context_id: nil,
           sequence_id: nil,
           assessment_id: nil,
           sheet: nil,
           preview: nil,
           reason: "",
           typed: %{},
           stale: nil,
           archive_confirm?: false,
           history: [],
           awaiting: []
         )}
      else
        _ ->
          {:ok,
           socket
           |> put_flash(:error, error_text(:unavailable))
           |> push_navigate(to: ~p"/school")}
      end
    else
      {:ok,
       socket |> put_flash(:error, gettext("Access denied.")) |> push_navigate(to: ~p"/school")}
    end
  end

  def handle_params(params, _uri, socket) do
    course = blank_to_nil(params["course"])
    class_id = blank_to_nil(params["class"]) || course_class(socket.assigns.courses, course)

    same? =
      {course, params["seq"], params["assessment"]} ==
        {socket.assigns.context_id, socket.assigns.sequence_id, socket.assigns.assessment_id}

    socket =
      socket
      |> assign(class_id: class_id)
      |> load(course, blank_to_nil(params["seq"]), blank_to_nil(params["assessment"]))
      |> assign(preview: nil, reason: "", archive_confirm?: false)
      |> then(&if(same?, do: &1, else: assign(&1, typed: %{}, stale: nil)))

    case params["reverse"] do
      id when is_binary(id) ->
        case StaffMarks.reverse_preview(socket.assigns.current_scope, id) do
          {:ok, preview} -> {:noreply, assign(socket, :preview, preview)}
          {:error, reason} -> {:noreply, put_flash(socket, :error, error_text(reason))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("pick", params, socket) do
    class_id = blank_to_nil(params["class"])
    course = blank_to_nil(params["course"])

    course =
      if class_id && course && course_class(socket.assigns.courses, course) != class_id,
        do: nil,
        else: course

    assessment =
      if course == socket.assigns.context_id and params["seq"] == socket.assigns.sequence_id,
        do: params["assessment"],
        else: nil

    {:noreply,
     push_patch(socket, to: management_path(class_id, course, params["seq"], assessment))}
  end

  def handle_event("type_marks", params, socket) do
    {:noreply, assign(socket, :typed, typed(socket, params["marks"]))}
  end

  def handle_event("preview", %{"operation" => "marks"} = params, socket) do
    typed = typed(socket, params["marks"])
    socket = assign(socket, :typed, typed)

    if typed == %{} do
      {:noreply, put_flash(socket, :error, error_text(:unchanged))}
    else
      run_preview(socket, Map.merge(base_request(socket, "marks"), %{marks: typed}))
    end
  end

  def handle_event("preview", %{"operation" => operation} = values, socket) do
    request =
      Map.merge(base_request(socket, operation), %{
        destination_id: values["destination"],
        label: values["label"],
        given_on: values["given_on"],
        max_score: values["max_score"]
      })

    run_preview(socket, request)
  end

  def handle_event("cancel_preview", _params, socket) do
    if socket.assigns.preview && !socket.assigns.sheet,
      do: {:noreply, push_patch(socket, to: ~p"/school/marks-management")},
      else: {:noreply, assign(socket, preview: nil, reason: "", archive_confirm?: false)}
  end

  def handle_event(
        "confirm",
        %{"reason" => reason},
        %{assigns: %{preview: %{request: %{operation: :archive}}, archive_confirm?: false}} =
          socket
      ) do
    {:noreply, assign(socket, archive_confirm?: true, reason: reason)}
  end

  def handle_event("confirm", %{"reason" => reason}, %{assigns: %{preview: %{}}} = socket),
    do: submit(socket, reason)

  def handle_event("confirm", _params, socket), do: {:noreply, socket}

  def handle_event("confirm_archive", _params, %{assigns: %{preview: %{}}} = socket),
    do: submit(socket, socket.assigns.reason)

  def handle_event("confirm_archive", _params, socket), do: {:noreply, socket}

  def handle_event("back_from_archive", _params, socket),
    do: {:noreply, assign(socket, :archive_confirm?, false)}

  defp run_preview(socket, request) do
    case StaffMarks.preview(socket.assigns.current_scope, request) do
      {:ok, preview} ->
        {:noreply,
         assign(socket, preview: preview, reason: "", stale: nil, archive_confirm?: false)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_text(reason))}
    end
  end

  defp submit(socket, reason) do
    preview = socket.assigns.preview

    case StaffMarks.submit(socket.assigns.current_scope, preview, reason) do
      {:ok, change} ->
        {:noreply, finish(socket, change)}

      {:error, :reason} ->
        {:noreply,
         socket
         |> put_flash(:error, error_text(:reason))
         |> assign(reason: reason, archive_confirm?: false)}

      {:error, error} ->
        {:noreply, failed(socket, error, preview.request.operation)}
    end
  end

  defp failed(socket, :stale, :marks), do: stale_marks(socket)

  defp failed(socket, error, _operation),
    do: socket |> put_flash(:error, error_text(error)) |> refresh()

  defp finish(socket, %{status: :pending} = change) do
    socket
    |> put_flash(
      :info,
      if(StaffMarks.sole_approver?(socket.assigns.current_scope),
        do: gettext("Demande enregistrée. Validez-la vous-même pour l’appliquer."),
        else: gettext("Demande enregistrée. Un autre responsable doit la valider.")
      )
    )
    |> push_navigate(to: ~p"/school/marks-history/#{change.id}")
  end

  defp finish(socket, change) do
    socket
    |> put_flash(:info, gettext("Modification enregistrée."))
    |> push_navigate(to: ~p"/school/marks-history/#{change.id}")
  end

  # Someone saved marks meanwhile: say whose, keep what was typed for review.
  defp stale_marks(socket) do
    before = row_values(socket.assigns.sheet)
    socket = refresh(socket)
    now = row_values(socket.assigns.sheet)

    changed =
      for row <- (socket.assigns.sheet && socket.assigns.sheet.rows) || [],
          key = {row.assessment.id, row.student.id},
          Map.get(before, key) != Map.get(now, key),
          do: {key, row.student.full_name}

    typed =
      for {assessment, marks} <- socket.assigns.typed,
          {student, value} <- marks,
          Map.get(now, {assessment, student}) != value,
          reduce: %{} do
        acc -> Map.update(acc, assessment, %{student => value}, &Map.put(&1, student, value))
      end

    names = Enum.map(changed, &elem(&1, 1))

    socket
    |> assign(typed: typed, stale: %{names: names, keys: MapSet.new(changed, &elem(&1, 0))})
    |> put_flash(:error, stale_text(names))
  end

  defp refresh(socket) do
    %{context_id: context_id, sequence_id: sequence_id, assessment_id: assessment_id} =
      socket.assigns

    socket
    |> load(context_id, sequence_id, assessment_id)
    |> assign(preview: nil, archive_confirm?: false)
  end

  defp load(socket, context_id, sequence_id, assessment_id) do
    scope = socket.assigns.current_scope

    sheet =
      if context_id && sequence_id do
        case StaffMarks.sheet(scope, context_id, sequence_id, assessment_id) do
          {:ok, sheet} -> sheet
          _ -> nil
        end
      end

    history =
      case StaffMarks.history(scope) do
        {:ok, changes} -> Enum.take(changes, @recent)
        _ -> []
      end

    awaiting =
      case StaffMarks.awaiting(scope) do
        {:ok, changes} -> changes
        _ -> []
      end

    assign(socket,
      context_id: context_id,
      sequence_id: sequence_id,
      assessment_id: assessment_id,
      sheet: sheet,
      history: history,
      awaiting: awaiting
    )
  end

  defp base_request(socket, operation) do
    %{
      operation: operation,
      context_id: socket.assigns.context_id,
      sequence_id: socket.assigns.sequence_id,
      assessment_id: socket.assigns.assessment_id
    }
  end

  # The submitted values that differ from the sheet, as `%{assessment => %{student => raw}}`.
  defp typed(socket, marks) when is_map(marks) do
    current = row_values(socket.assigns.sheet)

    for {assessment, values} when is_map(values) <- marks,
        {student, value} when is_binary(value) <- values,
        Map.has_key?(current, {assessment, student}),
        String.trim(value) != String.trim(current[{assessment, student}]),
        reduce: %{} do
      acc -> Map.update(acc, assessment, %{student => value}, &Map.put(&1, student, value))
    end
  end

  defp typed(_socket, _marks), do: %{}

  defp row_values(nil), do: %{}

  defp row_values(sheet),
    do: Map.new(sheet.rows, &{{&1.assessment.id, &1.student.id}, &1.value})

  defp shown_value(typed, row),
    do: get_in(typed, [row.assessment.id, row.student.id]) || row.value

  defp blank_to_nil(value) when is_binary(value) and value != "", do: value
  defp blank_to_nil(_value), do: nil

  defp course_class(_courses, nil), do: nil

  defp course_class(courses, id) do
    case Enum.find(courses, &(&1.id == id)) do
      %{class_group_id: class_id} -> class_id
      _ -> nil
    end
  end

  defp classes(courses) do
    courses
    |> Enum.map(& &1.class_group)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(& &1.label)
  end

  defp management_path(class_id, course, seq, evaluation) do
    params =
      Enum.filter(
        [class: class_id, course: course, seq: seq, assessment: evaluation],
        &blank_to_nil(elem(&1, 1))
      )

    ~p"/school/marks-management?#{params}"
  end

  defp course_options(courses, nil),
    do:
      Enum.map(courses, &{"#{&1.class_group.label} · #{&1.subject} · #{&1.teacher.name}", &1.id})

  defp course_options(courses, class_id) do
    for course <- courses, course.class_group_id == class_id do
      {"#{course.subject} · #{course.teacher.name}", course.id}
    end
  end

  defp evaluation_options(sheet) do
    [
      {gettext("Évaluations actives"), labelled(sheet.active)},
      {gettext("Évaluations archivées"), labelled(sheet.archived)}
    ]
    |> Enum.reject(fn {_, values} -> values == [] end)
  end

  # Two evaluations with the same label are told apart by date, else by rank.
  defp labelled(evaluations) do
    counts = Enum.frequencies_by(evaluations, & &1.label)

    evaluations
    |> Enum.map_reduce(%{}, fn evaluation, seen ->
      rank = Map.get(seen, evaluation.label, 0) + 1

      label =
        cond do
          counts[evaluation.label] == 1 -> evaluation.label
          evaluation.given_on -> "#{evaluation.label} (#{Dates.short(evaluation.given_on)})"
          true -> "#{evaluation.label} (#{rank})"
        end

      {{label, evaluation.id}, Map.put(seen, evaluation.label, rank)}
    end)
    |> elem(0)
  end

  defp sequence_options(sequences) do
    Enum.map(sequences, &{gettext("Séquence %{n}", n: &1.number), &1.id})
  end

  defp stale_text([]), do: error_text(:stale)

  defp stale_text(names),
    do:
      gettext(
        "Des notes ont changé entre-temps : %{names}. Vos saisies sont conservées : vérifiez-les avant de continuer.",
        names: Enum.join(names, ", ")
      )

  @doc false
  def error_text(:forbidden), do: gettext("Access denied.")
  def error_text(:closed_year), do: gettext("L’année scolaire est clôturée.")
  def error_text(:not_open), do: gettext("La saisie n’est pas ouverte dans cette séquence.")

  def error_text(:conflict),
    do: gettext("Une évaluation de même nom existe déjà dans ce cours et cette séquence.")

  def error_text(:destination_conflict),
    do: gettext("Une évaluation de même nom existe déjà dans la séquence de destination.")

  def error_text(:restore_conflict),
    do:
      gettext(
        "Une évaluation active de même nom existe déjà dans cette séquence : l’archive reste intacte."
      )

  def error_text(:roster_mismatch),
    do:
      gettext(
        "Des élèves de l’évaluation ne figurent pas dans la liste de la séquence de destination."
      )

  def error_text(:pending_correction),
    do:
      gettext("Traitez les demandes de correction en attente avant de modifier cette évaluation.")

  def error_text(:invalid_score), do: gettext("Vérifiez le barème de l’évaluation.")

  def error_text({:invalid_marks, names}),
    do:
      gettext(
        "Note invalide pour %{names} : saisissez une note entre 0 et le barème, ABS ou ABJ.",
        names: Enum.join(names, ", ")
      )

  def error_text(:unchanged), do: gettext("Aucune note à modifier.")
  def error_text(:reason), do: gettext("Saisissez un motif de 1 à 500 caractères.")

  def error_text(:stale),
    do: gettext("Les données ont changé. Vérifiez de nouveau la modification.")

  def error_text(:self_approval), do: gettext("Un autre responsable doit valider cette demande.")
  def error_text(:already_decided), do: gettext("Cette demande a déjà été traitée.")
  def error_text(:not_found), do: gettext("Cette demande est introuvable.")
  def error_text(:already_reversed), do: gettext("Cette modification a déjà été annulée.")

  def error_text(:not_stale),
    do: gettext("Cette demande est toujours valable : elle peut être validée ou refusée.")

  def error_text(:unavailable),
    do: gettext("Impossible de charger les cours. Réessayez dans un instant.")

  def error_text(_),
    do:
      gettext(
        "Impossible d’appliquer cette modification. Vérifiez le cours, la séquence et l’évaluation."
      )

  attr :summary, :map, required: true
  attr :operation, :atom, required: true
  attr :staff?, :boolean, default: true
  attr :applied?, :boolean, default: false

  def change_details(assigns) do
    assigns =
      assign(
        assigns,
        :several_classes?,
        length(Enum.uniq_by(assigns.summary.delta, & &1.class)) > 1
      )

    ~H"""
    <dl class="grid gap-3 rounded-box border border-base-300 bg-base-200/40 p-4 text-sm sm:grid-cols-2">
      <div>
        <dt class="font-semibold">{gettext("Évaluation")}</dt>
        <dd>{@summary.label} · {@summary.subject}</dd>
        <dd :if={@summary.given_on}>{Dates.short(@summary.given_on)}</dd>
        <dd :if={@summary.max_score} id="staff-change-max">
          {gettext("Noté sur %{max}", max: String.replace(@summary.max_score, ".", ","))}
        </dd>
      </div>
      <div>
        <dt class="font-semibold">{gettext("Classes concernées")}</dt>
        <dd>{Enum.join(@summary.class_labels, ", ")}</dd>
      </div>
      <div>
        <dt class="font-semibold">{gettext("Enseignant")}</dt>
        <dd>{@summary.teacher_name}</dd>
      </div>
      <div>
        <dt class="font-semibold">{gettext("Séquence")}</dt>
        <dd>
          {sequence_label(@summary.source)}
          <span :if={@summary.destination}>
            <.icon name="hero-arrow-right" class="mx-1 size-4" />
            {sequence_label(@summary.destination)}
          </span>
        </dd>
      </div>
      <div :if={@operation == :marks} id="staff-change-counts">
        <dt class="font-semibold">{gettext("Notes et absences")}</dt>
        <dd>{gettext("Avant : %{counts}", counts: counts_text(@summary.counts))}</dd>
        <dd :if={@summary.counts_after}>
          {gettext("Après : %{counts}", counts: counts_text(@summary.counts_after))}
        </dd>
      </div>
      <div :if={@operation in [:move, :archive, :restore]} id="staff-change-counts">
        <dt class="font-semibold">{gettext("Notes et absences concernées")}</dt>
        <dd>{counts_text(@summary.counts)}</dd>
      </div>
    </dl>

    <div :if={@summary.delta != []} class="mt-4 overflow-x-auto rounded-box border border-base-300">
      <table id="staff-mark-delta" class="table table-sm">
        <thead>
          <tr>
            <th>{gettext("Élève")}</th>
            <th :if={@several_classes?}>{gettext("Classe")}</th>
            <th>{gettext("Avant")}</th>
            <th>{gettext("Après")}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @summary.delta}>
            <td class="min-w-0 break-words">{row.name}</td>
            <td :if={@several_classes?}>{row.class}</td>
            <td class="ta-num">{mark_text(row.before)}</td>
            <td class="ta-num font-semibold">{mark_text(row.after)}</td>
          </tr>
        </tbody>
      </table>
    </div>

    <div
      :if={@operation in [:move, :archive, :restore] and @summary.impact != []}
      id="staff-grading-impact"
      class="mt-4 rounded-box border border-base-300 p-4 text-sm"
    >
      <p class="font-semibold">{gettext("Résultats recalculés")}</p>
      <p class="mt-1 text-base-content/80">{periods_text(@summary, @operation)}</p>
      <ul class="mt-2 space-y-1">
        <li :for={row <- @summary.impact}>
          <span class="font-medium">{row.class}</span>
          · {ngettext("%{count} note", "%{count} notes", row.graded)} · {ngettext(
            "%{count} absence",
            "%{count} absences",
            row.absences
          )}
        </li>
      </ul>
    </div>

    <div
      :if={@staff? and @summary.published != []}
      id="staff-published-impact"
      class="mt-4 rounded-box border border-warning/50 bg-warning/10 p-4 text-sm"
    >
      <p class="font-semibold">{gettext("Bulletins déjà publiés")}</p>
      <ul class="mt-1 space-y-1">
        <li :for={item <- @summary.published}>
          <.link
            :if={(@applied? and item.class_id) && item.period}
            navigate={~p"/school/bulletins?#{[class: item.class_id, period: item.period]}"}
            class="link link-hover font-medium"
          >
            {item.class} · {publication_period(item)}
          </.link>
          <span :if={!((@applied? and item.class_id) && item.period)}>
            {item.class} · {publication_period(item)}
          </span>
        </li>
      </ul>
      <p class="mt-2">
        {gettext(
          "Les bulletins publiés ne changent pas. Pour diffuser les résultats corrigés, retirez les bulletins concernés et publiez une nouvelle version."
        )}
      </p>
    </div>
    """
  end

  defp sequence_label(nil), do: "—"
  defp sequence_label(n), do: gettext("Séquence %{n}", n: n)

  defp publication_period(%{term: nil}), do: gettext("Année scolaire")
  defp publication_period(%{term: term}), do: gettext("Trimestre %{n}", n: term)

  defp periods_text(summary, :move) do
    gettext("Moyennes de la %{from} et de la %{to}, de leurs trimestres et de l’année.",
      from: sequence_label(summary.source),
      to: sequence_label(summary.destination)
    )
  end

  defp periods_text(summary, _operation) do
    case summary.term do
      nil ->
        gettext("Moyennes de la %{sequence} et de l’année.",
          sequence: sequence_label(summary.source)
        )

      term ->
        gettext("Moyennes de la %{sequence}, du trimestre %{term} et de l’année.",
          sequence: sequence_label(summary.source),
          term: term
        )
    end
  end

  defp counts_text(counts) do
    gettext("%{marks} · %{absences}",
      marks: ngettext("%{count} note", "%{count} notes", counts.graded),
      absences: ngettext("%{count} absence", "%{count} absences", counts.absent + counts.excused)
    )
  end

  defp mark_text(nil), do: "—"
  defp mark_text(mark), do: MarkEntry.format(mark.status, mark.score)

  attr :change, :map, required: true
  attr :prefix, :string, default: "staff-change"

  def history_item(assigns) do
    assigns = assign(assigns, :summary, StaffMarks.summary(assigns.change))

    ~H"""
    <li
      id={"#{@prefix}-#{@change.id}"}
      class="flex flex-wrap items-start justify-between gap-2 py-3 text-sm"
    >
      <div class="min-w-0">
        <.link
          navigate={~p"/school/marks-history/#{@change.id}"}
          class="link link-hover font-semibold break-words"
        >
          {action_label(@change)} · {@summary.label}
        </.link>
        <p class="text-base-content/70 break-words">
          {Enum.join(
            Enum.reject(
              [@summary.subject, Enum.join(@summary.class_labels, ", ")],
              &(&1 in ["", "—"])
            ),
            " · "
          )} · {sequence_label(@summary.source)}<span :if={@summary.destination}> → {sequence_label(
            @summary.destination
          )}</span>
        </p>
        <p class="text-base-content/70">
          {@summary.requester_name || "—"} · {Dates.short_datetime(@change.inserted_at)}
        </p>
      </div>
      <div class="flex flex-wrap gap-1">
        <.status_badge change={@change} />
        <span :if={@change.reversed_by_id} class="badge badge-ghost">{gettext("Annulée depuis")}</span>
      </div>
    </li>
    """
  end

  @doc "The action's name; a reversal says so."
  def action_label(%{operation: :move, reverses_id: id}) when is_binary(id),
    do: gettext("Déplacement annulé")

  def action_label(%{operation: operation}),
    do: NotificationText.staff_mark_action(to_string(operation))

  attr :change, :map, required: true
  attr :id, :string, default: nil

  def status_badge(assigns) do
    ~H"""
    <span id={@id} class={["badge", status_tone(@change.status)]}>{status_text(@change.status)}</span>
    """
  end

  defp status_tone(:pending), do: "badge-warning"
  defp status_tone(:applied), do: "badge-success"
  defp status_tone(:refused), do: "badge-error"
  defp status_tone(_), do: "badge-ghost"

  def status_text(:pending), do: gettext("En attente de validation")
  def status_text(:applied), do: gettext("Appliquée")
  def status_text(:refused), do: gettext("Refusée")
  def status_text(:cancelled), do: gettext("Annulée par le demandeur")
  def status_text(:closed), do: gettext("Clôturée (données modifiées)")
  def status_text(_), do: gettext("En cours")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section class="mx-auto max-w-6xl space-y-6">
        <.page_header title={@page_title}>
          <:actions>
            <.link navigate={~p"/school/marks-history"} class="btn btn-ghost btn-sm">
              <.icon name="hero-clock" class="size-4" /> {gettext("Historique")}
            </.link>
          </:actions>
        </.page_header>

        <section
          :if={@awaiting != []}
          id="staff-awaiting"
          class="ta-panel space-y-2 border-warning/60"
          aria-labelledby="staff-awaiting-heading"
        >
          <h2 id="staff-awaiting-heading" class="font-semibold">
            {gettext("Demandes à valider")}
          </h2>
          <ul class="divide-y divide-base-300">
            <.history_item :for={change <- @awaiting} change={change} prefix="staff-awaiting-change" />
          </ul>
        </section>

        <section :if={!@year} id="staff-no-year" class="ta-panel text-sm">
          <p class="font-semibold">{gettext("Aucune année scolaire en cours")}</p>
          <p class="mt-1 text-base-content/70">
            {gettext(
              "Les notes se gèrent dans l’année scolaire en cours. Ouvrez-la dans les paramètres."
            )}
          </p>
        </section>

        <section :if={@year} aria-labelledby="staff-course-heading" class="ta-panel space-y-4">
          <h2 id="staff-course-heading" class="text-base font-semibold">
            {gettext("Cours et évaluation")}
          </h2>
          <form
            id="staff-marks-selection"
            phx-change="pick"
            phx-submit="pick"
            class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4"
          >
            <.input
              type="select"
              name="class"
              label={gettext("Classe")}
              prompt={gettext("Toutes les classes")}
              value={@class_id}
              options={Enum.map(@classes, &{&1.label, &1.id})}
            />
            <.input
              type="select"
              name="course"
              label={gettext("Matière")}
              prompt={gettext("Choisir un cours")}
              value={@context_id}
              options={course_options(@courses, @class_id)}
            />
            <.input
              type="select"
              name="seq"
              label={gettext("Séquence")}
              prompt={gettext("Choisir une séquence")}
              value={@sequence_id}
              options={sequence_options(@sequences)}
            />
            <.input
              :if={@sheet}
              type="select"
              name="assessment"
              label={gettext("Évaluation")}
              prompt={gettext("Choisir une évaluation")}
              value={@assessment_id}
              options={evaluation_options(@sheet)}
            />
          </form>
        </section>

        <section
          :if={@preview}
          class="ta-panel space-y-4"
          aria-labelledby="staff-preview-heading"
          id="staff-mark-preview"
        >
          <div class="flex flex-wrap items-start justify-between gap-2">
            <h2 id="staff-preview-heading" class="text-lg font-semibold">
              {gettext("Vérifier la modification")}
            </h2>
            <button
              type="button"
              id="staff-cancel-preview"
              phx-click="cancel_preview"
              class="btn btn-sm btn-ghost"
            >
              {gettext("Annuler")}
            </button>
          </div>
          <.change_details
            summary={StaffMarks.summary(@preview)}
            operation={@preview.request.operation}
          />
          <p
            :if={@preview.approval_required?}
            id="staff-approval-required"
            class="alert alert-warning text-sm"
          >
            {if StaffMarks.sole_approver?(@current_scope),
              do:
                gettext(
                  "Bulletins déjà publiés : la modification devra être validée. Vous êtes le seul censeur ou chef d’établissement, vous la validerez vous-même à l’étape suivante."
                ),
              else:
                gettext("Un autre censeur ou chef d’établissement doit valider cette modification.")}
          </p>

          <div
            :if={@archive_confirm?}
            id="staff-archive-confirm"
            role="alertdialog"
            aria-labelledby="staff-archive-confirm-title"
            class="space-y-3 rounded-box border border-error/50 bg-error/5 p-4"
          >
            <p id="staff-archive-confirm-title" class="font-semibold">
              {gettext("Archiver « %{label} » ?", label: @preview.label)}
            </p>
            <p class="text-sm">
              {gettext(
                "L’évaluation sort des moyennes et des statistiques. Ses notes et absences restent conservées et l’archive peut être restaurée."
              )}
            </p>
            <p class="text-sm text-base-content/70">
              {gettext("Motif : %{reason}", reason: @reason)}
            </p>
            <div class="flex flex-wrap gap-2">
              <button
                type="button"
                id="staff-archive-confirm-button"
                phx-click="confirm_archive"
                class="btn btn-error"
              >
                {if @preview.approval_required?,
                  do: gettext("Oui, demander la validation"),
                  else: gettext("Oui, archiver")}
              </button>
              <button type="button" phx-click="back_from_archive" class="btn btn-ghost">
                {gettext("Retour")}
              </button>
            </div>
          </div>

          <form :if={!@archive_confirm?} phx-submit="confirm" id="staff-confirm" class="space-y-3">
            <.input
              type="textarea"
              name="reason"
              label={gettext("Motif de la modification")}
              value={@reason}
              maxlength="500"
              required
            />
            <button
              type="submit"
              class={[
                "btn",
                if(@preview.request.operation == :archive, do: "btn-error", else: "btn-primary")
              ]}
            >
              {cond do
                @preview.request.operation == :archive -> gettext("Continuer")
                @preview.approval_required? -> gettext("Demander la validation")
                true -> gettext("Confirmer la modification")
              end}
            </button>
          </form>
        </section>

        <section
          :if={@sheet && !@preview && !@sheet.selected}
          class="ta-panel space-y-4"
          aria-labelledby="staff-create-heading"
        >
          <h2 id="staff-create-heading" class="font-semibold">{gettext("Nouvelle évaluation")}</h2>
          <form
            id="staff-create-evaluation"
            phx-submit="preview"
            class="grid items-end gap-3 sm:grid-cols-2 lg:grid-cols-[2fr_1fr_1fr_auto]"
          >
            <input type="hidden" name="operation" value="create" />
            <.input
              type="text"
              name="label"
              label={gettext("Nom de l’évaluation")}
              value=""
              maxlength="120"
              required
            />
            <.input
              type="text"
              name="max_score"
              label={gettext("Noté sur")}
              value={Decimal.to_string(@default_max, :normal)}
              inputmode="decimal"
            />
            <.input
              type="date"
              name="given_on"
              label={gettext("Date de l’évaluation (facultative)")}
              value=""
            />
            <button type="submit" class="btn btn-primary">{gettext("Vérifier")}</button>
          </form>
        </section>

        <section
          :if={@sheet && @sheet.selected && !@preview}
          class="ta-panel space-y-4"
          aria-labelledby="staff-evaluation-heading"
        >
          <h2 id="staff-evaluation-heading" class="text-base font-semibold">
            {@sheet.selected.label}
            <span class="font-normal text-base-content/70">
              · {gettext("Noté sur %{max}", max: MarkEntry.format(:graded, @sheet.selected.max_score))}
            </span>
          </h2>
          <%= if @sheet.selected.archive_batch_id do %>
            <p class="text-sm text-base-content/70">
              {gettext("Cette évaluation est archivée. Ses notes et absences sont conservées.")}
            </p>
            <button
              type="button"
              id="staff-restore-evaluation"
              phx-click="preview"
              phx-value-operation="restore"
              class="btn btn-primary"
            >{gettext("Restaurer")}</button>
          <% else %>
            <div
              :if={@stale && @stale.names != []}
              id="staff-stale-marks"
              class="alert alert-warning text-sm"
            >
              {gettext("Modifiées entre-temps : %{names}.", names: Enum.join(@stale.names, ", "))}
            </div>
            <form id="staff-mark-form" phx-change="type_marks" phx-submit="preview" class="space-y-3">
              <input type="hidden" name="operation" value="marks" />
              <p class="text-sm text-base-content/70">
                {gettext(
                  "Saisissez une note, ABS pour une absence ou ABJ pour une absence justifiée. Effacez la valeur pour retirer la note."
                )}
              </p>
              <div class="overflow-x-auto rounded-box border border-base-300">
                <table id="staff-mark-table" class="table table-sm">
                  <thead>
                    <tr>
                      <th>{gettext("Élève")}</th>
                      <th :if={@sheet.combined?}>{gettext("Classe")}</th>
                      <th class="w-24">{gettext("Note")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr
                      :for={row <- @sheet.rows}
                      id={"staff-mark-row-#{row.assessment.id}-#{row.student.id}"}
                    >
                      <td class="min-w-0 break-words py-1.5">
                        {row.student.full_name}
                        <span
                          :if={
                            @stale && MapSet.member?(@stale.keys, {row.assessment.id, row.student.id})
                          }
                          class="staff-stale block text-xs text-warning-content/80"
                        >
                          {gettext("Enregistré : %{value}",
                            value: if(row.value == "", do: "—", else: row.value)
                          )}
                        </span>
                      </td>
                      <td :if={@sheet.combined?} class="py-1.5">{row.class}</td>
                      <td class="py-1.5">
                        <input
                          type="text"
                          id={"staff-mark-#{row.assessment.id}-#{row.student.id}"}
                          name={"marks[#{row.assessment.id}][#{row.student.id}]"}
                          value={shown_value(@typed, row)}
                          aria-label={gettext("Note de %{name}", name: row.student.full_name)}
                          maxlength="12"
                          autocomplete="off"
                          inputmode="decimal"
                          class={[
                            "input input-sm ta-num w-20",
                            get_in(@typed, [row.assessment.id, row.student.id]) && "input-primary"
                          ]}
                        />
                      </td>
                    </tr>
                  </tbody>
                </table>
              </div>
              <button :if={@sheet.rows != []} type="submit" class="btn btn-primary">{gettext(
                "Vérifier les notes"
              )}</button>
            </form>
            <div class="flex flex-wrap items-end justify-between gap-3 border-t border-base-300 pt-4">
              <form
                id="staff-move-evaluation"
                phx-submit="preview"
                class="flex flex-wrap items-end gap-2"
              >
                <input type="hidden" name="operation" value="move" />
                <.input
                  type="select"
                  name="destination"
                  label={gettext("Séquence de destination")}
                  prompt={gettext("Choisir une séquence")}
                  value={nil}
                  options={sequence_options(Enum.reject(@sequences, &(&1.id == @sheet.sequence.id)))}
                  required
                />
                <button type="submit" class="btn btn-outline">{gettext("Déplacer l’évaluation")}</button>
              </form>
              <button
                type="button"
                id="staff-archive-evaluation"
                phx-click="preview"
                phx-value-operation="archive"
                class="btn btn-outline btn-error"
              >{gettext("Archiver l’évaluation")}</button>
            </div>
          <% end %>
        </section>

        <section class="ta-panel space-y-3" aria-labelledby="staff-history-heading">
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h2 id="staff-history-heading" class="font-semibold">
              {gettext("Dernières modifications")}
            </h2>
            <.link navigate={~p"/school/marks-history"} class="link link-hover text-sm">
              {gettext("Tout l’historique")}
            </.link>
          </div>
          <p :if={@history == []} class="text-sm text-base-content/70">
            {gettext("Aucune modification enregistrée.")}
          </p>
          <ul :if={@history != []} class="divide-y divide-base-300">
            <.history_item :for={change <- @history} change={change} />
          </ul>
        </section>
      </section>
    </Layouts.app>
    """
  end
end
