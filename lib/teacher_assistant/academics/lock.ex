defmodule TeacherAssistant.Academics.Lock do
  @moduledoc """
  Marks lock the day after their séquence's grade-entry deadline, in Cameroon time
  (spec D3b). The deadline day itself is still open. Before its start date a séquence
  is not started. A school can delay entry after the calendar start.
  """
  alias TeacherAssistant.Academics.Reference

  def locked?(%{grade_entry_deadline: %Date{} = deadline}, %Date{} = today \\ Reference.today()),
    do: Date.after?(today, deadline)

  def not_started?(%{start_date: %Date{} = start}, %Date{} = today \\ Reference.today()),
    do: Date.before?(today, start)

  def entry_opens_on(%{start_date: start} = seq), do: Map.get(seq, :entry_opening_date) || start

  def entry_not_open?(seq, today \\ Reference.today()),
    do: Date.before?(today, entry_opens_on(seq))

  def entry_open?(seq, today \\ Reference.today()),
    do: not entry_not_open?(seq, today) and not locked?(seq, today)

  @doc "The séquence of `sequence_id`, with its deadline, read in the scope of `context`."
  def fetch_sequence(sequence_id, context) do
    Ash.get(TeacherAssistant.Academics.Sequence, sequence_id,
      scope: context,
      load: [:grade_entry_deadline]
    )
  end

  @doc """
  Whether writes to `sequence_id` are `:open`, `:locked`, `:not_started` or `:not_open`, read in the
  scope of `context`.
  `:missing` when there is no such séquence (the write reports its own FK error). Any other
  read error is returned as is, so that callers refuse the write instead of failing open.
  """
  def sequence_state(nil, _context), do: :missing

  def sequence_state(sequence_id, context) do
    case Ash.get(TeacherAssistant.Academics.Sequence, sequence_id,
           scope: context,
           load: [:grade_entry_deadline],
           not_found_error?: false
         ) do
      {:ok, nil} -> :missing
      {:ok, seq} -> state(seq)
      {:error, error} -> {:error, error}
    end
  end

  defp state(seq) do
    today = Reference.today()

    cond do
      locked?(seq, today) -> :locked
      not_started?(seq, today) -> :not_started
      entry_not_open?(seq, today) -> :not_open
      true -> :open
    end
  end
end
