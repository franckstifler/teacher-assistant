defmodule TeacherAssistant.Academics.QuickEntryTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{
    Assessment,
    Curriculum,
    Enrollment,
    MarksFixtures,
    Organization,
    TeacherFixtures
  }

  alias TeacherAssistant.Academics.{QuickEntry, Reference}

  setup do
    {:ok, MarksFixtures.marks_world()}
  end

  defp grid!(c, scope \\ nil) do
    assert {:ok, grid} = QuickEntry.grid(scope || c.head, c.tc.id)
    grid
  end

  defp column(grid, seq), do: Enum.find(grid.columns, &(&1.sequence.id == seq.id))

  defp value(grid, student, key),
    do: Enum.find(grid.rows, &(&1.student.id == student.id)).values[key]

  test "columns are the open séquences; the others are listed apart", c do
    grid = grid!(c)
    assert [%{key: key, assessment: %{id: id}, label: "Devoir 1"}] = grid.columns
    assert key == c.a.id and id == c.a.id
    assert length(grid.closed) == length(Organization.list_sequences(c.head, c.year)) - 1
    refute Enum.any?(grid.closed, &(&1.id == c.seq.id))

    [_s1 | rest] = MarksFixtures.start_sequences!(c.head, c.year)
    MarksFixtures.lock!(c, Date.add(Reference.today(), -1))

    grid = grid!(c)
    assert Enum.map(grid.columns, & &1.sequence.id) == Enum.map(rest, & &1.id)
    assert Enum.map(grid.closed, & &1.id) == [c.seq.id]
  end

  test "a séquence without evaluation gives one placeholder « Séquence N »", c do
    [_s1, s2 | _] = MarksFixtures.start_sequences!(c.head, c.year)

    assert %{key: "new-" <> id, assessment: nil, label: label, read_only?: false, filled: 0} =
             column(grid!(c), s2)

    assert id == s2.id
    assert label == "Séquence #{s2.number}"
  end

  test "saving into a placeholder creates one evaluation, a second save reuses it", c do
    [_s1, s2 | _] = MarksFixtures.start_sequences!(c.head, c.year)
    key = "new-" <> s2.id

    assert {:ok, _} = QuickEntry.save(c.head, c.tc.id, key, c.s1.id, "12")
    # The page may still send the placeholder key once the evaluation exists.
    assert {:ok, grid} = QuickEntry.save(c.head, c.tc.id, key, c.s2.id, "8,5")

    assert [a] = Assessment.list_assessments(c.head, c.tc, s2)
    assert a.label == "Séquence #{s2.number}"
    assert length(Assessment.list_marks(c.head, a)) == 2
    assert %{key: key2, filled: 2} = column(grid, s2)
    assert key2 == a.id
    assert value(grid, c.s2, a.id) == "8,5"
  end

  test "a combined course creates the evaluation for every member class", c do
    [_s1, s2 | _] = MarksFixtures.start_sequences!(c.head, c.year)

    {:ok, other} =
      Enrollment.create_class_group(c.head, c.year, %{label: "4e B", level: c.cg.level})

    {:ok, _} = Enrollment.add_student(c.head, other, %{full_name: "Chantal", sex: :f})

    {:ok, context} =
      Curriculum.assign_teacher(c.head, other, c.t.current_user, %{subject: c.tc.subject})

    {:ok, _course} = Curriculum.combine_course(c.head, [c.tc, context])

    assert {:ok, grid} = QuickEntry.save(c.head, c.tc.id, "new-" <> s2.id, c.s1.id, "14")
    assert grid.combined?
    assert Enum.map(grid.rows, & &1.student.full_name) == ["Awa", "Beti"]
    assert [_] = Assessment.list_assessments(c.head, c.tc, s2)
    assert [_] = Assessment.list_assessments(c.head, context, s2)
  end

  test "« 12,5 », « abs » and blank are stored, shown and removed", c do
    assert {:ok, grid} = QuickEntry.save(c.head, c.tc.id, c.a.id, c.s1.id, " 12,5 ")
    assert value(grid, c.s1, c.a.id) == "12,5"
    assert value(grid, c.s2, c.a.id) == ""

    assert {:ok, grid} = QuickEntry.save(c.head, c.tc.id, c.a.id, c.s1.id, "ABS")
    assert value(grid, c.s1, c.a.id) == "abs"
    assert [%{status: :absent}] = Assessment.list_marks(c.head, c.a)

    assert {:ok, grid} = QuickEntry.save(c.head, c.tc.id, c.a.id, c.s1.id, "")
    assert value(grid, c.s1, c.a.id) == ""
    assert Assessment.list_marks(c.head, c.a) == []
  end

  test "out-of-range and unreadable values are refused, nothing written", c do
    [_s1, s2 | _] = MarksFixtures.start_sequences!(c.head, c.year)

    assert {:error, :out_of_range} = QuickEntry.save(c.head, c.tc.id, c.a.id, c.s1.id, "25")
    assert {:error, :out_of_range} = QuickEntry.save(c.head, c.tc.id, c.a.id, c.s1.id, "-1")
    assert {:error, :unreadable} = QuickEntry.save(c.head, c.tc.id, c.a.id, c.s1.id, "x")
    assert Assessment.list_marks(c.head, c.a) == []

    # A placeholder creates nothing for a refused value.
    assert {:error, :out_of_range} =
             QuickEntry.save(c.head, c.tc.id, "new-" <> s2.id, c.s1.id, "21")

    assert Assessment.list_assessments(c.head, c.tc, s2) == []
  end

  test "clearing a placeholder cell creates no evaluation", c do
    [_s1, s2 | _] = MarksFixtures.start_sequences!(c.head, c.year)

    assert {:ok, grid} = QuickEntry.save(c.head, c.tc.id, "new-" <> s2.id, c.s1.id, " ")
    assert Assessment.list_assessments(c.head, c.tc, s2) == []
    assert %{assessment: nil} = column(grid, s2)
  end

  test "a published bulletin makes the séquence read-only", c do
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(9)}])
    term = Enum.find(Organization.list_terms(c.head, c.year), &(&1.id == c.seq.term_id))
    {:ok, _} = TeacherFixtures.publish_trimester(c.head, c.cg, term)

    assert %{read_only?: true} = column(grid!(c), c.seq)
    assert {:error, :read_only} = QuickEntry.save(c.head, c.tc.id, c.a.id, c.s2.id, "10")
    assert [_] = Assessment.list_marks(c.head, c.a)
  end

  test "a séquence that closes after the page was built refuses the save", c do
    _ = grid!(c)
    MarksFixtures.lock!(c, Date.add(Reference.today(), -1))

    assert {:error, :closed} = QuickEntry.save(c.head, c.tc.id, c.a.id, c.s1.id, "10")
    assert Assessment.list_marks(c.head, c.a) == []
  end

  test "rows are numbered in name order, without exempted pupils", c do
    {:ok, _} = Enrollment.add_student(c.head, c.cg, %{full_name: "Aaron", sex: :m})

    assert Enum.map(grid!(c).rows, &{&1.number, &1.student.full_name}) ==
             [{1, "Aaron"}, {2, "Awa"}, {3, "Beti"}]

    :ok =
      Curriculum.update_coefficient_grid(c.head, %{"optional" => %{c.tc.subject_id => "true"}})

    taking = for r <- grid!(c).rows, r.student.full_name != "Awa", do: r.student.id
    :ok = Curriculum.set_exemptions(c.head, c.tc, taking)

    assert Enum.map(grid!(c).rows, &{&1.number, &1.student.full_name}) ==
             [{1, "Aaron"}, {2, "Beti"}]

    assert {:error, :invalid} = QuickEntry.save(c.head, c.tc.id, c.a.id, c.s1.id, "10")
  end

  test "a teacher, another school and an unverified school are refused", c do
    assert {:error, :forbidden} = QuickEntry.grid(c.t, c.tc.id)
    assert {:error, :forbidden} = QuickEntry.save(c.t, c.tc.id, c.a.id, c.s1.id, "10")

    other = MarksFixtures.marks_world()
    assert {:error, :invalid} = QuickEntry.grid(other.head, c.tc.id)
    assert {:error, :invalid} = QuickEntry.grid(c.head, "not-a-uuid")

    %{scope: head} = TeacherFixtures.setup_complete_school_fixture(%{verified: false})
    %{teaching_context: tc} = TeacherFixtures.school_teacher_fixture(head)
    assert {:error, :forbidden} = QuickEntry.grid(head, tc.id)
  end
end
