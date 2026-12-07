defmodule TeacherAssistantWeb.School.StaffMarkHistoryLive do
  @moduledoc "The school audit record. A teacher can read completed changes to their own courses."
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.Academics.StaffMarks
  alias TeacherAssistantWeb.{Dates, NotificationText}
  alias TeacherAssistantWeb.School.StaffMarksLive

  def mount(%{"id" => id}, _session, socket) do
    scope = socket.assigns.current_scope

    case StaffMarks.fetch_history(scope, id) do
      {:ok, change} ->
        {:ok,
         assign(socket,
           change: change,
           can_manage?: StaffMarks.manage?(scope),
           page_title: gettext("Historique des modifications")
         )}

      _ ->
        {:ok,
         socket
         |> put_flash(:error, gettext("Access denied."))
         |> push_navigate(to: ~p"/school/notifications")}
    end
  end

  def handle_event("approve", _params, socket) do
    case StaffMarks.approve(socket.assigns.current_scope, socket.assigns.change.id) do
      {:ok, change} ->
        {:noreply,
         socket
         |> assign(:change, change)
         |> put_flash(:info, gettext("Modification enregistrée."))}

      {:error, error} when error in [:stale, :conflict, :pending_correction, :roster_mismatch] ->
        {:noreply,
         put_flash(
           socket,
           :error,
           gettext("Les données ont changé. Vérifiez de nouveau la modification.")
         )}

      {:error, :self_approval} ->
        {:noreply,
         put_flash(socket, :error, gettext("Un autre responsable doit valider cette demande."))}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, gettext("Impossible de valider cette modification."))}
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section class="mx-auto max-w-4xl space-y-4">
        <.page_header title={NotificationText.staff_mark_action(@change.operation)} />
        <div class="ta-panel space-y-4">
          <p :if={@change.status == "pending"} class="badge badge-warning">
            {gettext("En attente de validation")}
          </p>
          <p :if={@change.status == "applied"} class="badge badge-success">
            {gettext("Modification enregistrée.")}
          </p>
          <p class="text-sm">
            {@change.details.requester_name} · {Dates.short(DateTime.to_date(@change.inserted_at))}
          </p>
          <p :if={@change.applier_id && @change.applier_id != @change.requester_id} class="text-sm">
            {gettext("Validée par %{name}", name: @change.details.applier_name)}
          </p>
          <p class="text-sm">
            <span class="font-semibold">{gettext("Motif de la modification")}</span>
            · {@change.reason}
          </p>
          <StaffMarksLive.change_details details={@change.details} />
          <div class="flex flex-wrap gap-2">
            <button
              :if={
                @can_manage? && @change.status == "pending" &&
                  @current_scope.current_user.id != @change.requester_id
              }
              id="approve-staff-change"
              type="button"
              phx-click="approve"
              data-confirm={gettext("Appliquer les modifications affichées ?")}
              class="btn btn-primary"
            >
              {gettext("Valider la modification")}
            </button>
            <.link
              :if={
                @can_manage? && @change.status == "applied" &&
                  @change.operation in ["move", "archive"]
              }
              id="reverse-staff-change"
              navigate={~p"/school/marks-management?#{[reverse: @change.id]}"}
              class="btn btn-outline"
            >
              {if @change.operation == "archive",
                do: gettext("Restaurer"),
                else: gettext("Annuler le déplacement")}
            </.link>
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
