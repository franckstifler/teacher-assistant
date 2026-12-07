defmodule TeacherAssistant.Academics.EntryWindowClockTest do
  # Moves the school clock: not async, so no other module sees it. Mark entry opens
  # and closes on Cameroon dates (WAT, UTC+1): late evening UTC is already the next
  # school day.
  use TeacherAssistant.DataCase, async: false

  alias TeacherAssistant.{Assessment, MarksFixtures}
  alias TeacherAssistant.Academics.Lock

  setup do
    original = Application.get_env(:teacher_assistant, :school_clock_now)
    on_exit(fn -> Application.put_env(:teacher_assistant, :school_clock_now, original) end)
    MarksFixtures.marks_world()
  end

  defp at!(utc), do: Application.put_env(:teacher_assistant, :school_clock_now, utc)

  defp utc(%Date{} = date, time), do: DateTime.new!(date, time, "Etc/UTC")

  defp update!(seq, attrs, scope) do
    seq |> Ash.Changeset.for_update(:update, attrs, scope: scope) |> Ash.update!()
  end

  defp write(%{t: t, a: a, s1: s1}, score),
    do: Assessment.upsert_marks(t, a, [%{student_id: s1.id, score: Decimal.new(score)}])

  test "entry opens at midnight Cameroon time, 23:00 UTC the evening before", world do
    opening = Date.add(world.seq.start_date, 2)
    seq = update!(world.seq, %{entry_opening_date: opening}, world.head)
    eve = Date.add(opening, -1)

    at!(utc(eve, ~T[22:59:00]))
    assert Lock.sequence_state(seq.id, world.t) == :not_open
    assert {:error, _} = write(world, 11)

    at!(utc(eve, ~T[23:00:00]))
    assert Lock.sequence_state(seq.id, world.t) == :open
    assert :ok = write(world, 12)
  end

  test "the deadline day stays open until midnight Cameroon time", world do
    deadline = Date.add(world.seq.end_date, 1)
    seq = update!(world.seq, %{entry_deadline: deadline}, world.head)

    at!(utc(deadline, ~T[22:59:00]))
    assert Lock.sequence_state(seq.id, world.t) == :open
    assert :ok = write(world, 13)

    at!(utc(deadline, ~T[23:00:00]))
    assert Lock.sequence_state(seq.id, world.t) == :locked
    assert {:error, _} = write(world, 14)
  end
end
