defmodule TeacherAssistant.Academics.SequenceEntryOpeningTest do
  # The mark-entry opening date must fall between the séquence's start and its
  # effective deadline (explicit, else end + the school's grace days) for every
  # caller, not only the calendar editor.
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{Accounts, Assessment, MarksFixtures}

  setup do
    MarksFixtures.marks_world()
  end

  defp update(seq, attrs, scope) do
    seq
    |> Ash.Changeset.for_update(:update, attrs, scope: scope)
    |> Ash.update()
  end

  defp set_grace_days!(head, days) do
    {:ok, profile} = Accounts.fetch_school_profile(head)
    {:ok, _} = Accounts.update_school_profile(profile, %{entry_grace_days: days}, scope: head)
  end

  test "the update action refuses an opening date after end + the school's grace days",
       %{head: head, seq: seq} do
    set_grace_days!(head, 2)

    assert {:error, %Ash.Error.Invalid{} = error} =
             update(seq, %{entry_opening_date: Date.add(seq.end_date, 3)}, head)

    assert Enum.any?(error.errors, &(&1.field == :entry_opening_date))

    # The effective deadline day itself is allowed.
    assert {:ok, %{entry_opening_date: opening}} =
             update(seq, %{entry_opening_date: Date.add(seq.end_date, 2)}, head)

    assert opening == Date.add(seq.end_date, 2)
  end

  test "an explicit deadline bounds the opening date instead of the grace days",
       %{head: head, seq: seq} do
    deadline = Date.add(seq.end_date, 10)

    assert {:ok, _} =
             update(
               seq,
               %{entry_deadline: deadline, entry_opening_date: deadline},
               head
             )

    assert {:error, _} = update(seq, %{entry_opening_date: Date.add(deadline, 1)}, head)
  end

  test "moving the end date refuses to leave the opening date after the new deadline",
       %{head: head, seq: seq} do
    {:ok, seq} = update(seq, %{entry_opening_date: Date.add(seq.end_date, 5)}, head)

    assert {:error, error} = update(seq, %{end_date: Date.add(seq.end_date, -1)}, head)
    assert Enum.any?(error.errors, &(&1.field == :entry_opening_date))
  end

  test "changing the grace days refuses to leave an opening date after its deadline",
       %{head: head, seq: seq} do
    {:ok, seq} = update(seq, %{entry_opening_date: Date.add(seq.end_date, 4)}, head)

    assert {:error, %Ash.Error.Invalid{} = error} =
             Assessment.update_entry_settings(head, %{
               "default_max_score" => "20",
               "entry_grace_days" => "3"
             })

    assert [%{field: :entry_grace_days, message: message}] = error.errors
    assert message =~ "séquence #{seq.number} avant son ouverture"
    assert {:ok, %{entry_grace_days: 5}} = Accounts.fetch_school_profile(head)

    # Four days still covers it; an explicit deadline frees the séquence entirely.
    assert {:ok, _} =
             Assessment.update_entry_settings(head, %{
               "default_max_score" => "20",
               "entry_grace_days" => "4"
             })

    {:ok, _} = update(seq, %{entry_deadline: Date.add(seq.end_date, 6)}, head)

    assert {:ok, _} =
             Assessment.update_entry_settings(head, %{
               "default_max_score" => "20",
               "entry_grace_days" => "0"
             })
  end
end
