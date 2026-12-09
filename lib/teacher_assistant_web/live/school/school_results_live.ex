defmodule TeacherAssistantWeb.School.SchoolResultsLive do
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.{Assessment, Organization, ReportCards}
  alias TeacherAssistant.Academics.{PassCounts, Reference, SchoolResults}

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    if ReportCards.can_publish?(scope) do
      year = scope.current_academic_year || Organization.current_academic_year(scope)
      sequences = if year, do: Organization.list_sequences(scope, year), else: []
      terms = if year, do: Organization.list_terms(scope, year), else: []

      {:ok,
       assign(socket,
         page_title: gettext("Résultats de l’établissement"),
         year: year,
         sequences: sequences,
         terms: terms,
         period_options: period_options(sequences, terms),
         period_param: nil,
         report: nil,
         loading?: true,
         error: nil
       )}
    else
      {:ok,
       socket |> put_flash(:error, gettext("Access denied.")) |> push_navigate(to: ~p"/school")}
    end
  end

  def handle_params(_params, _uri, %{assigns: %{sequences: []}} = socket),
    do: {:noreply, assign(socket, loading?: false, report: nil)}

  def handle_params(%{"period" => period}, _uri, socket) do
    if connected?(socket) do
      {:noreply, load_report(socket, period)}
    else
      {:noreply, assign(socket, :period_param, period)}
    end
  end

  def handle_params(_params, _uri, socket) do
    sequence = Assessment.default_sequence(socket.assigns.sequences, Reference.today())
    period = Organization.period_param({:sequence, sequence})

    if connected?(socket) do
      {:noreply, push_patch(socket, to: report_path(period), replace: true)}
    else
      {:noreply, assign(socket, :period_param, period)}
    end
  end

  def handle_event("select_period", %{"period" => ""}, socket), do: {:noreply, socket}

  def handle_event("select_period", %{"period" => period}, socket),
    do: {:noreply, push_patch(socket, to: report_path(period))}

  # A school's report reads every class's marks: it is computed off the page process,
  # the previous figures staying on screen, dimmed, until the new ones arrive.
  def handle_async(:report, {:ok, {:ok, report}}, socket),
    do: {:noreply, assign(socket, report: report, loading?: false, error: nil)}

  def handle_async(:report, {:ok, {:error, :forbidden}}, socket) do
    {:noreply,
     socket |> put_flash(:error, gettext("Access denied.")) |> push_navigate(to: ~p"/school")}
  end

  def handle_async(:report, {:ok, {:error, _}}, socket),
    do:
      {:noreply, assign(socket, report: nil, period_param: nil, loading?: false, error: :period)}

  def handle_async(:report, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, loading?: false, error: :failed)}

  defp report_path(period), do: ~p"/school/results?#{[period: period]}"

  defp load_report(socket, period) do
    %{current_scope: scope, year: year, sequences: sequences, terms: terms} = socket.assigns

    socket
    |> assign(period_param: period, loading?: true, error: nil)
    |> cancel_async(:report)
    |> start_async(:report, fn ->
      SchoolResults.build(scope, year, period, sequences: sequences, terms: terms)
    end)
  end

  defp period_options(sequences, terms) do
    [
      {gettext("Séquences"),
       Enum.map(
         sequences,
         &{gettext("Séquence %{n}", n: &1.number), Organization.period_param({:sequence, &1})}
       )},
      {gettext("Trimestres"),
       Enum.map(
         terms,
         &{gettext("Trimestre %{n}", n: &1.position), Organization.period_param({:trimester, &1})}
       )},
      {gettext("Année"), [{gettext("Année scolaire"), "annee"}]}
    ]
  end

  # With no valid period, a prompt that cannot be chosen stands in the picker.
  defp select_options(options, nil),
    do: [[key: gettext("Choisir une période"), value: "", disabled: true] | options]

  defp select_options(options, _period_param), do: options

  # Séquences are never published: their figures are always live.
  defp publishable?(%{period: {:sequence, _}}), do: false
  defp publishable?(_report), do: true

  defp groups(%{unspecified?: true}), do: PassCounts.groups()
  defp groups(_report), do: [:all, :f, :m]

  defp group_label(:all), do: gettext("Ensemble")
  defp group_label(:f), do: gettext("Filles")
  defp group_label(:m), do: gettext("Garçons")
  defp group_label(:unspecified), do: gettext("Sexe non renseigné")

  defp source_label(:live), do: gettext("Résultats en direct")
  defp source_label(:published), do: gettext("Bulletins publiés")

  defp rate(_counts, false), do: "—"

  defp rate(counts, true) do
    case PassCounts.percent(counts) do
      nil -> "—"
      percent -> gettext("%{rate} %", rate: percent)
    end
  end

  attr :counts, :map, required: true
  attr :complete?, :boolean, default: true
  attr :large?, :boolean, default: false

  # « 72/100 · 72 % » (admis / avec moyenne · taux), then « 120 inscrits ».
  defp metric(assigns) do
    ~H"""
    <span class={[
      "ta-num block tracking-tight",
      if(@large?, do: "text-xl sm:text-3xl", else: "whitespace-nowrap text-base")
    ]}>
      <span class="text-base-content/75">{@counts.passed}/{@counts.with_average}</span>
      <span aria-hidden="true" class="text-base-content/60">·</span>
      <%!-- « 74 % » never splits across lines --%>
      <span class="whitespace-nowrap font-semibold">{rate(@counts, @complete?)}</span>
    </span>
    <span :if={@large?} class="block text-xs leading-5 text-base-content/75">
      {gettext("admis / avec moyenne")}
    </span>
    <span class="ta-num block text-xs text-base-content/75">
      {ngettext("%{count} inscrit", "%{count} inscrits", @counts.enrolled)}
    </span>
    """
  end

  attr :counts, :map, required: true
  attr :groups, :list, required: true
  attr :complete?, :boolean, default: true

  # The groups side by side, for a level or a class card on a phone.
  defp group_grid(assigns) do
    ~H"""
    <dl class="mt-2 grid grid-cols-2 gap-x-4 gap-y-3">
      <div :for={group <- @groups} data-result-group={group} class="min-w-0">
        <dt class="text-xs font-medium text-base-content/75">{group_label(group)}</dt>
        <dd class={if(group == :all, do: "text-primary")}>
          <.metric counts={@counts[group]} complete?={@complete?} />
        </dd>
      </div>
    </dl>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={@current_path}>
      <section class="mx-auto max-w-6xl space-y-5">
        <.page_header title={@page_title} subtitle={@year && @year.name}>
          <:actions :if={@sequences != []}>
            <form
              id="school-results-period"
              phx-change="select_period"
              phx-submit="select_period"
              class="min-w-48"
            >
              <.input
                type="select"
                id="school-results-period-select"
                name="period"
                label={gettext("Période")}
                value={@period_param || ""}
                options={select_options(@period_options, @period_param)}
              />
            </form>
          </:actions>
        </.page_header>

        <div :if={@sequences != []} class="flex flex-wrap items-center gap-2">
          <.link
            :if={@period_param}
            id="school-results-synthesis"
            href={~p"/school/results/synthesis/print?#{[period: @period_param]}"}
            target="_blank"
            class="btn btn-sm btn-primary"
          >
            <.icon name="hero-printer" class="size-4" /> {gettext("Synthèse par section")}
          </.link>
          <.link
            id="school-results-groups"
            navigate={~p"/school/results/groups"}
            class="btn btn-sm btn-ghost"
          >
            <.icon name="hero-squares-2x2" class="size-4" /> {gettext("Regroupements")}
          </.link>
        </div>

        <.loading_panel :if={@loading? and is_nil(@report)} id="school-results-loading" />

        <div :if={@sequences == []} id="school-results-no-calendar">
          <.empty_state
            icon="hero-calendar-days"
            title={gettext("Aucun calendrier scolaire")}
            message={gettext("Configurez les séquences de l’année pour afficher les résultats.")}
          />
        </div>

        <div
          :if={@error == :period}
          id="school-results-invalid-period"
          role="status"
          class="alert alert-warning text-sm"
        >
          <.icon name="hero-exclamation-circle" class="size-5" />
          {gettext("Cette période est indisponible. Choisissez une période de l’année en cours.")}
        </div>

        <div
          :if={@error == :failed}
          id="school-results-failed"
          role="alert"
          class="alert alert-error text-sm"
        >
          <.icon name="hero-exclamation-triangle" class="size-5" />
          {gettext("Le calcul des résultats n’a pas abouti. Choisissez à nouveau la période.")}
        </div>

        <div :if={@report && @report.class_count == 0} id="school-results-no-classes">
          <.empty_state
            icon="hero-academic-cap"
            title={gettext("Aucune classe")}
            message={gettext("Ajoutez des classes à l’année scolaire pour afficher les résultats.")}
          />
        </div>

        <p
          :if={@loading? and @report}
          id="school-results-refreshing"
          role="status"
          class="flex items-center gap-2 text-sm text-base-content/75"
        >
          <span class="loading loading-spinner loading-xs"></span>
          {gettext("Calcul des résultats de la période…")}
        </p>

        <div
          :if={@report && @report.class_count > 0}
          id="school-results-report"
          aria-busy={to_string(@loading?)}
          class={[
            "space-y-5 transition-opacity duration-200",
            @loading? && "pointer-events-none opacity-50"
          ]}
        >
          <section
            id="school-results-total"
            aria-labelledby="school-results-total-heading"
            class="overflow-hidden rounded-box border border-base-300 bg-base-100"
          >
            <div class="flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1 border-b border-base-300 px-4 py-3 sm:px-5">
              <h2 id="school-results-total-heading" class="font-semibold">
                {gettext("Taux de réussite de l’établissement")}
              </h2>
              <p
                :if={publishable?(@report)}
                id="school-results-published"
                class="ta-num text-sm text-base-content/75"
              >
                {gettext("%{published}/%{total} classes avec bulletins publiés",
                  published: @report.published_count,
                  total: @report.class_count
                )}
              </p>
            </div>
            <dl class={[
              "grid grid-cols-2",
              if(@report.unspecified?, do: "sm:grid-cols-4", else: "sm:grid-cols-3")
            ]}>
              <div
                :for={group <- groups(@report)}
                data-result-group={group}
                class={[
                  "min-w-0 border-b border-r border-base-300 p-4 last:border-r-0 sm:border-b-0 sm:p-5",
                  group == :all && !@report.unspecified? &&
                    "col-span-2 max-sm:border-r-0 sm:col-span-1"
                ]}
              >
                <dt class="mb-1 text-sm font-medium text-base-content/75">{group_label(group)}</dt>
                <dd class={if(group == :all, do: "text-primary")}>
                  <.metric
                    counts={@report.school[group]}
                    complete?={@report.unresolved_pupil_count == 0}
                    large?
                  />
                </dd>
              </div>
            </dl>
          </section>

          <p class="text-sm text-base-content/75">
            {gettext(
              "La réussite correspond à une moyenne générale d’au moins 10/20 parmi les élèves avec une moyenne."
            )}
          </p>

          <p
            :if={@report.resolved_duplicate_count > 0}
            id="school-results-transfers"
            class="text-sm text-base-content/75"
          >
            {gettext(
              "Les élèves qui figurent dans plusieurs classes sont rattachés à leur inscription de l’année pour les totaux."
            )}
          </p>

          <div
            :if={@report.unresolved_pupil_count > 0}
            id="school-results-unresolved"
            role="status"
            class="alert alert-warning text-sm"
          >
            <.icon name="hero-exclamation-triangle" class="size-5" />
            <span>
              {ngettext(
                "L’inscription d’un élève figurant dans plusieurs classes reste à vérifier. Les totaux excluent cet élève et les taux concernés sont masqués.",
                "Les inscriptions de %{count} élèves figurant dans plusieurs classes restent à vérifier. Les totaux excluent ces élèves et les taux concernés sont masqués.",
                @report.unresolved_pupil_count
              )}
            </span>
          </div>

          <section aria-labelledby="school-results-class-heading" class="space-y-3">
            <div class="space-y-1">
              <h2 id="school-results-class-heading" class="text-lg font-semibold">
                {gettext("Résultats par niveau et classe")}
              </h2>
              <p class="text-sm text-base-content/75">
                {gettext("Chaque case : admis / avec moyenne · taux de réussite, puis inscrits.")}
              </p>
            </div>

            <div
              class="overflow-x-auto rounded-box border border-base-300 max-sm:hidden"
              role="region"
              aria-labelledby="school-results-class-heading"
              tabindex="0"
            >
              <table id="school-results-table" class="table min-w-[40rem] bg-base-100">
                <thead class="bg-base-200">
                  <tr>
                    <th scope="col">{gettext("Niveau ou classe")}</th>
                    <th :if={publishable?(@report)} scope="col">{gettext("Source")}</th>
                    <th :for={group <- groups(@report)} scope="col">{group_label(group)}</th>
                  </tr>
                </thead>
                <tbody :for={level <- @report.levels}>
                  <tr data-result-level={level.level} class="border-t border-base-300 bg-base-200">
                    <th
                      scope="row"
                      colspan={if(publishable?(@report), do: 2, else: 1)}
                      class="font-semibold"
                    >
                      {level.level}
                    </th>
                    <td :for={group <- groups(@report)} data-result-group={group}>
                      <.metric counts={level.counts[group]} complete?={level.unresolved == 0} />
                    </td>
                  </tr>
                  <tr
                    :for={row <- level.classes}
                    id={"school-result-class-#{row.class.id}"}
                    class="transition-colors hover:bg-base-200"
                  >
                    <th scope="row" class="max-w-48 break-words">
                      <.link
                        navigate={
                          ~p"/school/classes/#{row.class.id}/results?#{[period: @period_param]}"
                        }
                        class="link link-hover font-medium text-primary"
                      >
                        {row.class.label}
                      </.link>
                    </th>
                    <td :if={publishable?(@report)}>
                      <span class={[
                        "badge badge-sm whitespace-nowrap",
                        if(row.source == :published, do: "badge-success", else: "badge-ghost")
                      ]}>
                        {source_label(row.source)}
                      </span>
                    </td>
                    <td :for={group <- groups(@report)} data-result-group={group}>
                      <.metric counts={row.counts[group]} />
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>

            <div id="school-results-cards" class="space-y-3 sm:hidden">
              <section
                :for={level <- @report.levels}
                data-result-level={level.level}
                class="overflow-hidden rounded-box border border-base-300 bg-base-100"
              >
                <div class="border-b border-base-300 bg-base-200 px-4 py-3">
                  <h3 class="font-semibold break-words">{level.level}</h3>
                  <.group_grid
                    counts={level.counts}
                    groups={groups(@report)}
                    complete?={level.unresolved == 0}
                  />
                </div>
                <ul class="divide-y divide-base-300">
                  <li
                    :for={row <- level.classes}
                    id={"school-result-card-#{row.class.id}"}
                    class="px-4 py-3"
                  >
                    <div class="flex items-start justify-between gap-2">
                      <.link
                        navigate={
                          ~p"/school/classes/#{row.class.id}/results?#{[period: @period_param]}"
                        }
                        class="link link-hover min-w-0 break-words font-medium text-primary"
                      >
                        {row.class.label}
                      </.link>
                      <span
                        :if={publishable?(@report)}
                        class={[
                          "badge badge-sm shrink-0 whitespace-nowrap",
                          if(row.source == :published, do: "badge-success", else: "badge-ghost")
                        ]}
                      >
                        {source_label(row.source)}
                      </span>
                    </div>
                    <.group_grid counts={row.counts} groups={groups(@report)} />
                  </li>
                </ul>
              </section>
            </div>
          </section>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
