defmodule TeacherAssistantWeb.MarksBacklogPrintHTML do
  use TeacherAssistantWeb, :html

  import TeacherAssistantWeb.OfficialHeaderComponents, only: [official_header: 1]

  alias TeacherAssistant.Accounts.User
  alias TeacherAssistant.Academics.MarksBacklog

  embed_templates "marks_backlog_print_html/*"

  defp date(nil), do: "—"
  defp date(%Date{} = d), do: Calendar.strftime(d, "%d/%m/%Y")

  defp max_score(nil), do: ""
  defp max_score(%Decimal{} = d), do: "/" <> (d |> Decimal.normalize() |> Decimal.to_string(:normal))
end
