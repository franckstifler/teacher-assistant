defmodule TeacherAssistant.Academics.SequenceNotStartedTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.Assessment
  alias TeacherAssistant.Academics.{Lock, Reference}
  alias TeacherAssistant.{MarksFixtures, Organization}

  setup do
    world = MarksFixtures.marks_world()
    [_first, second | _] = Organization.list_sequences(world.head, world.year)
    Map.put(world, :next_seq, second)
  end

  # The world's séquence (and its « Devoir 1 ») now starts tomorrow.
  defp postpone!(%{head: head, seq: seq}) do
    {:ok, seq} =
      seq
      |> Ash.Changeset.for_update(:update, %{start_date: Date.add(Reference.today(), 1)},
        scope: head
      )
      |> Ash.update()

    seq
  end

  test "a séquence not started yet takes no assessment", %{t: t, tc: tc, next_seq: next} do
    assert Lock.not_started?(next)
    assert {:error, _} = Assessment.create_assessment(t, tc, next, %{label: "Devoir 1"})
  end

  test "a séquence not started yet takes no mark", %{t: t, a: a, s1: s1} = world do
    postpone!(world)

    assert {:error, _} =
             Assessment.upsert_marks(t, a, [%{student_id: s1.id, score: Decimal.new(12)}])

    assert Assessment.list_marks(t, a) == []
  end

  test "a started séquence can delay and reopen mark entry",
       %{t: t, tc: tc, a: a, s1: s1} = world do
    today = Reference.today()

    seq =
      world.seq
      |> Ash.Changeset.for_update(:update, %{entry_opening_date: Date.add(today, 1)},
        scope: world.head
      )
      |> Ash.update!()

    refute Lock.not_started?(seq)
    assert Lock.sequence_state(seq.id, t) == :not_open
    assert {:error, _} = Assessment.create_assessment(t, tc, seq, %{label: "Devoir retardé"})

    assert {:error, _} =
             Assessment.upsert_marks(t, a, [%{student_id: s1.id, score: Decimal.new(12)}])

    seq
    |> Ash.Changeset.for_update(:update, %{entry_opening_date: today}, scope: world.head)
    |> Ash.update!()

    assert Lock.sequence_state(seq.id, t) == :open
    assert :ok = Assessment.upsert_marks(t, a, [%{student_id: s1.id, score: Decimal.new(12)}])
  end

  test "an opening date set on a running séquence leaves its evaluations editable",
       %{t: t, a: a} = world do
    world.seq
    |> Ash.Changeset.for_update(:update, %{entry_opening_date: Date.add(Reference.today(), 1)},
      scope: world.head
    )
    |> Ash.update!()

    assert :ok = Assessment.update_assessments(t, [a], %{label: "Devoir 1 bis"})
    renamed = Ash.get!(TeacherAssistant.Academics.Assessment, a.id, scope: t)
    assert renamed.label == "Devoir 1 bis"
    assert :ok = Assessment.delete_assessments(t, [renamed])
  end

  test "an assessment made early can still be deleted", %{t: t, a: a} = world do
    postpone!(world)
    assert :ok = Assessment.delete_assessments(t, [a])
  end
end
