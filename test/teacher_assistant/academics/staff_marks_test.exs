defmodule TeacherAssistant.Academics.StaffMarksTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{
    Assessment,
    Curriculum,
    Enrollment,
    MarksFixtures,
    Notifications,
    Organization,
    ReportCards,
    TeacherFixtures
  }

  alias TeacherAssistant.Academics.{Reference, StaffMarks}

  setup do
    {:ok, MarksFixtures.marks_world()}
  end

  test "a censeur enters, corrects, and clears marks for another teacher with one notice per change",
       c do
    censeur = TeacherFixtures.member_scope_fixture(c.head, %{roles: [:vice_principal]})
    change = preview!(censeur, marks(c, %{c.s1.id => "13,5", c.s2.id => "ABJ"}))

    assert %{delta: [_, _], approval_required?: false} = change
    assert {:error, :reason} = StaffMarks.submit(censeur, change, "  ")
    assert {:ok, saved} = StaffMarks.submit(censeur, change, "Saisie du relevé reçu")
    assert saved.status == "applied"
    assert saved.requester_id == censeur.current_user.id
    assert saved.applier_id == censeur.current_user.id
    assert {:ok, _} = StaffMarks.fetch_history(c.t, saved.id)

    marks = Map.new(Assessment.list_marks(c.t, c.a), &{&1.student_id, &1})
    assert Decimal.equal?(marks[c.s1.id].score, Decimal.new("13.5"))
    assert marks[c.s2.id].status == :excused

    assert Enum.count(
             Assessment.list_mark_events(c.head, assessment_id: c.a.id),
             &(&1.batch_id == saved.id)
           ) == 2

    assert [%{kind: :staff_mark_change, link: link}] = Notifications.bell(c.t).latest
    assert link == "/school/marks-history/#{saved.id}"
    assert {:error, :unchanged} = StaffMarks.submit(censeur, change, "Double envoi")

    correction = preview!(censeur, marks(c, %{c.s1.id => "", c.s2.id => "12"}))
    assert {:ok, _} = StaffMarks.submit(censeur, correction, "Rectification du relevé")
    assert [%{student_id: student, score: score}] = Assessment.list_marks(c.t, c.a)
    assert student == c.s2.id
    assert Decimal.equal?(score, Decimal.new(12))
    assert Enum.count(Notifications.bell(c.t).latest, &(&1.kind == :staff_mark_change)) == 2
  end

  test "staff preview is role- and school-scoped, and changing a mark invalidates it", c do
    assert {:error, :forbidden} = StaffMarks.preview(c.t, marks(c, %{c.s1.id => "13"}))
    other = MarksFixtures.marks_world()
    assert {:error, _} = StaffMarks.preview(other.head, marks(c, %{c.s1.id => "13"}))

    preview = preview!(c.head, marks(c, %{c.s1.id => "13"}))
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(15)}])

    assert {:error, :stale} = StaffMarks.submit(c.head, preview, "Une saisie ancienne")
    assert [%{score: score}] = Assessment.list_marks(c.t, c.a)
    assert Decimal.equal?(score, Decimal.new(15))
    assert StaffMarks.history(c.head) == []
    assert Notifications.bell(c.t).latest == []
  end

  test "archive excludes results and blocks a stale teacher sheet, then restores the same records",
       c do
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(12)}])
    assert [%{id: mark_id}] = Assessment.list_marks(c.t, c.a)
    assert Assessment.class_results(c.head, c.cg, c.seq).graded_count == 1

    preview = preview!(c.head, request(c, "archive"))
    assert preview.counts == %{graded: 1}
    assert {:ok, archived} = StaffMarks.submit(c.head, preview, "Évaluation saisie deux fois")
    assert Assessment.list_assessments(c.t, c.tc, c.seq) == []
    assert Assessment.class_results(c.head, c.cg, c.seq).graded_count == 0
    assert [%{id: ^mark_id}] = Assessment.list_marks(c.t, c.a)

    assert {:error, _} =
             Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s2.id, score: Decimal.new(9)}])

    assert {:error, _} = Assessment.delete_assessments(c.t, [c.a])

    assert {:ok, restore} = StaffMarks.reverse_preview(c.head, archived.id)
    assert {:ok, _} = StaffMarks.submit(c.head, restore, "L’évaluation était nécessaire")
    assert [%{id: id, archive_batch_id: nil}] = Assessment.list_assessments(c.t, c.tc, c.seq)
    assert id == c.a.id
    assert [%{id: ^mark_id}] = Assessment.list_marks(c.t, c.a)
    assert Assessment.class_results(c.head, c.cg, c.seq).graded_count == 1
  end

  test "move and reversal keep evaluation and mark ids and refuse a matching destination column",
       c do
    [_source, destination | _] = MarksFixtures.start_sequences!(c.head, c.year)
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, status: :absent}])
    assert [%{id: mark_id}] = Assessment.list_marks(c.t, c.a)

    move = Map.put(request(c, "move"), :destination_id, destination.id)

    assert {:ok, collision} =
             Assessment.create_assessment(c.t, c.tc, destination, %{label: c.a.label})

    assert {:error, :conflict} = StaffMarks.preview(c.head, move)
    assert :ok = Assessment.delete_assessments(c.t, [collision])

    assert {:ok, applied} = StaffMarks.submit(c.head, preview!(c.head, move), "Mauvaise séquence")
    assert Assessment.list_assessments(c.t, c.tc, c.seq) == []
    assert [%{id: assessment_id}] = Assessment.list_assessments(c.t, c.tc, destination)
    assert assessment_id == c.a.id
    assert [%{id: ^mark_id, status: :absent}] = Assessment.list_marks(c.t, c.a)

    assert {:ok, reversal} = StaffMarks.reverse_preview(c.head, applied.id)
    assert {:ok, _} = StaffMarks.submit(c.head, reversal, "Déplacement annulé")
    assert [%{id: ^assessment_id}] = Assessment.list_assessments(c.t, c.tc, c.seq)
    assert Assessment.list_assessments(c.t, c.tc, destination) == []
  end

  test "a move preserves the source when a marked pupil left before the destination", c do
    [_source, destination | _] = MarksFixtures.start_sequences!(c.head, c.year)
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, status: :excused}])

    row = Enum.find(Enrollment.list_roster(c.head, c.cg), &(&1.student.id == c.s1.id))

    assert {:ok, _} =
             Enrollment.leave(c.head, row.enrollment, %{
               departure_reason: :transfer,
               left_on: destination.start_date
             })

    request = Map.put(request(c, "move"), :destination_id, destination.id)
    assert {:error, :roster_mismatch} = StaffMarks.preview(c.head, request)
    assert [%{status: :excused}] = Assessment.list_marks(c.t, c.a)
    assert [%{sequence_id: sequence_id}] = Assessment.list_assessments(c.t, c.tc, c.seq)
    assert sequence_id == c.seq.id
  end

  test "a combined evaluation is created and archived for both classes", c do
    {:ok, other} =
      Enrollment.create_class_group(c.head, c.year, %{label: "4e B", level: c.cg.level})

    {:ok, context} =
      Curriculum.assign_teacher(c.head, other, c.t.current_user, %{subject: c.tc.subject})

    {:ok, _course} = Curriculum.combine_course(c.head, [c.tc, context])

    create = Map.merge(request(c, "create"), %{label: "Composition", max_score: "30"})
    assert {:ok, _} = StaffMarks.submit(c.head, preview!(c.head, create), "Épreuve commune")
    left = Enum.find(Assessment.list_assessments(c.t, c.tc, c.seq), &(&1.label == "Composition"))

    assert [%{label: "Composition", id: right_id}] =
             Assessment.list_assessments(c.t, context, c.seq)

    assert Decimal.equal?(left.max_score, Decimal.new(30))

    archive = Map.put(request(c, "archive"), :assessment_id, left.id)
    preview = preview!(c.head, archive)
    assert Enum.sort(preview.assessment_ids) == Enum.sort([left.id, right_id])
    assert {:ok, _record} = StaffMarks.submit(c.head, preview, "Épreuve annulée")
    assert Assessment.list_assessments(c.t, context, c.seq) == []
    refute Enum.any?(Assessment.list_assessments(c.t, c.tc, c.seq), &(&1.id == left.id))
  end

  test "a locked published period needs a different approver and preserves the published snapshot",
       c do
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(9)}])
    term = Enum.find(Organization.list_terms(c.head, c.year), &(&1.id == c.seq.term_id))
    assert {:ok, published} = TeacherFixtures.publish_trimester(c.head, c.cg, term)
    MarksFixtures.lock!(c, Date.add(Reference.today(), -1))
    reviewer = TeacherFixtures.member_scope_fixture(c.head, %{roles: [:vice_principal]})

    preview = preview!(c.head, marks(c, %{c.s1.id => "14"}))
    assert preview.approval_required?
    assert [%{id: published_id}] = preview.published
    assert published_id == published.id

    assert {:ok, pending} = StaffMarks.submit(c.head, preview, "Correction du procès-verbal")
    assert pending.status == "pending"
    assert {:error, :self_approval} = StaffMarks.approve(c.head, pending.id)
    assert {:error, _} = StaffMarks.fetch_history(c.t, pending.id)
    assert [%{score: prior}] = Assessment.list_marks(c.t, c.a)
    assert Decimal.equal?(prior, Decimal.new(9))

    assert {:ok, applied} = StaffMarks.approve(reviewer, pending.id)
    assert applied.status == "applied"
    assert applied.applier_id == reviewer.current_user.id
    assert {:error, :already_decided} = StaffMarks.approve(reviewer, pending.id)
    assert [%{score: updated}] = Assessment.list_marks(c.t, c.a)
    assert Decimal.equal?(updated, Decimal.new(14))

    assert {:published, %{id: ^published_id}, snapshot} =
             ReportCards.class_view(c.head, c.cg, {:trimester, term})

    assert Decimal.equal?(snapshot.results.per_student[c.s1.id].moyenne_generale, prior)
    assert Enum.count(Notifications.bell(c.t).latest, &(&1.kind == :staff_mark_change)) == 1
  end

  test "an archive with a pending teacher request is refused", c do
    MarksFixtures.lock!(c, Date.add(Reference.today(), -1))

    {:ok, _} =
      Assessment.request_correction(c.t, %{
        assessment_id: c.a.id,
        student_id: c.s1.id,
        requested_status: :graded,
        requested_score: Decimal.new(17),
        motive: :copie_retrouvee
      })

    assert {:error, :pending_correction} = StaffMarks.preview(c.head, request(c, "archive"))
    assert [%{archive_batch_id: nil}] = Assessment.list_assessments(c.t, c.tc, c.seq)
  end

  test "an archive remains intact when a new active evaluation conflicts with restoring it", c do
    assert {:ok, archived} =
             StaffMarks.submit(c.head, preview!(c.head, request(c, "archive")), "Doublon")

    assert {:ok, replacement} =
             Assessment.create_assessment(c.t, c.tc, c.seq, %{label: c.a.label})

    assert {:error, :conflict} = StaffMarks.reverse_preview(c.head, archived.id)
    assert [%{id: id}] = Assessment.list_assessments(c.t, c.tc, c.seq)
    assert id == replacement.id

    assert {:ok, sheet} = StaffMarks.sheet(c.head, c.tc.id, c.seq.id, c.a.id)
    assert [%{archive_batch_id: batch_id}] = sheet.archived
    assert batch_id == archived.id
  end

  defp request(c, operation),
    do: %{operation: operation, context_id: c.tc.id, sequence_id: c.seq.id, assessment_id: c.a.id}

  defp marks(c, marks), do: Map.put(request(c, "marks"), :marks, %{c.a.id => marks})

  defp preview!(scope, request) do
    assert {:ok, preview} = StaffMarks.preview(scope, request)
    preview
  end
end
