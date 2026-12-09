defmodule TeacherAssistantWeb.MarksBacklogPrintHTML do
  use TeacherAssistantWeb, :html

  import TeacherAssistantWeb.OfficialHeaderComponents, only: [official_header: 1]

  alias TeacherAssistant.Accounts.User
  alias TeacherAssistant.Academics.MarksBacklog

  embed_templates "marks_backlog_print_html/*"

  defp date(nil), do: "—"
  defp date(%Date{} = d), do: Calendar.strftime(d, "%d/%m/%Y")

  # « 3 notes manquantes · 1 cours sans évaluation », zero parts left out.
  defp totals(backlog) do
    [
      backlog.missing > 0 &&
        ngettext("%{count} note manquante", "%{count} notes manquantes", backlog.missing),
      backlog.no_assessment > 0 &&
        ngettext(
          "%{count} cours sans évaluation",
          "%{count} cours sans évaluation",
          backlog.no_assessment
        ),
      backlog.competences > 0 &&
        ngettext(
          "%{count} compétence à renseigner",
          "%{count} compétences à renseigner",
          backlog.competences
        )
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp max_score(nil), do: ""

  defp max_score(%Decimal{} = d),
    do: "/" <> (d |> Decimal.normalize() |> Decimal.to_string(:normal))
end
