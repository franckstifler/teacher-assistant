defmodule TeacherAssistantWeb.School.SchoolResultsLive do
  use TeacherAssistantWeb, :live_view

  alias TeacherAssistant.{Assessment, Organization, ReportCards}
  alias TeacherAssistant.Academics.{Reference, SchoolResults}

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    if ReportCards.can_publish?(scope) do
      year = Organization.current_academic_year(scope)
      sequences = if year, do: Organization.list_sequences(scope, year), else: []
      terms = if year, do: Organization.list_terms(scope, year), else: []

      {:ok,
       assign(socket,
         page_title: gettext("Résultats de l’établissement"),
         year: year,
         sequences: sequences,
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

  def handle_event("select_period", %{"period" => period}, socket),
    do: {:noreply, push_patch(socket, to: report_path(period))}

  defp report_path(period), do: ~p"/school/results?#{[period: period]}"

  defp load_report(socket, period) do
    %{current_scope: scope, year: year} = socket.assigns

    case SchoolResults.build(scope, year, period) do
      {:ok, report} ->
        assign(socket, report: report, period_param: period, loading?: false, error: nil)

      {:error, :forbidden} ->
        socket |> put_flash(:error, gettext("Access denied.")) |> push_navigate(to: ~p"/school")

      {:error, _} ->
        assign(socket, report: nil, period_param: nil, loading?: false, error: :period)
    end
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

  defp groups(%{unspecified?: true}), do: [:all, :f, :m, :unspecified]
  defp groups(_report), do: [:all, :f, :m]

  defp group_label(:all), do: gettext("Ensemble")
  defp group_label(:f), do: gettext("Filles")
  defp group_label(:m), do: gettext("Garçons")
  defp group_label(:unspecified), do: gettext("Sexe non renseigné")

  defp source_label(:live), do: gettext("Résultats en direct")
  defp source_label(:published), do: gettext("Bulletins publiés")

  attr :counts, :map, required: true
  attr :complete?, :boolean, default: true
  attr :large?, :boolean, default: false

  defp metric(assigns) do
    ~H"""
    <span class={[
      "ta-num block font-semibold tracking-tight",
      if(@large?, do: "text-3xl", else: "text-lg")
    ]}>
      {rate(@counts, @complete?)}
    </span>
    <span class="ta-num block text-xs leading-5 text-base-content/75">
      {gettext("%{passed} reçus / %{graded} avec moyenne",
        passed: @counts.passed,
        graded: @counts.with_average
      )}
    </span>
    <span class="ta-num block text-xs text-base-content/65">
      {gettext("%{count} inscrits", count: @counts.enrolled)}
    </span>
    """
  end

  defp rate(_counts, false), do: "—"
  defp rate(%{with_average: 0}, _complete?), do: "—"

  defp rate(%{passed: passed, with_average: graded}, true),
    do: gettext("%{rate} %", rate: round(passed / graded * 100))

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
                value={@period_param}
                options={@period_options}
                prompt={gettext("Choisir une période")}
              />
            </form>
          </:actions>
        </.page_header>

        <.loading_panel :if={@loading?} id="school-results-loading" />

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

        <div :if={@report && @report.class_count == 0} id="school-results-no-classes">
          <.empty_state
            icon="hero-academic-cap"
            title={gettext("Aucune classe")}
            message={gettext("Ajoutez des classes à l’année scolaire pour afficher les résultats.")}
          />
        </div>

        <div :if={@report && @report.class_count > 0} class="space-y-5">
          <section
            id="school-results-total"
            aria-labelledby="school-results-total-heading"
            class="overflow-hidden rounded-box border border-base-300 bg-base-100"
          >
            <div class="flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1 border-b border-base-300 px-4 py-3 sm:px-5">
              <h2 id="school-results-total-heading" class="font-semibold">
                {gettext("Taux de réussite de l’établissement")}
              </h2>
              <p class="ta-num text-sm text-base-content/75">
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
                  "border-b border-r border-base-300 p-4 last:border-r-0 sm:border-b-0 sm:p-5",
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
            <h2 id="school-results-class-heading" class="text-lg font-semibold">
              {gettext("Résultats par niveau et classe")}
            </h2>
            <div
              class="overflow-x-auto rounded-box border border-base-300"
              role="region"
              aria-labelledby="school-results-class-heading"
              tabindex="0"
            >
              <table id="school-results-table" class="table min-w-[42rem] bg-base-100">
                <thead class="bg-base-200/70">
                  <tr>
                    <th scope="col">{gettext("Niveau ou classe")}</th>
                    <th scope="col">{gettext("Source")}</th>
                    <th :for={group <- groups(@report)} scope="col">{group_label(group)}</th>
                  </tr>
                </thead>
                <tbody :for={level <- @report.levels}>
                  <tr data-result-level={level.level} class="border-t border-base-300 bg-base-200/50">
                    <th scope="row" colspan="2" class="font-semibold">{level.level}</th>
                    <td :for={group <- groups(@report)} data-result-group={group}>
                      <.metric counts={level.counts[group]} complete?={level.unresolved == 0} />
                    </td>
                  </tr>
                  <tr
                    :for={row <- level.classes}
                    id={"school-result-class-#{row.class.id}"}
                    class="transition-colors hover:bg-base-200/50"
                  >
                    <th scope="row">
                      <.link
                        navigate={
                          ~p"/school/classes/#{row.class.id}/results?#{[period: @period_param]}"
                        }
                        class="link link-hover font-medium text-primary"
                      >
                        {row.class.label}
                      </.link>
                    </th>
                    <td>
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
          </section>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
