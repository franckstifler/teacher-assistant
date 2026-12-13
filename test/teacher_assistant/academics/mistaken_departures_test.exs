defmodule TeacherAssistant.Academics.MistakenDeparturesTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{Assessment, Enrollment, MarksFixtures}
  alias TeacherAssistant.Academics.{MistakenDepartures, Reference}

  # Awa has a mark in séquence 1 and is recorded as leaving today, after it started:
  # she still counts in séquence 1. Beti stays.
  setup do
    c = MarksFixtures.marks_world()
    today = Reference.today()
    assert Date.after?(today, c.seq.start_date)
    :ok = Assessment.upsert_marks(c.head, c.a, [%{student_id: c.s1.id, score: Decimal.new(10)}])

    {:ok, _} =
      Enrollment.leave(c.head, enrollment(c, c.s1), %{
        departure_reason: :dropout,
        departure_note: "Absent de la liste"
      })

    {:ok, Map.put(c, :today, today)}
  end

  defp enrollment(c, student),
    do:
      Enum.find(Enrollment.list_roster(c.head, c.cg, on: :all), &(&1.student.id == student.id)).enrollment

  defp counted(c),
    do:
      c.head
      |> Enrollment.list_roster(c.cg, on: c.seq.start_date, graded_in: [c.seq.id])
      |> Enum.map(& &1.student.id)

  test "a departure dated on a day moves to the year's first day; the pupil counts nowhere", c do
    assert Enum.sort(counted(c)) == Enum.sort([c.s1.id, c.s2.id])

    assert [{:would_apply, label}] = MistakenDepartures.backdate(c.head, c.today, :preview)
    assert label == c.cg.label
    assert Enum.sort(counted(c)) == Enum.sort([c.s1.id, c.s2.id])

    assert [{:applied, _}] = MistakenDepartures.backdate(c.head, c.today, :apply)
    assert counted(c) == [c.s2.id]

    moved = enrollment(c, c.s1)
    assert moved.left_on == c.year.start_date
    assert moved.departure_reason == :dropout
    assert moved.departure_note =~ "Absent de la liste"
    assert moved.departure_note =~ Calendar.strftime(c.today, "%d/%m/%Y")
    # Her mark is kept.
    assert [%{student_id: student}] = Assessment.list_marks(c.head, c.a)
    assert student == c.s1.id

    assert MistakenDepartures.backdate(c.head, c.today, :apply) == []
  end

  test "a teacher cannot do it", c do
    assert [{{:error, _}, _}] = MistakenDepartures.backdate(c.t, c.today, :apply)
    assert Enum.sort(counted(c)) == Enum.sort([c.s1.id, c.s2.id])
  end
end
