defmodule TeacherAssistantWeb.School.ResultsLayoutLive do
  @moduledoc """
  The groupings of the « Synthèse des taux de réussite » (2026-12-09): sections (one
  sheet each), their groups (one « Total » line each) and the série/filière/level keys
  each group gathers. Pre-filled by `ResultsSynthesis.default_layout/1`; every change is
  saved at once and kept for the following years.
  """
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.{Accounts, Enrollment, Organization, ReportCards}
  alias TeacherAssistant.Academics.ResultsSynthesis

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    year = scope.current_academic_year || Organization.current_academic_year(scope)

    if ReportCards.can_publish?(scope) and year do
      classes = Enrollment.list_class_groups(scope, year)

      {:ok,
       socket
       |> assign(
         page_title: gettext("Regroupements de la synthèse"),
         classes: classes,
         counts: Enum.frequencies_by(classes, &ResultsSynthesis.class_key/1),
         saved?: ResultsSynthesis.saved?(scope)
       )
       |> put_sections(ResultsSynthesis.layout(scope, classes))}
    else
      {:ok,
       socket |> put_flash(:error, gettext("Access denied.")) |> push_navigate(to: ~p"/school")}
    end
  end

  def handle_event("move", %{"key" => key, "to" => to}, socket) do
    sections = remove_key(socket.assigns.sections, key)

    sections =
      case target(sections, to) do
        {s, g} -> update_group(sections, s, g, &%{&1 | keys: &1.keys ++ [key]})
        nil -> sections
      end

    {:noreply, save(socket, sections)}
  end

  def handle_event("rename_section", %{"s" => s, "name" => name}, socket) do
    with {s, ""} <- Integer.parse(s),
         name when name != "" <- String.trim(name),
         %{} <- Enum.at(socket.assigns.sections, s) do
      {:noreply, save(socket, List.update_at(socket.assigns.sections, s, &%{&1 | name: name}))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("rename_group", %{"to" => to, "name" => name}, socket) do
    with {s, g} <- target(socket.assigns.sections, to),
         name when name != "" <- String.trim(name) do
      {:noreply, save(socket, update_group(socket.assigns.sections, s, g, &%{&1 | name: name}))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("add_group", %{"s" => s}, socket) do
    case Integer.parse(s) do
      {s, ""} when s >= 0 and s < length(socket.assigns.sections) ->
        group = %{name: gettext("Nouveau groupe"), keys: []}

        {:noreply,
         save(
           socket,
           List.update_at(socket.assigns.sections, s, &%{&1 | groups: &1.groups ++ [group]})
         )}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("add_section", _params, socket) do
    section = %{name: gettext("Nouvelle section"), groups: []}
    {:noreply, save(socket, socket.assigns.sections ++ [section])}
  end

  # Only an empty group or section goes: its keys would otherwise silently fall out.
  def handle_event("delete_group", %{"to" => to}, socket) do
    case target(socket.assigns.sections, to) do
      {s, g} ->
        sections = socket.assigns.sections

        if Enum.at(Enum.at(sections, s).groups, g).keys == [] do
          {:noreply,
           save(
             socket,
             List.update_at(sections, s, &%{&1 | groups: List.delete_at(&1.groups, g)})
           )}
        else
          {:noreply, socket}
        end

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("delete_section", %{"s" => s}, socket) do
    with {s, ""} <- Integer.parse(s),
         %{groups: []} <- Enum.at(socket.assigns.sections, s) do
      {:noreply, save(socket, List.delete_at(socket.assigns.sections, s))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("reset", _params, socket) do
    case Accounts.update_results_layout(socket.assigns.current_scope, nil) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(saved?: false)
         |> put_sections(ResultsSynthesis.default_layout(socket.assigns.classes))
         |> put_flash(:info, gettext("Regroupements proposés rétablis."))}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Enregistrement impossible."))}
    end
  end

  defp save(socket, sections) do
    case Accounts.update_results_layout(socket.assigns.current_scope, sections) do
      {:ok, _} -> socket |> assign(saved?: true) |> put_sections(sections)
      {:error, _} -> put_flash(socket, :error, gettext("Enregistrement impossible."))
    end
  end

  defp put_sections(socket, sections) do
    assign(socket,
      sections: sections,
      unassigned: ResultsSynthesis.unassigned(sections, socket.assigns.classes)
    )
  end

  # "s-g" → {s, g} when that group exists.
  defp target(sections, to) do
    with [s, g] <- String.split(to, "-"),
         {s, ""} <- Integer.parse(s),
         {g, ""} <- Integer.parse(g),
         true <- s >= 0 and g >= 0,
         %{groups: groups} <- Enum.at(sections, s),
         %{} <- Enum.at(groups, g) do
      {s, g}
    else
      _ -> nil
    end
  end

  defp update_group(sections, s, g, fun),
    do: List.update_at(sections, s, &%{&1 | groups: List.update_at(&1.groups, g, fun)})

  defp remove_key(sections, key) do
    Enum.map(sections, fn section ->
      %{section | groups: Enum.map(section.groups, &%{&1 | keys: List.delete(&1.keys, key)})}
    end)
  end

  defp group_options(sections) do
    for {section, s} <- Enum.with_index(sections), section.groups != [] do
      {section.name,
       for({group, g} <- Enum.with_index(section.groups), do: {group.name, "#{s}-#{g}"})}
    end
  end

  attr :key, :string, required: true
  attr :at, :string, required: true
  attr :count, :integer, required: true
  attr :options, :list, required: true

  # One série / filière / level: its classes this year and the group it is in.
  defp key_row(assigns) do
    ~H"""
    <form
      id={"layout-key-#{:erlang.phash2(@key)}"}
      phx-change="move"
      class="flex items-center justify-between gap-3 py-2"
    >
      <input type="hidden" name="key" value={@key} />
      <span class="min-w-0">
        <span class="font-medium">{@key}</span>
        <span class="block text-xs text-base-content/70">
          {if @count > 0,
            do: ngettext("%{count} classe", "%{count} classes", @count),
            else: gettext("aucune classe cette année")}
        </span>
      </span>
      <select
        name="to"
        aria-label={gettext("Groupe de %{key}", key: @key)}
        class="select select-sm w-44 max-w-[55%] sm:w-64"
      >
        <option value="" selected={@at == ""}>{gettext("À classer")}</option>
        <optgroup :for={{section, groups} <- @options} label={section}>
          <option :for={{label, value} <- groups} value={value} selected={value == @at}>
            {label}
          </option>
        </optgroup>
      </select>
    </form>
    """
  end

  def render(assigns) do
    assigns = assign(assigns, :options, group_options(assigns.sections))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section class="mx-auto max-w-3xl space-y-5">
        <.link navigate={~p"/school/results"} class="link link-hover text-sm">
          <.icon name="hero-arrow-left" class="size-4" /> {gettext("Résultats de l’établissement")}
        </.link>

        <.page_header
          title={@page_title}
          subtitle={
            gettext(
              "Une feuille par section, une ligne « Total » par groupe. Gardés d’une année à l’autre."
            )
          }
        />

        <p :if={not @saved?} id="layout-proposed" class="alert alert-info text-sm">
          <.icon name="hero-light-bulb" class="size-5" />
          {gettext(
            "Regroupements proposés d’après les séries et filières. Ils sont enregistrés dès votre première modification."
          )}
        </p>

        <section
          :if={@unassigned != []}
          id="layout-unassigned"
          class="rounded-box border border-warning/50 bg-warning/10 p-4"
        >
          <h2 class="font-semibold">{gettext("À classer")}</h2>
          <p class="text-sm text-base-content/75">
            {gettext(
              "Ces classes s’impriment sous « Autres classes » tant qu’elles n’ont pas de groupe."
            )}
          </p>
          <div class="divide-y divide-base-300">
            <.key_row
              :for={key <- @unassigned}
              key={key}
              at=""
              count={Map.get(@counts, key, 0)}
              options={@options}
            />
          </div>
        </section>

        <section
          :for={{section, s} <- Enum.with_index(@sections)}
          id={"layout-section-#{s}"}
          class="overflow-hidden rounded-box border border-base-300 bg-base-100"
        >
          <form
            id={"layout-section-name-#{s}"}
            phx-submit="rename_section"
            phx-change="rename_section"
            class="flex items-center gap-2 border-b border-base-300 bg-base-200 px-4 py-3"
          >
            <input type="hidden" name="s" value={s} />
            <input
              type="text"
              name="name"
              value={section.name}
              phx-debounce="blur"
              aria-label={gettext("Nom de la section")}
              class="input input-sm grow font-semibold"
            />
            <button
              :if={section.groups == []}
              type="button"
              phx-click="delete_section"
              phx-value-s={s}
              class="btn btn-ghost btn-sm"
            >
              {gettext("Supprimer")}
            </button>
          </form>

          <div
            :for={{group, g} <- Enum.with_index(section.groups)}
            id={"layout-group-#{s}-#{g}"}
            class="border-b border-base-300 px-4 py-3 last:border-b-0"
          >
            <form
              id={"layout-group-name-#{s}-#{g}"}
              phx-change="rename_group"
              phx-submit="rename_group"
              class="flex items-center gap-2"
            >
              <input type="hidden" name="to" value={"#{s}-#{g}"} />
              <span class="text-sm text-base-content/70">{gettext("Total")}</span>
              <input
                type="text"
                name="name"
                value={group.name}
                phx-debounce="blur"
                aria-label={gettext("Nom du groupe")}
                class="input input-sm grow"
              />
              <button
                :if={group.keys == []}
                type="button"
                phx-click="delete_group"
                phx-value-to={"#{s}-#{g}"}
                class="btn btn-ghost btn-sm"
              >
                {gettext("Supprimer")}
              </button>
            </form>
            <p :if={group.keys == []} class="mt-2 text-sm text-base-content/70">
              {gettext("Aucune série ou filière : choisissez ce groupe dans la liste d’une classe.")}
            </p>
            <div class="divide-y divide-base-300">
              <.key_row
                :for={key <- group.keys}
                key={key}
                at={"#{s}-#{g}"}
                count={Map.get(@counts, key, 0)}
                options={@options}
              />
            </div>
          </div>

          <div class="px-4 py-3">
            <button
              type="button"
              id={"layout-add-group-#{s}"}
              phx-click="add_group"
              phx-value-s={s}
              class="btn btn-ghost btn-sm"
            >
              <.icon name="hero-plus" class="size-4" /> {gettext("Groupe")}
            </button>
          </div>
        </section>

        <div class="flex flex-wrap gap-2">
          <button type="button" id="layout-add-section" phx-click="add_section" class="btn btn-sm">
            <.icon name="hero-plus" class="size-4" /> {gettext("Section")}
          </button>
          <button
            :if={@saved?}
            type="button"
            id="layout-reset"
            phx-click="reset"
            data-confirm={
              gettext("Revenir aux regroupements proposés ? Vos changements seront perdus.")
            }
            class="btn btn-ghost btn-sm"
          >
            {gettext("Revenir aux regroupements proposés")}
          </button>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
