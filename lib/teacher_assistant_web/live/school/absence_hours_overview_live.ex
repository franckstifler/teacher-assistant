defmodule TeacherAssistantWeb.School.AbsenceHoursOverviewLive do
  @moduledoc """
  Spec 2026-12-14 « Heures d'absence »: for a séquence, every class's typed bulletin
  absence hours, done or still to type, each class opening its typing screen
  (`School.AbsenceHoursLive`). A class typed per trimester shows the séquence's
  trimester; a roll-call class has nothing to type. Conduct managers only.
  """
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.{Attendance, Discipline, Organization}
  alias TeacherAssistant.Academics.{EntryProgress, Reference}

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    year = scope.current_academic_year

    if year && Discipline.can_manage_conduct?(scope) do
      terms = Organization.list_terms(scope, year)

      {:ok,
       assign(socket,
         page_title: gettext("Heures d'absence"),
         sequences: Organization.list_sequences(scope, year),
         term_positions: Map.new(terms, &{&1.id, &1.position})
       )}
    else
      {:ok,
       socket |> put_flash(:error, gettext("Access denied.")) |> push_navigate(to: ~p"/school")}
    end
  end

  def handle_params(params, _uri, socket) do
    %{sequences: sequences, current_scope: scope} = socket.assigns

    seq =
      Enum.find(sequences, &(&1.id == params["seq"])) ||
        EntryProgress.default_sequence(sequences, Reference.today())

    rows = if seq, do: Attendance.typed_absence_overview(scope, seq), else: []
    typed = Enum.reject(rows, &(&1.source == :roll_call))

    {:noreply,
     assign(socket,
       seq: seq,
       levels: Enum.chunk_by(rows, & &1.class_group.level),
       done: Enum.count(typed, &(&1.missing == 0)),
       typed_count: length(typed)
     )}
  end

  def handle_event("pick", %{"seq" => id}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/school/absence-hours?seq=#{id}")}

  defp seq_options(sequences, positions) do
    for s <- sequences do
      {gettext("Séquence %{n} (Trimestre %{t})", n: s.number, t: positions[s.term_id]), s.id}
    end
  end

  defp class_path(%{class_group: cg, period: period}, seq),
    do:
      ~p"/school/classes/#{cg.id}/absence-hours?period=#{Organization.period_param(period)}&from=#{seq.id}"

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section id="absence-hours-overview" class="flex flex-col gap-4">
        <.page_header
          eyebrow={gettext("Vie scolaire")}
          title={gettext("Heures d'absence")}
          subtitle={gettext("Heures d'absence au bulletin, classe par classe.")}
        />

        <div :if={@seq == nil} id="overview-no-sequences">
          <.empty_state icon="hero-calendar-days" title={gettext("Aucune séquence")} />
        </div>

        <div :if={@seq} class="flex flex-wrap items-end justify-between gap-3">
          <form id="overview-seq-form" phx-change="pick" class="w-full sm:max-w-xs">
            <.input
              type="select"
              id="overview-seq-select"
              name="seq"
              label={gettext("Période")}
              value={@seq.id}
              options={seq_options(@sequences, @term_positions)}
            />
          </form>
          <p id="overview-done" class="text-sm text-base-content/70">
            <span class="font-semibold tabular-nums text-base-content">
              {@done} / {@typed_count}
            </span>
            {ngettext("classe faite", "classes faites", @done)}
          </p>
        </div>

        <div :for={level <- @levels} :if={@seq} class="space-y-2">
          <h2 class="text-xs font-semibold uppercase tracking-wide text-base-content/60">
            {hd(level).class_group.level}
          </h2>
          <ul class="grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
            <li :for={row <- level} id={"overview-row-#{row.class_group.id}"}>
              <.link
                :if={row.period}
                navigate={class_path(row, @seq)}
                class="flex items-center justify-between gap-3 rounded-[0.6rem] border border-base-300 bg-base-100 px-4 py-3 transition-colors hover:border-primary/50 hover:bg-base-200/50"
              >
                <span class="min-w-0">
                  <span class="block truncate text-sm font-medium">{row.class_group.label}</span>
                  <span
                    :if={row.source == :typed_per_term}
                    class="block text-xs text-base-content/60"
                  >
                    {gettext("Trimestre %{n}", n: elem(row.period, 1).position)}
                  </span>
                </span>
                <span
                  :if={row.missing == 0}
                  class="badge badge-success badge-soft shrink-0 gap-1"
                >
                  ✓ <span class="sr-only">{gettext("fait")}</span>
                </span>
                <span
                  :if={row.missing > 0}
                  class="badge badge-warning badge-soft shrink-0 tabular-nums"
                >
                  {row.total - row.missing} / {row.total}
                </span>
              </.link>
              <div
                :if={row.period == nil}
                class="flex items-center justify-between gap-3 rounded-[0.6rem] border border-dashed border-base-300 px-4 py-3 text-base-content/50"
              >
                <span class="truncate text-sm">{row.class_group.label}</span>
                <span class="text-xs">{gettext("appel")}</span>
              </div>
            </li>
          </ul>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
