defmodule TeacherAssistantWeb.School.StaffMarksLive do
  @moduledoc "Censorat grading desk, with an explicit preview before each staff action."
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.Accounts
  alias TeacherAssistant.Academics.{MarkEntry, StaffMarks}
  alias TeacherAssistant.Organization
  alias TeacherAssistantWeb.{Dates, NotificationText}

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    if StaffMarks.manage?(scope) do
      year = Organization.current_academic_year(scope)
      {:ok, profile} = Accounts.fetch_school_profile(scope)

      {:ok,
       assign(socket,
         page_title: gettext("Gestion des notes"),
         courses: if(year, do: StaffMarks.courses(scope, year), else: []),
         sequences: if(year, do: Organization.list_sequences(scope, year), else: []),
         default_max: profile.default_max_score,
         context_id: nil,
         sequence_id: nil,
         assessment_id: nil,
         sheet: nil,
         preview: nil,
         reason: ""
       )}
    else
      {:ok,
       socket |> put_flash(:error, gettext("Access denied.")) |> push_navigate(to: ~p"/school")}
    end
  end

  def handle_params(params, _uri, socket) do
    socket = load(socket, params["course"], params["seq"], params["assessment"])
    socket = assign(socket, preview: nil, reason: "")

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

  def handle_event("pick", %{"course" => course, "seq" => seq} = params, socket) do
    assessment =
      if course == socket.assigns.context_id and seq == socket.assigns.sequence_id,
        do: params["assessment"],
        else: nil

    {:noreply, push_patch(socket, to: management_path(course, seq, assessment))}
  end

  def handle_event("preview", %{"operation" => operation} = values, socket) do
    request = %{
      operation: operation,
      context_id: socket.assigns.context_id,
      sequence_id: socket.assigns.sequence_id,
      assessment_id: socket.assigns.assessment_id,
      destination_id: values["destination"],
      label: values["label"],
      given_on: values["given_on"],
      max_score: values["max_score"],
      marks: values["marks"]
    }

    case StaffMarks.preview(socket.assigns.current_scope, request) do
      {:ok, preview} -> {:noreply, assign(socket, preview: preview, reason: "")}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_text(reason))}
    end
  end

  def handle_event("cancel_preview", _params, socket) do
    if socket.assigns.preview && !socket.assigns.sheet,
      do: {:noreply, push_patch(socket, to: ~p"/school/marks-management")},
      else: {:noreply, assign(socket, preview: nil, reason: "")}
  end

  def handle_event(
        "confirm",
        %{"reason" => reason},
        %{assigns: %{preview: %{} = preview}} = socket
      ) do
    case StaffMarks.submit(socket.assigns.current_scope, preview, reason) do
      {:ok, change} ->
        {:noreply, finish(socket, change)}

      {:error, error} ->
        socket = socket |> put_flash(:error, error_text(error)) |> assign(:reason, reason)
        socket = if error == :reason, do: socket, else: refresh(socket)
        {:noreply, socket}
    end
  end

  def handle_event("confirm", _params, socket), do: {:noreply, socket}

  defp finish(socket, %{status: "pending"} = change) do
    socket
    |> put_flash(:info, gettext("Demande enregistrée. Un autre responsable doit la valider."))
    |> push_navigate(to: ~p"/school/marks-history/#{change.id}")
  end

  defp finish(socket, change) do
    socket
    |> put_flash(:info, gettext("Modification enregistrée."))
    |> push_navigate(to: ~p"/school/marks-history/#{change.id}")
  end

  defp refresh(socket) do
    %{context_id: context_id, sequence_id: sequence_id, assessment_id: assessment_id} =
      socket.assigns

    socket
    |> load(context_id, sequence_id, assessment_id)
    |> assign(:preview, nil)
  end

  defp load(socket, context_id, sequence_id, assessment_id) do
    scope = socket.assigns.current_scope

    sheet =
      if nonempty?(context_id) and nonempty?(sequence_id) do
        case StaffMarks.sheet(scope, context_id, sequence_id, assessment_id) do
          {:ok, sheet} -> sheet
          _ -> nil
        end
      end

    assign(socket,
      context_id: context_id,
      sequence_id: sequence_id,
      assessment_id: assessment_id,
      sheet: sheet,
      history: StaffMarks.history(scope)
    )
  end

  defp nonempty?(value), do: is_binary(value) and value != ""

  defp management_path(course, seq, evaluation) do
    params =
      Enum.filter([course: course, seq: seq, assessment: evaluation], &nonempty?(elem(&1, 1)))

    ~p"/school/marks-management?#{params}"
  end

  defp course_label(context),
    do: "#{context.class_group.label} · #{context.subject} · #{context.teacher.name}"

  defp evaluation_options(sheet) do
    [
      {gettext("Évaluations actives"), Enum.map(sheet.active, &{&1.label, &1.id})},
      {gettext("Évaluations archivées"), Enum.map(sheet.archived, &{&1.label, &1.id})}
    ]
    |> Enum.reject(fn {_, values} -> values == [] end)
  end

  defp sequence_options(sequences) do
    Enum.map(sequences, &{gettext("Séquence %{n}", n: &1.number), &1.id})
  end

  defp error_text(:forbidden), do: gettext("Access denied.")
  defp error_text(:closed_year), do: gettext("L’année scolaire est clôturée.")
  defp error_text(:not_open), do: gettext("La saisie n’est pas ouverte dans cette séquence.")

  defp error_text(:conflict),
    do: gettext("Une évaluation de même nom existe déjà dans ce cours et cette séquence.")

  defp error_text(:roster_mismatch),
    do:
      gettext(
        "Des élèves de l’évaluation ne figurent pas dans la liste de la séquence de destination."
      )

  defp error_text(:pending_correction),
    do:
      gettext("Traitez les demandes de correction en attente avant de modifier cette évaluation.")

  defp error_text(:invalid_score), do: gettext("Vérifiez le barème et les notes saisies.")
  defp error_text(:unchanged), do: gettext("Aucune note à modifier.")
  defp error_text(:reason), do: gettext("Saisissez un motif de 1 à 500 caractères.")

  defp error_text(:stale),
    do: gettext("Les données ont changé. Vérifiez de nouveau la modification.")

  defp error_text(:self_approval), do: gettext("Un autre responsable doit valider cette demande.")
  defp error_text(:already_decided), do: gettext("Cette demande a déjà été traitée.")

  defp error_text(_),
    do:
      gettext(
        "Impossible d’appliquer cette modification. Vérifiez le cours, la séquence et l’évaluation."
      )

  attr :details, :map, required: true

  def change_details(assigns) do
    ~H"""
    <dl class="grid gap-3 rounded-box border border-base-300 bg-base-200/40 p-4 text-sm sm:grid-cols-2">
      <div>
        <dt class="font-semibold">{gettext("Évaluation")}</dt>
        <dd>{@details.label} · {@details.subject}</dd>
        <dd :if={@details.given_on}>{Dates.short(@details.given_on)}</dd>
      </div>
      <div>
        <dt class="font-semibold">{gettext("Classes concernées")}</dt>
        <dd>{Enum.join(@details.class_labels, ", ")}</dd>
      </div>
      <div>
        <dt class="font-semibold">{gettext("Enseignant")}</dt>
        <dd>{@details.teacher_name}</dd>
      </div>
      <div>
        <dt class="font-semibold">{gettext("Séquence")}</dt>
        <dd>
          {gettext("Séquence %{n}", n: @details.source)}
          <span :if={@details.destination}>
            <.icon name="hero-arrow-right" class="mx-1 size-4" />
            {gettext("Séquence %{n}", n: @details.destination)}
          </span>
        </dd>
      </div>
      <div>
        <dt class="font-semibold">{gettext("Notes et absences enregistrées")}</dt>
        <dd>
          {gettext("%{marks} notes · %{absences} absences",
            marks: Map.get(@details.counts, :graded, 0),
            absences: Map.get(@details.counts, :absent, 0) + Map.get(@details.counts, :excused, 0)
          )}
        </dd>
      </div>
    </dl>

    <div :if={@details.delta != []} class="mt-4 overflow-x-auto rounded-box border border-base-300">
      <table id="staff-mark-delta" class="table table-sm">
        <thead>
          <tr>
            <th>{gettext("Élève")}</th>
            <th>{gettext("Classe")}</th>
            <th>{gettext("Avant")}</th>
            <th>{gettext("Après")}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @details.delta}>
            <td>{row.name}</td>
            <td>{row.class}</td>
            <td class="ta-num">{mark_text(row.before)}</td>
            <td class="ta-num font-semibold">{mark_text(row.after)}</td>
          </tr>
        </tbody>
      </table>
    </div>

    <div
      :if={@details.published != []}
      id="staff-published-impact"
      class="mt-4 rounded-box border border-warning/50 bg-warning/10 p-4 text-sm"
    >
      <p class="font-semibold">{gettext("Bulletins déjà publiés")}</p>
      <ul class="mt-1 space-y-1">
        <li :for={item <- @details.published}>
          {item.class} · {if item.term,
            do: gettext("Trimestre %{n}", n: item.term),
            else: gettext("Année scolaire")}
        </li>
      </ul>
      <p class="mt-2">
        {gettext(
          "Pour diffuser les résultats corrigés, retirez les bulletins concernés et publiez une nouvelle version."
        )}
      </p>
    </div>
    """
  end

  defp mark_text(nil), do: "—"
  defp mark_text(mark), do: MarkEntry.format(mark.status, mark.score)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section class="mx-auto max-w-6xl space-y-6">
        <.page_header title={@page_title} />

        <section aria-labelledby="staff-course-heading" class="ta-panel space-y-4">
          <h2 id="staff-course-heading" class="text-base font-semibold">
            {gettext("Cours et évaluation")}
          </h2>
          <form
            id="staff-marks-selection"
            phx-change="pick"
            phx-submit="pick"
            class="grid gap-3 lg:grid-cols-[2fr_1fr_1.5fr]"
          >
            <.input
              type="select"
              name="course"
              label={gettext("Classe et matière")}
              prompt={gettext("Choisir un cours")}
              value={@context_id}
              options={Enum.map(@courses, &{course_label(&1), &1.id})}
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
            <button type="button" phx-click="cancel_preview" class="btn btn-sm btn-ghost">{gettext(
              "Annuler"
            )}</button>
          </div>
          <.change_details details={@preview} />
          <p
            :if={@preview.approval_required?}
            id="staff-approval-required"
            class="alert alert-warning text-sm"
          >
            {gettext("Un autre censeur ou chef d’établissement doit valider cette modification.")}
          </p>
          <form phx-submit="confirm" id="staff-confirm" class="space-y-3">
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
                if(@preview.request.operation == "archive", do: "btn-error", else: "btn-primary")
              ]}
            >
              {if @preview.approval_required?,
                do: gettext("Demander la validation"),
                else: gettext("Confirmer la modification")}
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
            <form id="staff-mark-form" phx-submit="preview" class="space-y-3">
              <input type="hidden" name="operation" value="marks" />
              <p class="text-sm text-base-content/70">
                {gettext(
                  "Saisissez une note, ABS pour une absence ou ABJ pour une absence justifiée. Effacez la valeur pour retirer la note."
                )}
              </p>
              <div class="overflow-x-auto rounded-box border border-base-300">
                <table class="table table-sm">
                  <thead>
                    <tr>
                      <th>{gettext("Élève")}</th>
                      <th>{gettext("Classe")}</th>
                      <th class="w-28">{gettext("Note")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr
                      :for={row <- @sheet.rows}
                      id={"staff-mark-row-#{row.assessment.id}-#{row.student.id}"}
                    >
                      <td>{row.student.full_name}</td>
                      <td>{row.class}</td>
                      <td>
                        <.input
                          type="text"
                          name={"marks[#{row.assessment.id}][#{row.student.id}]"}
                          value={row.value}
                          aria-label={gettext("Note de %{name}", name: row.student.full_name)}
                          maxlength="12"
                          autocomplete="off"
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
          <h2 id="staff-history-heading" class="font-semibold">
            {gettext("Historique des modifications")}
          </h2>
          <p :if={@history == []} class="text-sm text-base-content/70">
            {gettext("Aucune modification enregistrée.")}
          </p>
          <ul :if={@history != []} class="divide-y divide-base-300">
            <li
              :for={change <- @history}
              id={"staff-change-#{change.id}"}
              class="flex flex-wrap items-center justify-between gap-2 py-3 text-sm"
            >
              <.link
                navigate={~p"/school/marks-history/#{change.id}"}
                class="link link-hover font-semibold"
              >
                {NotificationText.staff_mark_action(change.operation)} · {change.details.label}
              </.link>
              <span :if={change.status == "pending"} class="badge badge-warning">{gettext(
                "En attente de validation"
              )}</span>
            </li>
          </ul>
        </section>
      </section>
    </Layouts.app>
    """
  end
end
