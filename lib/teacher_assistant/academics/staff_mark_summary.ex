defmodule TeacherAssistant.Academics.StaffMarkSummary do
  @moduledoc """
  The display summary of a staff grading change, read defensively: the same shape
  from a fresh preview (atom keys) and from a stored `details` map (jsonb, string
  keys), with a default for every missing or renamed key, so an old history page
  never crashes.
  """

  alias TeacherAssistant.Academics.MarkStatus

  @counts [:graded, :absent, :excused]

  def from(nil), do: from(%{})

  def from(details) when is_map(details) do
    %{
      label: string(details, :label) || "—",
      subject: string(details, :subject) || "—",
      teacher_name: string(details, :teacher_name) || "—",
      class_labels: strings(details, :class_labels),
      source: integer(details, :source),
      destination: integer(details, :destination),
      term: integer(details, :term),
      destination_term: integer(details, :destination_term),
      given_on: date(details, :given_on),
      max_score: string(details, :max_score),
      counts: counts(fetch(details, :counts)),
      counts_after: if(fetch(details, :counts_after), do: counts(fetch(details, :counts_after))),
      delta: details |> list(:delta) |> Enum.map(&delta_row/1),
      impact: details |> list(:impact) |> Enum.map(&impact_row/1),
      published: details |> list(:published) |> Enum.map(&publication/1),
      approval_required?: fetch(details, :approval_required?) == true,
      requester_name: string(details, :requester_name),
      applier_name: string(details, :applier_name),
      decider_name: string(details, :decider_name),
      reversal?: fetch(details, :reversal?) == true
    }
  end

  def from(_), do: from(%{})

  @doc "A summary as a jsonb-safe map, for storing."
  def to_store(details) when is_map(details) do
    summary = from(details)

    %{
      summary
      | given_on: summary.given_on && Date.to_iso8601(summary.given_on),
        delta: Enum.map(summary.delta, &store_row/1)
    }
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
  end

  defp store_row(row), do: %{row | before: store_mark(row.before), after: store_mark(row.after)}

  defp store_mark(nil), do: nil

  defp store_mark(%{status: status, score: score}),
    do: %{"status" => status && Atom.to_string(status), "score" => score && to_string(score)}

  defp delta_row(row) when is_map(row) do
    %{
      assessment_id: string(row, :assessment_id),
      student_id: string(row, :student_id),
      name: string(row, :name) || "—",
      class: string(row, :class) || "",
      before: mark(fetch(row, :before)),
      after: mark(fetch(row, :after))
    }
  end

  defp delta_row(_), do: delta_row(%{})

  defp impact_row(row) when is_map(row) do
    %{
      class: string(row, :class) || "—",
      graded: integer(row, :graded) || 0,
      absences: integer(row, :absences) || 0
    }
  end

  defp impact_row(_), do: impact_row(%{})

  defp publication(row) when is_map(row) do
    %{
      id: string(row, :id),
      class: string(row, :class) || "—",
      class_id: string(row, :class_id),
      period: string(row, :period),
      term: integer(row, :term)
    }
  end

  defp publication(_), do: publication(%{})

  defp mark(value) when is_map(value) do
    case status(fetch(value, :status)) do
      nil -> nil
      status -> %{status: status, score: decimal(fetch(value, :score))}
    end
  end

  defp mark(_), do: nil

  defp status(value) when is_atom(value) and not is_nil(value),
    do: if(value in MarkStatus.values(), do: value)

  defp status(value) when is_binary(value) do
    case MarkStatus.match(value) do
      {:ok, status} -> status
      _ -> nil
    end
  end

  defp status(_), do: nil

  defp decimal(%Decimal{} = value), do: value

  defp decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> decimal
      _ -> nil
    end
  end

  defp decimal(value) when is_integer(value), do: Decimal.new(value)
  defp decimal(_), do: nil

  defp counts(value) when is_map(value),
    do: Map.new(@counts, &{&1, max(integer(value, &1) || 0, 0)})

  defp counts(_), do: Map.new(@counts, &{&1, 0})

  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  defp string(map, key) do
    case fetch(map, key) do
      value when is_binary(value) and value != "" -> value
      %Decimal{} = value -> Decimal.to_string(value, :normal)
      value when is_integer(value) -> Integer.to_string(value)
      _ -> nil
    end
  end

  defp strings(map, key), do: map |> list(key) |> Enum.filter(&is_binary/1)

  defp list(map, key) do
    case fetch(map, key) do
      value when is_list(value) -> value
      _ -> []
    end
  end

  defp integer(map, key) do
    case fetch(map, key) do
      value when is_integer(value) ->
        value

      value when is_binary(value) ->
        case Integer.parse(value) do
          {n, ""} -> n
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp date(map, key) do
    case fetch(map, key) do
      %Date{} = date ->
        date

      value when is_binary(value) ->
        case Date.from_iso8601(value) do
          {:ok, date} -> date
          _ -> nil
        end

      _ ->
        nil
    end
  end
end
