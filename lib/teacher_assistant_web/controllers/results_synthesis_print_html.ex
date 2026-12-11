defmodule TeacherAssistantWeb.ResultsSynthesisPrintHTML do
  use TeacherAssistantWeb, :html

  import TeacherAssistantWeb.OfficialHeaderComponents, only: [official_header: 1]

  embed_templates "results_synthesis_print_html/*"

  defp period_label({:sequence, s}), do: gettext("Séquence %{n}", n: s.number)
  defp period_label({:trimester, t}), do: gettext("Trimestre %{n}", n: t.position)
  defp period_label({:annual, _}), do: gettext("Année")

  # The printed pages: one per section, then the whole-school recap (when there is one).
  defp pages(sheets, recap) do
    sections =
      sheets
      |> Enum.with_index()
      |> Enum.map(fn {sheet, i} ->
        %{
          id: "synthesis-sheet-#{i}",
          conclusion_id: "synthesis-conclusion-#{i}",
          template: sheet.template,
          first_column: gettext("Classe"),
          title: "#{gettext("Synthèse statistique des taux de réussite")} — #{sheet.name}",
          rows: rows(sheet)
        }
      end)

    sections ++ recap_page(recap)
  end

  defp recap_page(nil), do: []

  defp recap_page(recap) do
    [
      %{
        id: "synthesis-recap",
        conclusion_id: "synthesis-conclusion-recap",
        template: recap.template,
        first_column: gettext("Section"),
        title: gettext("Récapitulatif — Synthèse des taux de réussite"),
        rows: Enum.map(recap.lines, &{"total", &1}) ++ [{"grand", recap.total}]
      }
    ]
  end

  # Every line of a sheet as `{row class, row}`: classes, group totals, the section total.
  defp rows(sheet) do
    Enum.map(sheet.lines, fn
      {:class, row} -> {nil, row}
      {:total, _group, row} -> {"total", row}
    end) ++ [{"grand", sheet.total}]
  end

  defp date(%Date{} = d), do: Calendar.strftime(d, "%d/%m/%Y")

  # « 12,50 » — French decimals, two places; a dash when there is none.
  defp avg(nil), do: "—"

  defp avg(%Decimal{} = d),
    do: d |> Decimal.round(2) |> Decimal.to_string(:normal) |> String.replace(".", ",")

  defp rate(nil), do: "—"
  defp rate(percent), do: "#{percent} %"

  defp passed(%{with_average: 0}), do: "—"
  defp passed(%{passed: passed}), do: passed

  defp name(nil), do: "—"
  defp name(%{names: names}), do: Enum.join(names, ", ")

  defp mark(nil), do: "—"
  defp mark(%{average: average}), do: avg(average)
end
