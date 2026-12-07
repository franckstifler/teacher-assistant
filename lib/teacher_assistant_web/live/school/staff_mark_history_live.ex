defmodule TeacherAssistantWeb.School.StaffMarkHistoryLive do
  @moduledoc """
  The school audit record of staff grading changes: the list (filtered by course or
  class) and one change, where a pending request is approved, refused, cancelled or,
  once its data changed, closed. A teacher reads the applied changes to their own
  courses (the notice links to that course's list).
  """
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.Academics.StaffMarks
  alias TeacherAssistant.Organization
  alias TeacherAssistantWeb.Dates
  alias TeacherAssistantWeb.School.StaffMarksLive

  def mount(%{"id" => id}, _session, socket) do
    scope = socket.assigns.current_scope

    case StaffMarks.fetch_history(scope, id) do
      {:ok, change} ->
        {:ok,
         socket
         |> assign(
           can_manage?: StaffMarks.manage?(scope),
           sole_approver?: StaffMarks.sole_approver?(scope),
           refuse_reason: ""
         )
         |> assign_change(change)}

      _ ->
        {:ok,
         socket
         |> put_flash(:error, gettext("Access denied."))
         |> push_navigate(to: ~p"/school/notifications")}
    end
  end

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    manage? = StaffMarks.manage?(scope)
    year = Organization.current_academic_year(scope)

    courses =
      cond do
        is_nil(year) -> {:ok, []}
        manage? -> StaffMarks.courses(scope, year)
        true -> StaffMarks.own_courses(scope, year)
      end

    {:ok,
     assign(socket,
       page_title: gettext("Historique des modifications"),
       can_manage?: manage?,
       courses: ok_list(courses),
       course: nil,
       class: nil,
       changes: []
     )}
  end

  def handle_params(params, _uri, %{assigns: %{live_action: :index}} = socket) do
    course = blank_to_nil(params["course"])
    class = if socket.assigns.can_manage?, do: blank_to_nil(params["class"])

    case StaffMarks.history(socket.assigns.current_scope, course: course, class: class) do
      {:ok, changes} ->
        {:noreply, assign(socket, course: course, class: class, changes: changes)}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(course: course, class: class, changes: [])
         |> put_flash(:error, gettext("Impossible de charger l’historique."))}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  def handle_event("filter", params, socket) do
    filters =
      Enum.filter(
        [course: blank_to_nil(params["course"]), class: blank_to_nil(params["class"])],
        &elem(&1, 1)
      )

    {:noreply, push_patch(socket, to: ~p"/school/marks-history?#{filters}")}
  end

  def handle_event("approve", _params, socket) do
    socket.assigns.current_scope
    |> StaffMarks.approve(socket.assigns.change.id)
    |> decided(socket, gettext("Modification validée et appliquée."))
  end

  def handle_event("refuse", %{"reason" => reason}, socket) do
    socket.assigns.current_scope
    |> StaffMarks.refuse(socket.assigns.change.id, reason)
    |> decided(assign(socket, :refuse_reason, reason), gettext("Demande refusée."))
  end

  def handle_event("cancel", _params, socket) do
    socket.assigns.current_scope
    |> StaffMarks.cancel(socket.assigns.change.id)
    |> decided(socket, gettext("Demande annulée."))
  end

  def handle_event("close", _params, socket) do
    socket.assigns.current_scope
    |> StaffMarks.close(socket.assigns.change.id)
    |> decided(socket, gettext("Demande clôturée."))
  end

  defp decided({:ok, change}, socket, message),
    do: {:noreply, socket |> assign_change(change) |> put_flash(:info, message)}

  defp decided({:error, error}, socket, _message) do
    socket =
      case StaffMarks.fetch_history(socket.assigns.current_scope, socket.assigns.change.id) do
        {:ok, change} -> assign_change(socket, change)
        _ -> socket
      end

    {:noreply, put_flash(socket, :error, StaffMarksLive.error_text(error))}
  end

  defp assign_change(socket, change) do
    scope = socket.assigns.current_scope
    manage? = socket.assigns.can_manage?

    assign(socket,
      change: change,
      summary: StaffMarks.summary(change),
      page_title: StaffMarksLive.action_label(change),
      state: if(manage?, do: StaffMarks.pending_state(scope, change), else: :not_pending),
      reversal_pending?:
        manage? and change.status == :applied and StaffMarks.reversal_pending?(scope, change.id)
    )
  end

  defp ok_list({:ok, list}), do: list
  defp ok_list(_), do: []

  defp blank_to_nil(value) when is_binary(value) and value != "", do: value
  defp blank_to_nil(_value), do: nil

  defp classes(courses) do
    courses
    |> Enum.map(& &1.class_group)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(& &1.label)
  end

  defp course_options(courses),
    do: Enum.map(courses, &{"#{&1.class_group.label} · #{&1.subject}", &1.id})

  defp renew_path(%{request: request}) do
    params =
      Enum.filter(
        [
          course: field(request, "context_id"),
          seq: field(request, "sequence_id"),
          assessment: field(request, "assessment_id")
        ],
        &is_binary(elem(&1, 1))
      )

    ~p"/school/marks-management?#{params}"
  end

  defp field(map, key) when is_map(map),
    do: Map.get(map, key) || Map.get(map, String.to_existing_atom(key))

  defp field(_map, _key), do: nil

  defp reversible?(change, reversal_pending?) do
    change.status == :applied and change.operation in [:move, :archive] and
      is_nil(change.reversed_by_id) and not reversal_pending?
  end

  defp decision_text(:refused, name), do: gettext("Refusée par %{name}", name: name)
  defp decision_text(:cancelled, name), do: gettext("Annulée par %{name}", name: name)
  defp decision_text(:closed, name), do: gettext("Clôturée par %{name}", name: name)
  defp decision_text(_status, _name), do: nil

  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section class="mx-auto max-w-4xl space-y-4">
        <.page_header title={@page_title}>
          <:actions>
            <.link
              :if={@can_manage?}
              navigate={~p"/school/marks-management"}
              class="btn btn-ghost btn-sm"
            >
              {gettext("Gestion des notes")}
            </.link>
          </:actions>
        </.page_header>

        <form
          id="staff-history-filters"
          phx-change="filter"
          class="ta-panel grid gap-3 sm:grid-cols-2"
        >
          <.input
            type="select"
            name="course"
            label={gettext("Cours")}
            prompt={gettext("Tous les cours")}
            value={@course}
            options={course_options(@courses)}
          />
          <.input
            :if={@can_manage?}
            type="select"
            name="class"
            label={gettext("Classe")}
            prompt={gettext("Toutes les classes")}
            value={@class}
            options={Enum.map(classes(@courses), &{&1.label, &1.id})}
          />
        </form>

        <section class="ta-panel">
          <p :if={@changes == []} class="text-sm text-base-content/70">
            {gettext("Aucune modification enregistrée.")}
          </p>
          <ul :if={@changes != []} id="staff-history" class="divide-y divide-base-300">
            <StaffMarksLive.history_item :for={change <- @changes} change={change} />
          </ul>
        </section>
      </section>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section class="mx-auto max-w-4xl space-y-4">
        <.page_header title={@page_title}>
          <:actions>
            <.link
              navigate={~p"/school/marks-history?#{[course: @change.context_id]}"}
              class="btn btn-ghost btn-sm"
            >
              {gettext("Historique du cours")}
            </.link>
          </:actions>
        </.page_header>
        <div class="ta-panel space-y-4">
          <div class="flex flex-wrap gap-2">
            <StaffMarksLive.status_badge change={@change} id="staff-change-status" />
            <span :if={@change.reverses_id} id="staff-change-reversal" class="badge badge-info">
              {gettext("Annule une modification précédente")}
            </span>
            <.link
              :if={@change.reversed_by_id}
              id="staff-change-reversed"
              navigate={~p"/school/marks-history/#{@change.reversed_by_id}"}
              class="badge badge-ghost"
            >
              {gettext("Annulée depuis")}
            </.link>
          </div>

          <div class="space-y-1 text-sm">
            <p>
              {gettext("Demandée par %{name}", name: @summary.requester_name || "—")} · {Dates.short_datetime(
                @change.inserted_at
              )}
            </p>
            <p :if={@change.applier_id && @change.applier_id != @change.requester_id}>
              {gettext("Validée par %{name}", name: @summary.applier_name || "—")}
              <span :if={@change.applied_at}>· {Dates.short_datetime(@change.applied_at)}</span>
            </p>
            <p :if={@change.status == :applied and StaffMarks.self_approved?(@change, @summary)}>
              {gettext(
                "Validée sans second approbateur : seul censeur ou chef d’établissement de l’école"
              )}
              <span :if={@change.applied_at}>· {Dates.short_datetime(@change.applied_at)}</span>
            </p>
            <p :if={decision_text(@change.status, @summary.decider_name || "—")}>
              {decision_text(@change.status, @summary.decider_name || "—")}
              <span :if={@change.decided_at}>· {Dates.short_datetime(@change.decided_at)}</span>
              <span :if={@change.decision_reason}>· {@change.decision_reason}</span>
            </p>
            <p>
              <span class="font-semibold">{gettext("Motif de la modification")}</span>
              · {@change.reason}
            </p>
          </div>

          <StaffMarksLive.change_details
            summary={@summary}
            operation={@change.operation}
            staff?={@can_manage?}
            applied?={@change.status == :applied}
          />

          <div
            :if={@can_manage? and match?({:stale, _}, @state)}
            id="staff-change-stale"
            class="alert alert-warning flex-col items-start text-sm"
          >
            <p class="font-semibold">{gettext("Cette demande n’est plus à jour")}</p>
            <p>
              {gettext(
                "Les notes, la liste des élèves ou les bulletins ont changé depuis la demande : elle ne peut plus être validée. Clôturez-la et, si besoin, faites une nouvelle demande."
              )}
            </p>
            <div class="flex flex-wrap gap-2">
              <button
                id="close-staff-change"
                type="button"
                phx-click="close"
                class="btn btn-sm btn-warning"
              >
                {gettext("Clôturer la demande")}
              </button>
              <.link
                id="staff-change-renew"
                navigate={renew_path(@change)}
                class="btn btn-sm btn-ghost"
              >
                {gettext("Nouvelle demande")}
              </.link>
            </div>
          </div>

          <div
            :if={
              @can_manage? and @state == :ready and
                @current_scope.current_user.id != @change.requester_id
            }
            class="space-y-3 border-t border-base-300 pt-4"
          >
            <button
              id="approve-staff-change"
              type="button"
              phx-click="approve"
              data-confirm={gettext("Appliquer les modifications affichées ?")}
              class="btn btn-primary"
            >
              {gettext("Valider la modification")}
            </button>
            <form id="refuse-staff-change" phx-submit="refuse" class="space-y-2">
              <.input
                type="textarea"
                name="reason"
                label={gettext("Motif du refus")}
                value={@refuse_reason}
                maxlength="500"
                required
              />
              <button type="submit" class="btn btn-outline btn-error btn-sm">
                {gettext("Refuser la demande")}
              </button>
            </form>
          </div>

          <div
            :if={
              @can_manage? and @change.status == :pending and
                @current_scope.current_user.id == @change.requester_id
            }
            class="flex flex-wrap items-center gap-2 border-t border-base-300 pt-4 text-sm"
          >
            <p :if={@state == :ready and not @sole_approver?} class="text-base-content/70">
              {gettext("Un autre censeur ou chef d’établissement doit valider cette demande.")}
            </p>
            <div :if={@state == :ready and @sole_approver?} class="w-full space-y-2">
              <p class="text-base-content/70">
                {gettext(
                  "Vous êtes le seul censeur ou chef d’établissement : vous pouvez valider vous-même. L’historique et l’enseignant verront qu’il n’y a pas eu de second approbateur."
                )}
              </p>
              <button
                id="self-approve-staff-change"
                type="button"
                phx-click="approve"
                data-confirm={
                  gettext(
                    "Valider vous-même, sans second approbateur ? Les modifications affichées seront appliquées."
                  )
                }
                class="btn btn-primary btn-sm"
              >
                {gettext("Valider moi-même")}
              </button>
            </div>
            <button
              id="cancel-staff-change"
              type="button"
              phx-click="cancel"
              data-confirm={gettext("Annuler cette demande ?")}
              class="btn btn-ghost btn-sm"
            >
              {gettext("Annuler la demande")}
            </button>
          </div>

          <div class="flex flex-wrap gap-2">
            <.link
              :if={@can_manage? and reversible?(@change, @reversal_pending?)}
              id="reverse-staff-change"
              navigate={~p"/school/marks-management?#{[reverse: @change.id]}"}
              class="btn btn-outline"
            >
              {if @change.operation == :archive,
                do: gettext("Restaurer"),
                else: gettext("Annuler le déplacement")}
            </.link>
            <p :if={@reversal_pending?} class="text-sm text-base-content/70">
              {gettext("Une annulation attend sa validation.")}
            </p>
            <.link :if={@can_manage?} navigate={~p"/school/marks-management"} class="btn btn-ghost">
              {gettext("Gestion des notes")}
            </.link>
          </div>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
