defmodule TeacherAssistant.Academics.StrandedMarksTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{Assessment, Curriculum, Enrollment, MarksFixtures, Repo}
  alias TeacherAssistant.Academics.StrandedMarks

  # Awa's class (4e A) and 4e B share one English course; 4e A also has its own
  # history course. Awa has a mark in each, in the first séquence.
  setup do
    c = MarksFixtures.marks_world()

    {:ok, other} =
      Enrollment.create_class_group(c.head, c.year, %{label: "4e B", level: c.cg.level})

    {:ok, context} =
      Curriculum.assign_teacher(c.head, other, c.t.current_user, %{subject: c.tc.subject})

    {:ok, course} = Curriculum.combine_course(c.head, [c.tc, context])

    {:ok, [shared_a, shared_b]} =
      Assessment.create_combined_assessment(c.head, course, c.seq, %{label: "Devoir 2"})

    {shared_a, shared_b} =
      if shared_a.teaching_context_id == c.tc.id,
        do: {shared_a, shared_b},
        else: {shared_b, shared_a}

    {:ok, history} =
      Curriculum.assign_teacher(c.head, c.cg, c.t.current_user, %{subject: "Histoire"})

    {:ok, own} = Assessment.create_assessment(c.head, history, c.seq, %{label: "Devoir 1"})

    :ok =
      Assessment.upsert_marks(c.head, shared_a, [%{student_id: c.s1.id, score: Decimal.new(12)}])

    :ok = Assessment.upsert_marks(c.head, own, [%{student_id: c.s1.id, score: Decimal.new(8)}])

    {:ok, Map.merge(c, %{other: other, shared_a: shared_a, shared_b: shared_b, own: own})}
  end

  defp enrollment(c),
    do: Enum.find(Enrollment.list_roster(c.head, c.cg), &(&1.student.id == c.s1.id)).enrollment

  defp scores(c, assessment),
    do: c.head |> Assessment.list_marks(assessment) |> Map.new(&{&1.student_id, &1.score})

  test "a class change moves the pupil's marks of a shared course to the new class", c do
    {:ok, _} = Enrollment.transfer(c.head, enrollment(c), c.other)

    assert %{} == scores(c, c.shared_a)
    assert Decimal.equal?(scores(c, c.shared_b)[c.s1.id], 12)
    # The history course is not shared with 4e B: its mark stays where it was.
    assert Decimal.equal?(scores(c, c.own)[c.s1.id], 8)
  end

  test "an old copy equal to the mark already in the new class is removed; a different one stays",
       c do
    Repo.query!("UPDATE enrollments SET class_group_id = $1 WHERE id = $2", [
      Ecto.UUID.dump!(c.other.id),
      Ecto.UUID.dump!(enrollment(c).id)
    ])

    # The teacher typed the mark again in the new class.
    Repo.query!(
      "INSERT INTO marks (id, assessment_id, student_id, score, status, workspace_id, inserted_at, updated_at) VALUES ($1, $2, $3, 12, 'graded', $4, now(), now())",
      [
        Ecto.UUID.dump!(Ecto.UUID.generate()),
        Ecto.UUID.dump!(c.shared_b.id),
        Ecto.UUID.dump!(c.s1.id),
        Ecto.UUID.dump!(c.head.current_workspace.id)
      ]
    )

    assert %{moved: 0, duplicates: 1, left: 1} = StrandedMarks.move(c.head.current_workspace.id)
    assert %{} == scores(c, c.shared_a)
    assert Decimal.equal?(scores(c, c.shared_b)[c.s1.id], 12)
  end

  test "marks left behind by an earlier class change are moved by the repair", c do
    # A class change made before the fix: the enrollment moved, the marks did not.
    Repo.query!("UPDATE enrollments SET class_group_id = $1 WHERE id = $2", [
      Ecto.UUID.dump!(c.other.id),
      Ecto.UUID.dump!(enrollment(c).id)
    ])

    assert %{moved: 1, left: 1} = StrandedMarks.move(c.head.current_workspace.id)
    assert Decimal.equal?(scores(c, c.shared_b)[c.s1.id], 12)
    assert %{} == scores(c, c.shared_a)

    # Run twice: nothing more to move.
    assert %{moved: 0, left: 1} = StrandedMarks.move(c.head.current_workspace.id)
  end
end
