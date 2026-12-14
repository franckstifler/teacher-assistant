defmodule TeacherAssistantWeb.School.QuickEntryLive do
  @moduledoc """
  « Saisie rapide » (spec 2026-12-11 B): the Proviseur or Censeur types a teacher's paper
  sheet — one class and one subject, every séquence open for entry side by side. The
  name box finds a pupil from an unordered sheet; Entrée moves along the row and back to
  the box (`QuickEntry` hook). Each cell saves on blur through `QuickEntry.save/5`.
  """
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.Academics.{MarkEntry, QuickEntry, SchoolTemplates, StaffMarks}
  alias TeacherAssistant.{Assessment, Organization}

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    year = StaffMarks.manage?(scope) && Organization.current_academic_year(scope)

    with %{} <- year,
         {:ok, courses} <- StaffMarks.courses(scope, year) do
      {:ok,
       assign(socket,
         page_title: gettext("Saisie rapide"),
         courses: courses,
         classes:
           courses
           |> Enum.map(& &1.class_group)
           |> Enum.uniq_by(& &1.id)
           |> Enum.sort_by(&SchoolTemplates.class_sort_key/1),
         class_id: nil,
         course_id: nil,
         grid: nil,
         q: "",
         missing_only?: false,
         typed: %{},
         error: nil,
         competences: %{}
       )}
    else
      _ ->
        {:ok,
         socket |> put_flash(:error, gettext("Access denied.")) |> push_navigate(to: ~p"/school")}
    end
  end

  def handle_params(params, _uri, socket) do
    course_id = present(params["course"])

    class_id =
      present(params["class"]) ||
        Enum.find_value(socket.assigns.courses, &(&1.id == course_id && &1.class_group_id))

    # `written`: cells saved during this visit (fixing one's own typo notifies no one);
    # `notified`: columns whose teacher was already told.
    socket =
      assign(socket,
        class_id: class_id,
        course_id: course_id,
        typed: %{},
        error: nil,
        written: MapSet.new(),
        notified: MapSet.new()
      )

    case course_id && QuickEntry.grid(socket.assigns.current_scope, course_id) do
      nil ->
        {:noreply, assign(socket, :grid, nil)}

      {:ok, grid} ->
        {:noreply,
         assign(socket,
           grid: grid,
           class_id: grid.course.class_group_id,
           competences: competences(socket.assigns.current_scope, grid)
         )}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(:grid, nil)
         |> put_flash(:error, gettext("Ce cours est introuvable."))}
    end
  end

  def handle_event("pick", params, socket) do
    class_id = present(params["class"])

    course_id =
      if class_id == socket.assigns.class_id, do: present(params["course"]), else: nil

    query = Enum.reject([class: class_id, course: course_id], &is_nil(elem(&1, 1)))
    {:noreply, push_patch(socket, to: ~p"/school/quick-entry?#{query}")}
  end

  def handle_event("search", %{"q" => q}, socket), do: {:noreply, assign(socket, :q, q)}

  def handle_event("toggle_missing", _params, socket),
    do: {:noreply, update(socket, :missing_only?, &(not &1))}

  def handle_event("save", %{"key" => key, "student" => student_id} = params, socket) do
    raw = params["value"] || ""
    %{grid: grid, typed: typed} = socket.assigns

    if unchanged?(grid, key, student_id, raw) and not Map.has_key?(typed, {student_id, key}) do
      {:noreply, socket}
    else
      save(socket, key, student_id, raw)
    end
  end

  def handle_event("save", _params, socket), do: {:noreply, socket}

  # Blur and Entrée both send the séquence's text; an unchanged one writes nothing.
  def handle_event("save_competence", %{"seq" => seq_id, "value" => text}, socket) do
    %{grid: grid, competences: competences, current_scope: scope} = socket.assigns
    text = String.trim(text)

    with %{} <- grid,
         true <- Map.has_key?(competences, seq_id),
         [%{sequence: seq, read_only?: false} | _] <-
           Enum.filter(grid.columns, &(&1.sequence.id == seq_id)),
         false <- text == (competences[seq_id] || "") do
      case Assessment.put_sequence_competence(scope, grid.course, seq, text) do
        :ok ->
          {:noreply,
           socket
           |> assign(
             competences: Map.put(competences, seq_id, if(text == "", do: nil, else: text))
           )
           |> put_flash(:info, gettext("Compétence enregistrée."))}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, gettext("Compétence non enregistrée."))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("save_competence", _params, socket), do: {:noreply, socket}

  defp save(socket, key, student_id, raw) do
    %{current_scope: scope, course_id: course_id, typed: typed} = socket.assigns

    case QuickEntry.save(scope, course_id, key, student_id, raw) do
      {:ok, grid} ->
        {:noreply,
         socket
         |> notify_if_replaced(grid, key, student_id)
         |> assign(grid: grid, typed: Map.delete(typed, {student_id, key}), error: nil)}

      {:error, reason} when reason in [:unreadable, :out_of_range] ->
        # The keyboard flow has moved on: bring the cursor back to the refused cell.
        {:noreply,
         socket
         |> assign(
           typed: Map.put(typed, {student_id, key}, raw),
           error: cell_error(reason, socket.assigns.grid, student_id, raw)
         )
         |> push_event("qe-focus", %{id: "qe-cell-#{student_id}-#{key}"})}

      {:error, reason} ->
        grid =
          case QuickEntry.grid(scope, course_id) do
            {:ok, grid} -> grid
            _ -> socket.assigns.grid
          end

        # The rebuilt grid may equal the old one, leaving the typed text in the browser's
        # input as if saved: put the stored value back explicitly.
        {:noreply,
         socket
         |> assign(grid: grid, typed: Map.delete(typed, {student_id, key}), error: nil)
         |> push_event("qe-reset", %{
           id: "qe-cell-#{student_id}-#{key}",
           value: stored_value(grid, student_id, key)
         })
         |> put_flash(:error, refusal(reason))}
    end
  end

  # A mark stored before this visit, now changed or cleared: one notice per column.
  defp notify_if_replaced(socket, grid, key, student_id) do
    %{grid: before, written: written, notified: notified, current_scope: scope} = socket.assigns
    old = stored_value(before, student_id, key)

    if old != "" and old != stored_value(grid, student_id, key) and
         not MapSet.member?(written, {student_id, key}) and not MapSet.member?(notified, key) do
      column = Enum.find(grid.columns, &(&1.key == key))
      :ok = QuickEntry.notify_teacher(scope, grid.course, column)

      assign(socket,
        written: MapSet.put(written, {student_id, key}),
        notified: MapSet.put(notified, key)
      )
    else
      assign(socket, :written, MapSet.put(written, {student_id, key}))
    end
  end

  defp stored_value(grid, student_id, key) do
    case Enum.find(grid.rows, &(&1.student.id == student_id)) do
      %{values: values} -> Map.get(values, key, "")
      _ -> ""
    end
  end

  # Leaving a cell untouched (Tab, Entrée) writes nothing.
  defp unchanged?(grid, key, student_id, raw) do
    with %{} <- grid,
         %{values: values} <- Enum.find(grid.rows, &(&1.student.id == student_id)),
         {:ok, entry} <- MarkEntry.parse(raw) do
      display(entry) == Map.get(values, key)
    else
      _ -> false
    end
  end

  defp display(:blank), do: ""
  defp display({:graded, d}), do: MarkEntry.format(:graded, d)
  defp display(status), do: MarkEntry.format(status, nil)

  defp cell_error(reason, grid, student_id, raw) do
    name =
      case Enum.find(grid.rows, &(&1.student.id == student_id)) do
        %{student: s} -> s.full_name
        _ -> ""
      end

    case reason do
      :unreadable ->
        gettext("%{name} : « %{value} » n'est pas une note (ex. 12,5 · abs · abj).",
          name: name,
          value: raw
        )

      :out_of_range ->
        gettext("%{name} : « %{value} » dépasse le barème.", name: name, value: raw)
    end
  end

  defp refusal(:closed),
    do: gettext("Cette séquence n'est plus ouverte à la saisie : rien n'a été enregistré.")

  defp refusal(:read_only),
    do: gettext("Un bulletin est publié pour cette période : passez par « Gestion des notes ».")

  defp refusal(_reason), do: gettext("Note non enregistrée. Rechargez la page et réessayez.")

  defp present(value) when is_binary(value) and value != "", do: value
  defp present(_value), do: nil

  # --- view helpers ------------------------------------------------------------------

  defp class_courses(courses, class_id),
    do:
      courses
      |> Enum.filter(&(&1.class_group_id == class_id))
      |> Enum.sort_by(&String.downcase(&1.subject || ""))

  defp course_label(course), do: "#{course.subject} — #{course.teacher && course.teacher.name}"

  defp visible_rows(grid, q, missing_only?) do
    needle = fold(q)
    editable = for c <- grid.columns, not c.read_only?, do: c.key

    Enum.filter(grid.rows, fn row ->
      (needle == "" or String.contains?(fold(row.student.full_name), needle)) and
        (not missing_only? or not done?(row, editable))
    end)
  end

  defp done?(_row, []), do: false
  defp done?(row, editable), do: Enum.all?(editable, &(row.values[&1] != ""))

  # Case- and accent-insensitive: « Élodie » matches « elo ».
  defp fold(text) do
    text
    |> String.trim()
    |> :unicode.characters_to_nfd_binary()
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
  end

  defp groups(columns), do: Enum.chunk_by(columns, & &1.sequence.id)

  # The grid's séquences whose competence is due (APC on, séquence started):
  # `%{sequence_id => text | nil}`; empty when the report card has no APC.
  defp competences(scope, grid) do
    grid.columns
    |> Enum.map(& &1.sequence)
    |> Enum.uniq_by(& &1.id)
    |> Enum.reduce(%{}, fn seq, acc ->
      case Assessment.competences_due(scope, seq, [grid.course.id]) do
        nil -> acc
        texts -> Map.put(acc, seq.id, texts[grid.course.id])
      end
    end)
  end

  defp max_label(max), do: "/" <> MarkEntry.format(:graded, max)

  defp management_path(grid, seq),
    do:
      ~p"/school/marks-management?#{[class: grid.course.class_group_id, course: grid.course.id, seq: seq.id]}"

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section id="quick-entry" class="space-y-5" phx-hook="QuickEntry">
        <.page_header
          eyebrow={gettext("Notes")}
          title={gettext("Saisie rapide")}
        />
        <p class="max-w-2xl text-sm text-base-content/70">
          {gettext(
            "Tapez la fiche d'un enseignant : une classe, une matière, toutes les séquences ouvertes. Cherchez l'élève par son nom, tapez ses notes, Entrée pour passer au suivant."
          )}
        </p>

        <.form
          for={%{}}
          id="quick-entry-pick"
          phx-change="pick"
          class="grid gap-3 sm:grid-cols-2 sm:max-w-2xl"
        >
          <label class="fieldset">
            <span class="fieldset-legend">{gettext("Classe")}</span>
            <select name="class" class="select w-full">
              <option value="">{gettext("Choisir une classe")}</option>
              <option :for={cg <- @classes} value={cg.id} selected={cg.id == @class_id}>
                {cg.label}
              </option>
            </select>
          </label>
          <label class="fieldset">
            <span class="fieldset-legend">{gettext("Matière")}</span>
            <select name="course" class="select w-full" disabled={is_nil(@class_id)}>
              <option value="">{gettext("Choisir une matière")}</option>
              <option
                :for={course <- class_courses(@courses, @class_id)}
                value={course.id}
                selected={course.id == @course_id}
              >
                {course_label(course)}
              </option>
            </select>
          </label>
        </.form>

        <div :if={@grid} class="space-y-4">
          <div class="flex flex-wrap items-end gap-3">
            <.form
              for={%{}}
              id="quick-entry-search-form"
              phx-change="search"
              phx-submit="search"
              class="min-w-[16rem] flex-1 sm:max-w-sm"
            >
              <label class="input w-full">
                <.icon name="hero-magnifying-glass" class="size-4 opacity-60" />
                <input
                  id="quick-entry-search"
                  type="search"
                  name="q"
                  value={@q}
                  placeholder={gettext("Nom de l'élève…")}
                  autocomplete="off"
                  phx-debounce="100"
                  aria-label={gettext("Chercher un élève")}
                />
              </label>
            </.form>
            <label class="label cursor-pointer gap-2 text-sm">
              <input
                id="quick-entry-missing-only"
                type="checkbox"
                class="toggle toggle-sm"
                checked={@missing_only?}
                phx-click="toggle_missing"
              />
              {gettext("Seulement les élèves sans note")}
            </label>
            <div class="ml-auto flex flex-wrap gap-2">
              <.link
                id="quick-entry-print"
                href={~p"/school/quick-entry/print?#{[course: @grid.course.id]}"}
                target="_blank"
                class="btn btn-ghost btn-sm gap-1"
              >
                <.icon name="hero-printer" class="size-4" />{gettext("Imprimer la fiche")}
              </.link>
              <.link
                id="quick-entry-print-class"
                href={~p"/school/quick-entry/print?#{[class: @grid.course.class_group_id]}"}
                target="_blank"
                class="btn btn-ghost btn-sm gap-1"
              >
                <.icon name="hero-document-duplicate" class="size-4" />{gettext("Fiches de la classe")}
              </.link>
            </div>
          </div>

          <p :if={@error} id="quick-entry-error" role="alert" class="text-sm font-medium text-error">
            {@error}
          </p>

          <p :if={@grid.columns == []} id="quick-entry-none" class="ta-leaf text-sm">
            {gettext("Aucune séquence n'est ouverte à la saisie pour le moment.")}
          </p>

          <div :if={@grid.columns != []} class="ta-section overflow-x-auto">
            <table id="quick-entry-grid" class="w-full border-collapse text-sm">
              <thead>
                <tr class="border-b border-base-content/10">
                  <th rowspan="2" class="sticky left-0 z-10 bg-base-100 px-3 py-2 text-left">
                    {gettext("Élève")}
                  </th>
                  <th
                    :for={group <- groups(@grid.columns)}
                    colspan={length(group)}
                    class="px-2 pt-2 text-center text-xs font-semibold uppercase tracking-wide text-base-content/70"
                  >
                    {gettext("Séquence %{n}", n: hd(group).sequence.number)}
                    <.link
                      :if={hd(group).read_only?}
                      navigate={management_path(@grid, hd(group).sequence)}
                      class="mt-1 block text-[0.7rem] font-medium normal-case tracking-normal text-warning link"
                    >
                      {gettext("Bulletin publié — Gestion des notes")}
                    </.link>
                    <.competence_line
                      :if={Map.has_key?(@competences, hd(group).sequence.id)}
                      seq_id={hd(group).sequence.id}
                      text={@competences[hd(group).sequence.id]}
                      read_only?={hd(group).read_only?}
                    />
                  </th>
                </tr>
                <tr class="border-b border-base-content/10">
                  <th
                    :for={col <- @grid.columns}
                    id={"qe-col-#{col.key}"}
                    class="px-2 pb-2 text-center font-medium"
                  >
                    <span class="block truncate">{col.label}</span>
                    <span
                      :if={is_nil(col.assessment)}
                      class="block text-[0.7rem] text-base-content/60"
                    >
                      {gettext("créée à la 1re note")}
                    </span>
                    <span class="ta-num block text-xs text-base-content/60">
                      {max_label(col.max)} · {col.filled}/{length(@grid.rows)}
                    </span>
                  </th>
                </tr>
              </thead>
              <tbody>
                <tr
                  :for={row <- visible_rows(@grid, @q, @missing_only?)}
                  id={"qe-row-#{row.student.id}"}
                  data-qe-row
                  class="border-b border-base-content/5 hover:bg-base-200/50"
                >
                  <th
                    scope="row"
                    class="sticky left-0 z-10 bg-base-100 px-3 py-1.5 text-left font-normal max-sm:max-w-[9.5rem] max-sm:px-2 max-sm:text-xs max-sm:leading-tight max-sm:break-words"
                  >
                    <span class="ta-num mr-2 inline-block w-6 text-right text-base-content/50">
                      {row.number}
                    </span>
                    {row.student.full_name}
                    <span
                      :if={done?(row, for(c <- @grid.columns, not c.read_only?, do: c.key))}
                      data-qe-done
                      class="ml-1 text-success"
                      aria-label={gettext("complet")}
                    >
                      ✓
                    </span>
                  </th>
                  <td :for={col <- @grid.columns} class="px-1 py-1 text-center">
                    <input
                      id={"qe-cell-#{row.student.id}-#{col.key}"}
                      type="text"
                      inputmode="decimal"
                      autocomplete="off"
                      data-qe-cell
                      value={Map.get(@typed, {row.student.id, col.key}, row.values[col.key])}
                      disabled={col.read_only?}
                      phx-blur="save"
                      phx-value-key={col.key}
                      phx-value-student={row.student.id}
                      aria-label={"#{row.student.full_name} — #{col.label}"}
                      class={[
                        "input input-sm ta-num w-20 text-center max-sm:w-16",
                        Map.has_key?(@typed, {row.student.id, col.key}) && "input-error"
                      ]}
                    />
                  </td>
                </tr>
              </tbody>
            </table>
          </div>

          <p :if={@grid.closed != []} id="quick-entry-closed" class="text-sm text-base-content/70">
            {gettext("Hors saisie :")}
            <.link
              :for={seq <- @grid.closed}
              navigate={management_path(@grid, seq)}
              class="link ml-1"
            >
              S{seq.number}
            </.link>
            — {gettext("les corrections passent par « Gestion des notes ».")}
          </p>
        </div>
      </section>
    </Layouts.app>
    """
  end

  attr :seq_id, :string, required: true
  attr :text, :string, default: nil
  attr :read_only?, :boolean, required: true

  # Spec 2026-12-14: the séquence's APC competence, as the teacher's marks page writes it.
  defp competence_line(assigns) do
    ~H"""
    <div class="mx-auto mt-1.5 max-w-xs normal-case tracking-normal">
      <p
        :if={@read_only?}
        id={"qe-competence-text-#{@seq_id}"}
        class="truncate text-[0.75rem] font-normal text-base-content/70"
        title={@text}
      >
        {@text || gettext("Aucune compétence")}
      </p>
      <input
        :if={!@read_only?}
        id={"qe-competence-#{@seq_id}"}
        type="text"
        value={@text}
        maxlength="140"
        placeholder={gettext("Compétence à écrire")}
        aria-label={gettext("Compétence évaluée")}
        phx-blur="save_competence"
        phx-keydown="save_competence"
        phx-key="Enter"
        phx-value-seq={@seq_id}
        class={[
          "input input-xs w-full text-[0.75rem] font-normal transition-colors",
          @text in [nil, ""] && "input-warning"
        ]}
      />
    </div>
    """
  end
end
