defmodule TeacherAssistantWeb.Onboarding.WelcomeLive do
  @moduledoc """
  « Qui êtes-vous ? » — where a signed-in user with no school lands. Someone who runs a
  school goes on to create it; a teacher is told their school adds them, and is shown
  what to give the censeur (spec 2026-12-11 A).
  """
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.{Organization, Scope}
  alias TeacherAssistant.Accounts.Phone

  def mount(_params, _session, socket) do
    if member?(socket.assigns.current_scope.current_user) do
      {:ok, push_navigate(socket, to: ~p"/school")}
    else
      {:ok, assign(socket, page_title: gettext("Bienvenue sur Scolaka"), not_yet?: false)}
    end
  end

  def handle_params(params, _uri, socket),
    do: {:noreply, assign(socket, :as, if(params["as"] == "teacher", do: :teacher))}

  def handle_event("teacher", _params, socket),
    do: {:noreply, push_patch(socket, to: ~p"/welcome?as=teacher")}

  def handle_event("check", _params, socket) do
    if member?(socket.assigns.current_scope.current_user),
      do: {:noreply, push_navigate(socket, to: ~p"/school")},
      else: {:noreply, assign(socket, :not_yet?, true)}
  end

  defp member?(user), do: Organization.list_workspaces_for(%Scope{current_user: user}) != []

  # What the school needs to add this account: the phone, else the e-mail.
  defp identity(%{phone: phone}) when not is_nil(phone), do: Phone.format(to_string(phone))
  defp identity(%{email: email}), do: to_string(email)

  defp whatsapp_url(user) do
    text =
      gettext("Bonjour, merci de m'ajouter à notre établissement sur Scolaka : %{who}",
        who: identity(user)
      )

    # %20, not « + »: some WhatsApp clients show a « + » literally.
    "https://wa.me/?text=" <> URI.encode(text, &URI.char_unreserved?/1)
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section id="welcome" class="mx-auto max-w-2xl space-y-6">
        <.page_header eyebrow={gettext("Bienvenue")} title={gettext("Qui êtes-vous ?")} />

        <div :if={@as != :teacher} class="grid gap-4 sm:grid-cols-2">
          <.link
            id="welcome-head"
            navigate={~p"/schools/new"}
            class="ta-board group flex flex-col gap-3 p-5 transition hover:-translate-y-0.5 hover:border-primary"
          >
            <.icon name="hero-building-library" class="size-7 text-primary" />
            <span class="text-lg font-semibold leading-tight">
              {gettext("Je dirige ou j'administre un établissement")}
            </span>
            <span class="text-sm text-base-content/70">
              {gettext("Proviseur, principal, directeur, censeur : inscrivez votre établissement.")}
            </span>
          </.link>

          <button
            id="welcome-teacher"
            type="button"
            phx-click="teacher"
            class="ta-board group flex flex-col gap-3 p-5 text-left transition hover:-translate-y-0.5 hover:border-primary"
          >
            <.icon name="hero-academic-cap" class="size-7 text-primary" />
            <span class="text-lg font-semibold leading-tight">
              {gettext("Je suis enseignant(e)")}
            </span>
            <span class="text-sm text-base-content/70">
              {gettext("Votre établissement est peut-être déjà sur Scolaka.")}
            </span>
          </button>
        </div>

        <div :if={@as == :teacher} id="welcome-teacher-steps" class="ta-board space-y-5 p-5 sm:p-6">
          <p class="text-base leading-relaxed">
            {gettext(
              "Ne créez pas d'établissement : c'est votre établissement qui vous ajoute. Donnez ceci à votre censeur ou à votre proviseur :"
            )}
          </p>

          <p
            id="welcome-identity"
            class={[
              "ta-num rounded-box bg-base-200 px-4 py-3 text-center font-semibold tracking-wide break-all",
              if(@current_scope.current_user.phone, do: "text-2xl", else: "text-lg sm:text-xl")
            ]}
          >
            {identity(@current_scope.current_user)}
          </p>

          <div class="flex flex-wrap gap-3">
            <a
              id="welcome-whatsapp"
              href={whatsapp_url(@current_scope.current_user)}
              target="_blank"
              rel="noopener"
              class="btn btn-success gap-2"
            >
              <.icon name="hero-chat-bubble-left-right" class="size-5" />
              {gettext("Envoyer par WhatsApp")}
            </a>
            <button id="welcome-check" type="button" phx-click="check" class="btn btn-outline gap-2">
              <.icon name="hero-arrow-path" class="size-5" />
              {gettext("J'ai été ajouté(e)")}
            </button>
          </div>

          <p :if={@not_yet?} id="welcome-not-yet" class="text-sm text-warning">
            {gettext(
              "Pas encore : vous n'êtes membre d'aucun établissement. Réessayez quand votre établissement vous a ajouté(e)."
            )}
          </p>

          <p class="border-t border-base-300 pt-4 text-sm text-base-content/70">
            {gettext("Vous dirigez un établissement ?")}
            <.link id="welcome-teacher-create" navigate={~p"/schools/new"} class="link link-primary">
              {gettext("Inscrire mon établissement")}
            </.link>
          </p>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
