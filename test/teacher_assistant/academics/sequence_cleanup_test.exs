defmodule TeacherAssistant.Academics.SequenceCleanupTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{Assessment, Curriculum, Enrollment, MarksFixtures, Notifications}
  alias TeacherAssistant.Academics.{SequenceCleanup, StaffMarks}

  # 4e A and 4e B share one course (`c.tc` and `context`); `c.a` (« Devoir 1 ») is in
  # séquence 1 of that course. Every séquence has started, so each can take a move.
  setup do
    c = MarksFixtures.marks_world()
    [q1, q2, q3 | _] = MarksFixtures.start_sequences!(c.head, c.year)

    {:ok, other} =
      Enrollment.create_class_group(c.head, c.year, %{label: "4e B", level: c.cg.level})

    {:ok, context} =
      Curriculum.assign_teacher(c.head, other, c.t.current_user, %{subject: c.tc.subject})

    {:ok, course} = Curriculum.combine_course(c.head, [c.tc, context])

    {:ok, history} =
      Curriculum.assign_teacher(c.head, c.cg, c.t.current_user, %{subject: "Histoire"})

    {:ok,
     Map.merge(c, %{q1: q1, q2: q2, q3: q3, course: course, context: context, history: history})}
  end

  defp labels(c, tc, seq),
    do: c.head |> Assessment.list_assessments(tc, seq) |> Enum.map(& &1.label)

  test "archives every evaluation of a séquence once, keeps its marks, and leaves the others",
       c do
    {:ok, members} =
      Assessment.create_combined_assessment(c.head, c.course, c.q3, %{label: "Devoir 1"})

    shared = Enum.find(members, &(&1.teaching_context_id == c.tc.id))

    :ok =
      Assessment.upsert_marks(c.head, shared, [%{student_id: c.s1.id, score: Decimal.new(12)}])

    {:ok, _} = Assessment.create_assessment(c.head, c.history, c.q3, %{label: "Devoir 1"})
    {:ok, _} = Assessment.create_assessment(c.head, c.history, c.q3, %{label: "Devoir 1"})

    results = SequenceCleanup.archive_sequence(c.head, 3, "Séquence 3 saisie par erreur")

    # The combined evaluation once (both classes), each solo one on its own.
    assert Enum.map(results, &elem(&1, 0)) == [:applied, :applied, :applied]
    assert labels(c, c.tc, c.q3) == []
    assert labels(c, c.context, c.q3) == []
    assert labels(c, c.history, c.q3) == []
    assert labels(c, c.tc, c.q1) == ["Devoir 1"]
    assert [%{score: score}] = Assessment.list_marks(c.head, shared)
    assert Decimal.equal?(score, 12)
    assert Enum.any?(Notifications.bell(c.t).latest, &(&1.kind == :staff_mark_change))

    # In the history, and undone there.
    {:ok, [archived | _]} = StaffMarks.history(c.head)
    assert {:ok, restore} = StaffMarks.reverse_preview(c.head, archived.id)
    assert {:ok, _} = StaffMarks.submit(c.head, restore, "Évaluation nécessaire")

    assert SequenceCleanup.archive_sequence(c.head, 3, "Encore") |> length() == 1
  end

  test "an evaluation named after another séquence goes there only when it has none of the course",
       c do
    {:ok, misfiled} =
      Assessment.create_assessment(c.head, c.history, c.q2, %{label: "Séquence 1"})

    {:ok, _} = Assessment.create_assessment(c.head, c.history, c.q2, %{label: "Séquence 2"})
    :ok = Assessment.upsert_marks(c.head, misfiled, [%{student_id: c.s2.id, status: :absent}])

    # The shared course already has « Devoir 1 » in séquence 1: its « Séquence 1 » stays.
    {:ok, _} =
      Assessment.create_combined_assessment(c.head, c.course, c.q2, %{label: "Seq 1"})

    assert [{:applied, description}] = SequenceCleanup.move_named(c.head, "Mauvaise séquence")
    assert description =~ "Séq. 2 « Séquence 1 »"
    assert labels(c, c.history, c.q1) == ["Séquence 1"]
    assert labels(c, c.history, c.q2) == ["Séquence 2"]
    assert Enum.sort(labels(c, c.tc, c.q2)) == ["Seq 1"]
    assert [%{status: :absent}] = Assessment.list_marks(c.head, misfiled)

    assert SequenceCleanup.move_named(c.head, "Encore") == []
  end

  test "moves one evaluation with its combined classes, and names one it cannot find", c do
    {:ok, [left, right]} =
      Assessment.create_combined_assessment(c.head, c.course, c.q2, %{label: "Devoir 2"})

    assert [{:applied, _}] = SequenceCleanup.move(c.head, left.id, 3, "Mauvaise séquence")
    assert labels(c, c.tc, c.q3) == ["Devoir 2"]
    assert labels(c, c.context, c.q3) == ["Devoir 2"]
    assert labels(c, c.context, c.q2) == []
    assert right.label == "Devoir 2"

    assert [{{:error, :not_found}, _}] =
             SequenceCleanup.move(c.head, Ecto.UUID.generate(), 1, "x")
  end

  test "a preview lists what would change and changes nothing", c do
    {:ok, _} = Assessment.create_assessment(c.head, c.history, c.q3, %{label: "Devoir 1"})
    {:ok, named} = Assessment.create_assessment(c.head, c.history, c.q2, %{label: "Séquence 1"})

    assert [{:would_apply, _}] = SequenceCleanup.archive_sequence(c.head, 3, :preview)
    assert [{:would_apply, _}] = SequenceCleanup.move_named(c.head, :preview)
    assert [{:would_apply, _}] = SequenceCleanup.move(c.head, named.id, 1, :preview)
    assert labels(c, c.history, c.q3) == ["Devoir 1"]
    assert labels(c, c.history, c.q2) == ["Séquence 1"]
    assert {:ok, []} = StaffMarks.history(c.head)
  end

  test "each pupil keeps their best mark in one evaluation, the others are archived", c do
    # The séquence 1 evaluation « Devoir 1 » (/20) and a later one on /10, as many marks.
    {:ok, retake} =
      Assessment.create_assessment(c.head, c.tc, c.q1, %{label: "Rattrapage", max_score: 10})

    :ok =
      Assessment.upsert_marks(c.head, c.a, [
        %{student_id: c.s1.id, score: Decimal.new(8)},
        %{student_id: c.s2.id, score: Decimal.new(2)}
      ])

    :ok =
      Assessment.upsert_marks(c.head, retake, [
        %{student_id: c.s1.id, score: Decimal.new("6.5")},
        %{student_id: c.s2.id, status: :absent}
      ])

    # Another teacher's course and an archived séquence are left alone.
    {:ok, _} = Assessment.create_assessment(c.head, c.history, c.q2, %{label: "A"})
    {:ok, _} = Assessment.create_assessment(c.head, c.history, c.q2, %{label: "B"})
    {:ok, _} = Assessment.create_assessment(c.head, c.tc, c.q3, %{label: "A"})
    {:ok, _} = Assessment.create_assessment(c.head, c.tc, c.q3, %{label: "B"})
    other = Ecto.UUID.generate()
    assert SequenceCleanup.keep_best(c.head, [other], "x") == []

    assert [{:would_apply, _}, {:would_apply, _}] =
             SequenceCleanup.keep_best(c.head, [c.t.current_user.id], :preview, [2, 3])

    assert [{:applied, _}, {:applied, archived}] =
             SequenceCleanup.keep_best(c.head, [c.t.current_user.id], "Meilleure note", [2, 3])

    assert archived =~ "Rattrapage"
    assert labels(c, c.tc, c.q1) == ["Devoir 1"]

    scores = c.head |> Assessment.list_marks(c.a) |> Map.new(&{&1.student_id, &1.score})
    # Awa: 6,5/10 = 13/20 beats 8/20. Beti: an absence does not replace her 2.
    assert Decimal.equal?(scores[c.s1.id], 13)
    assert Decimal.equal?(scores[c.s2.id], 2)
    assert length(labels(c, c.history, c.q2)) == 2
    assert length(labels(c, c.tc, c.q3)) == 2

    assert SequenceCleanup.keep_best(c.head, [c.t.current_user.id], "Encore", [2, 3]) == []
  end

  test "the evaluation named after its séquence is the one kept, even with fewer marks", c do
    {:ok, named} = Assessment.create_assessment(c.head, c.history, c.q2, %{label: "Séquence 2"})
    {:ok, other} = Assessment.create_assessment(c.head, c.history, c.q2, %{label: "Séquence 1"})

    :ok =
      Assessment.upsert_marks(c.head, other, [
        %{student_id: c.s1.id, score: Decimal.new(11)},
        %{student_id: c.s2.id, score: Decimal.new(9)}
      ])

    :ok = Assessment.upsert_marks(c.head, named, [%{student_id: c.s1.id, score: Decimal.new(14)}])

    assert [{:applied, _}, {:applied, _}] =
             SequenceCleanup.keep_best(c.head, [c.t.current_user.id], "Meilleure note", [1, 3])

    assert labels(c, c.history, c.q2) == ["Séquence 2"]
    scores = c.head |> Assessment.list_marks(named) |> Map.new(&{&1.student_id, &1.score})
    assert Decimal.equal?(scores[c.s1.id], 14)
    assert Decimal.equal?(scores[c.s2.id], 9)
  end

  test "a teacher cannot use it", c do
    {:ok, _} = Assessment.create_assessment(c.head, c.history, c.q3, %{label: "Devoir 1"})
    assert [{{:error, :forbidden}, _}] = SequenceCleanup.archive_sequence(c.t, 3, "Non")
  end
end
