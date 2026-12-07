defmodule TeacherAssistant.Academics.StaffMarksTest do
  use TeacherAssistant.DataCase, async: true

  require Ash.Query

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

  alias TeacherAssistant.Accounts.User
  alias TeacherAssistant.Academics.{Reference, StaffMarkChange, StaffMarks, StaffMarkSummary}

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
    assert saved.status == :applied
    assert saved.operation == :marks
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

    assert [%{kind: :staff_mark_change, link: link, params: params}] =
             Notifications.bell(c.t).latest

    assert link == "/school/marks-history?course=#{c.tc.id}"
    assert params["changed"] == "2"
    assert params["classes"] == c.cg.label
    assert params["sequence"] == to_string(c.seq.number)
    assert {:error, :unchanged} = StaffMarks.submit(censeur, change, "Double envoi")

    correction = preview!(censeur, marks(c, %{c.s1.id => "", c.s2.id => "12"}))
    assert {:ok, _} = StaffMarks.submit(censeur, correction, "Rectification du relevé")
    assert [%{student_id: student, score: score}] = Assessment.list_marks(c.t, c.a)
    assert student == c.s2.id
    assert Decimal.equal?(score, Decimal.new(12))
    assert Enum.count(Notifications.bell(c.t).latest, &(&1.kind == :staff_mark_change)) == 2
  end

  test "a change is stored in queryable columns with a jsonb summary", c do
    assert {:ok, saved} =
             StaffMarks.submit(c.head, preview!(c.head, marks(c, %{c.s1.id => "11"})), "Relevé")

    assert saved.context_id == c.tc.id
    assert saved.context_ids == [c.tc.id]
    assert saved.class_group_ids == [c.cg.id]
    assert saved.sequence_id == c.seq.id
    assert saved.assessment_ids == [c.a.id]

    [stored] =
      StaffMarkChange
      |> Ash.Query.filter(sequence_id == ^c.seq.id and ^c.a.id in assessment_ids)
      |> Ash.read!(scope: c.head)

    assert stored.id == saved.id
    assert is_map(stored.summary)

    assert %{label: "Devoir 1", delta: [%{name: "Awa", after: %{status: :graded}}]} =
             StaffMarkSummary.from(stored.summary)

    assert {:ok, [%{id: id}]} = StaffMarks.history(c.head, course: c.tc.id)
    assert id == saved.id
    assert {:ok, [_]} = StaffMarks.history(c.head, class: c.cg.id)
    assert {:ok, []} = StaffMarks.history(c.head, course: Ash.UUID.generate())
    assert {:ok, [_]} = StaffMarks.history(c.t, course: c.tc.id)
  end

  test "a summary with missing or renamed keys still reads" do
    summary =
      StaffMarkSummary.from(%{"lable" => "x", "delta" => [%{"nom" => "A"}], "counts" => 3})

    assert summary.label == "—"
    assert [%{name: "—", before: nil, after: nil}] = summary.delta
    assert summary.counts == %{graded: 0, absent: 0, excused: 0}
    assert StaffMarkSummary.from(nil).published == []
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
    assert {:ok, []} = StaffMarks.history(c.head)
    assert Notifications.bell(c.t).latest == []
  end

  test "another school's head cannot read a change", c do
    {:ok, saved} =
      StaffMarks.submit(c.head, preview!(c.head, marks(c, %{c.s1.id => "11"})), "Relevé")

    other = MarksFixtures.marks_world()
    assert {:error, _} = StaffMarks.fetch_history(other.head, saved.id)
    assert {:ok, []} = StaffMarks.history(other.head)
  end

  test "invalid marks name the pupils", c do
    assert {:error, {:invalid_marks, ["Awa", "Beti"]}} =
             StaffMarks.preview(c.head, marks(c, %{c.s1.id => "25", c.s2.id => "abc"}))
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
    assert [%{class: label, graded: 1, absences: 0}] = StaffMarkSummary.from(restore).impact
    assert label == c.cg.label
    assert {:ok, restored} = StaffMarks.submit(c.head, restore, "L’évaluation était nécessaire")
    assert restored.reverses_id == archived.id
    assert [%{id: id, archive_batch_id: nil}] = Assessment.list_assessments(c.t, c.tc, c.seq)
    assert id == c.a.id
    assert [%{id: ^mark_id}] = Assessment.list_marks(c.t, c.a)
    assert Assessment.class_results(c.head, c.cg, c.seq).graded_count == 1

    assert {:ok, %{reversed_by_id: reversed_by}} = StaffMarks.fetch_history(c.head, archived.id)
    assert reversed_by == restored.id
    assert {:error, :already_reversed} = StaffMarks.reverse_preview(c.head, archived.id)
  end

  test "move and reversal keep evaluation and mark ids and refuse a matching destination column",
       c do
    [_source, destination | _] = MarksFixtures.start_sequences!(c.head, c.year)
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, status: :absent}])
    assert [%{id: mark_id}] = Assessment.list_marks(c.t, c.a)

    move = Map.put(request(c, "move"), :destination_id, destination.id)

    assert {:ok, collision} =
             Assessment.create_assessment(c.t, c.tc, destination, %{label: c.a.label})

    assert {:error, :destination_conflict} = StaffMarks.preview(c.head, move)
    assert :ok = Assessment.delete_assessments(c.t, [collision])

    assert {:ok, applied} = StaffMarks.submit(c.head, preview!(c.head, move), "Mauvaise séquence")
    assert applied.destination_sequence_id == destination.id
    assert Assessment.list_assessments(c.t, c.tc, c.seq) == []
    assert [%{id: assessment_id}] = Assessment.list_assessments(c.t, c.tc, destination)
    assert assessment_id == c.a.id
    assert [%{id: ^mark_id, status: :absent}] = Assessment.list_marks(c.t, c.a)

    assert {:ok, reversal} = StaffMarks.reverse_preview(c.head, applied.id)
    assert StaffMarkSummary.from(reversal).reversal?
    assert {:ok, _} = StaffMarks.submit(c.head, reversal, "Déplacement annulé")
    assert [%{id: ^assessment_id}] = Assessment.list_assessments(c.t, c.tc, c.seq)
    assert Assessment.list_assessments(c.t, c.tc, destination) == []
  end

  test "a combined evaluation moves with every member and moves back", c do
    [_source, destination | _] = MarksFixtures.start_sequences!(c.head, c.year)
    %{context: context, s3: s3} = combine!(c)

    create = Map.merge(request(c, "create"), %{label: "Composition", max_score: "30"})
    assert {:ok, _} = StaffMarks.submit(c.head, preview!(c.head, create), "Épreuve commune")
    left = Enum.find(Assessment.list_assessments(c.t, c.tc, c.seq), &(&1.label == "Composition"))
    [right] = Assessment.list_assessments(c.t, context, c.seq)

    entry =
      Map.merge(request(c, "marks"), %{
        assessment_id: left.id,
        marks: %{left.id => %{c.s1.id => "21"}, right.id => %{s3.id => "ABS"}}
      })

    assert {:ok, _} = StaffMarks.submit(c.head, preview!(c.head, entry), "Copies reçues")

    move =
      Map.merge(request(c, "move"), %{assessment_id: right.id, destination_id: destination.id})

    preview = preview!(c.head, move)
    assert Enum.sort(preview.assessment_ids) == Enum.sort([left.id, right.id])
    assert {:ok, applied} = StaffMarks.submit(c.head, preview, "Mauvaise séquence")
    assert Enum.sort(applied.class_group_ids) == Enum.sort([c.cg.id, context.class_group_id])

    assert [%{id: left_id}] = Assessment.list_assessments(c.t, c.tc, destination)
    assert [%{id: right_id}] = Assessment.list_assessments(c.t, context, destination)
    assert {left_id, right_id} == {left.id, right.id}
    assert [%{status: :absent}] = Assessment.list_marks(c.t, right)

    assert {:ok, reversal} = StaffMarks.reverse_preview(c.head, applied.id)
    assert {:ok, back} = StaffMarks.submit(c.head, reversal, "Retour")
    assert back.reverses_id == applied.id

    assert [_] =
             Enum.filter(Assessment.list_assessments(c.t, context, c.seq), &(&1.id == right.id))

    assert Enum.any?(Assessment.list_assessments(c.t, c.tc, c.seq), &(&1.id == left.id))
    assert Assessment.list_assessments(c.t, context, destination) == []
    assert {:error, :already_reversed} = StaffMarks.reverse_preview(c.head, applied.id)
  end

  test "a solo course with two evaluations of the same label handles each one on its own", c do
    {:ok, twin} = Assessment.create_assessment(c.t, c.tc, c.seq, %{label: c.a.label})
    :ok = Assessment.upsert_marks(c.t, twin, [%{student_id: c.s1.id, score: Decimal.new(8)}])

    assert {:ok, sheet} = StaffMarks.sheet(c.head, c.tc.id, c.seq.id, twin.id)
    assert Enum.sort(Enum.map(sheet.active, & &1.id)) == Enum.sort([c.a.id, twin.id])
    assert length(sheet.rows) == 2
    assert Enum.all?(sheet.rows, &(&1.assessment.id == twin.id))

    entry =
      Map.merge(request(c, "marks"), %{
        assessment_id: twin.id,
        marks: %{twin.id => %{c.s2.id => "9"}}
      })

    assert {:ok, _} = StaffMarks.submit(c.head, preview!(c.head, entry), "Relevé")

    archive = Map.put(request(c, "archive"), :assessment_id, twin.id)
    assert {:ok, %{assessment_ids: [archived_id]}} = preview = StaffMarks.preview(c.head, archive)
    assert archived_id == twin.id
    {:ok, preview} = preview
    assert {:ok, _} = StaffMarks.submit(c.head, preview, "Doublon")
    assert [%{id: id}] = Assessment.list_assessments(c.t, c.tc, c.seq)
    assert id == c.a.id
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
    %{context: context} = combine!(c)

    create = Map.merge(request(c, "create"), %{label: "Composition", max_score: "30"})
    preview = preview!(c.head, create)
    assert StaffMarkSummary.from(preview).max_score == "30"
    assert {:ok, saved} = StaffMarks.submit(c.head, preview, "Épreuve commune")
    assert StaffMarkSummary.from(saved.summary).max_score == "30"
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

  test "staff create an evaluation in a locked séquence without published cards", c do
    MarksFixtures.lock!(c, Date.add(Reference.today(), -1))

    assert {:error, _} = Assessment.create_assessment(c.t, c.tc, c.seq, %{label: "Rattrapage"})

    create = Map.merge(request(c, "create"), %{label: "Rattrapage", max_score: ""})
    preview = preview!(c.head, create)
    refute preview.approval_required?

    assert {:ok, %{status: :applied}} =
             StaffMarks.submit(c.head, preview, "Épreuve de rattrapage")

    assert Enum.any?(Assessment.list_assessments(c.t, c.tc, c.seq), &(&1.label == "Rattrapage"))
  end

  test "the acting staff member is not notified of their own change on their own course", c do
    {:ok, maths} =
      Curriculum.assign_teacher(c.head, c.cg, c.head.current_user, %{subject: "Histoire"})

    create = %{operation: "create", context_id: maths.id, sequence_id: c.seq.id, label: "Devoir"}
    assert {:ok, _} = StaffMarks.submit(c.head, preview!(c.head, create), "Pour l’enseignant")
    refute Enum.any?(Notifications.bell(c.head).latest, &(&1.kind == :staff_mark_change))
  end

  test "a teacher, and staff without an applying change, cannot relocate an evaluation", c do
    [_source, destination | _] = MarksFixtures.start_sequences!(c.head, c.year)

    assert {:error, %Ash.Error.Forbidden{}} =
             c.a
             |> Ash.Changeset.for_update(:staff_relocate, %{sequence_id: destination.id},
               scope: c.t
             )
             |> Ash.update()

    assert {:error, _} =
             c.a
             |> Ash.Changeset.for_update(:staff_relocate, %{sequence_id: destination.id},
               scope: c.head
             )
             |> Ash.update()

    assert [%{sequence_id: sequence_id}] = Assessment.list_assessments(c.t, c.tc, c.seq)
    assert sequence_id == c.seq.id
  end

  describe "approval without a second approver or after a deadline moved" do
    setup c do
      :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(9)}])
      term = Enum.find(Organization.list_terms(c.head, c.year), &(&1.id == c.seq.term_id))
      {:ok, published} = TeacherFixtures.publish_trimester(c.head, c.cg, term)
      %{term: term, published: published}
    end

    test "a published period needs approval even once its deadline is pushed back", c do
      MarksFixtures.lock!(c, Date.add(Reference.today(), 10))
      assert preview!(c.head, marks(c, %{c.s1.id => "14"})).approval_required?
    end

    test "the school's only head or censeur approves their own request, and it says so", c do
      MarksFixtures.lock!(c, Date.add(Reference.today(), -1))
      preview = preview!(c.head, marks(c, %{c.s1.id => "14"}))
      assert preview.approval_required?
      assert StaffMarks.sole_approver?(c.head)

      {:ok, pending} = StaffMarks.submit(c.head, preview, "Correction du procès-verbal")
      assert pending.status == :pending
      assert {:ok, applied} = StaffMarks.approve(c.head, pending.id)
      assert applied.status == :applied
      assert applied.applier_id == c.head.current_user.id

      assert [%{params: %{"sole_approver" => "1"}} = notice] =
               Enum.filter(Notifications.bell(c.t).latest, &(&1.kind == :staff_mark_change))

      assert TeacherAssistantWeb.NotificationText.detail(notice) =~ "sans second approbateur"

      # A second head or censeur joins: self-approval is refused again.
      _censeur = TeacherFixtures.member_scope_fixture(c.head, %{roles: [:vice_principal]})
      refute StaffMarks.sole_approver?(c.head)

      {:ok, again} =
        StaffMarks.submit(c.head, preview!(c.head, marks(c, %{c.s1.id => "15"})), "Encore")

      assert {:error, :self_approval} = StaffMarks.approve(c.head, again.id)
    end
  end

  describe "approval" do
    setup c do
      :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(9)}])
      term = Enum.find(Organization.list_terms(c.head, c.year), &(&1.id == c.seq.term_id))
      {:ok, published} = TeacherFixtures.publish_trimester(c.head, c.cg, term)
      MarksFixtures.lock!(c, Date.add(Reference.today(), -1))
      reviewer = TeacherFixtures.member_scope_fixture(c.head, %{roles: [:vice_principal]})
      %{term: term, published: published, reviewer: reviewer}
    end

    test "a locked published period needs a different approver and preserves the published snapshot",
         c do
      preview = preview!(c.head, marks(c, %{c.s1.id => "14"}))
      assert preview.approval_required?
      assert [%{id: published_id}] = preview.published
      assert published_id == c.published.id

      assert {:ok, pending} = StaffMarks.submit(c.head, preview, "Correction du procès-verbal")
      assert pending.status == :pending
      assert {:error, :self_approval} = StaffMarks.approve(c.head, pending.id)
      assert {:error, _} = StaffMarks.fetch_history(c.t, pending.id)
      assert [%{score: prior}] = Assessment.list_marks(c.t, c.a)
      assert Decimal.equal?(prior, Decimal.new(9))

      assert [%{kind: :staff_mark_approval_requested, link: link}] =
               Notifications.bell(c.reviewer).latest

      assert link == "/school/marks-history/#{pending.id}"
      assert StaffMarks.awaiting_count(c.reviewer) == 1
      assert StaffMarks.awaiting_count(c.head) == 0
      assert StaffMarks.pending_state(c.reviewer, pending) == :ready

      assert {:ok, applied} = StaffMarks.approve(c.reviewer, pending.id)
      assert applied.status == :applied
      assert applied.applier_id == c.reviewer.current_user.id
      assert {:error, :already_decided} = StaffMarks.approve(c.reviewer, pending.id)
      assert {:error, :not_found} = StaffMarks.approve(c.reviewer, Ash.UUID.generate())
      assert StaffMarks.awaiting_count(c.reviewer) == 0
      assert [%{score: updated}] = Assessment.list_marks(c.t, c.a)
      assert Decimal.equal?(updated, Decimal.new(14))

      assert {:published, %{id: ^published_id}, snapshot} =
               ReportCards.class_view(c.head, c.cg, {:trimester, c.term})

      assert Decimal.equal?(snapshot.results.per_student[c.s1.id].moyenne_generale, prior)

      assert [%{params: params}] =
               Enum.filter(Notifications.bell(c.t).latest, &(&1.kind == :staff_mark_change))

      assert params["by"] == User.display_name(c.head.current_user)
      assert params["approved_by"] == User.display_name(c.reviewer.current_user)

      assert [%{params: %{"decision" => "approved"}}] =
               Enum.filter(Notifications.bell(c.head).latest, &(&1.kind == :staff_mark_decided))
    end

    test "the approver refuses with a reason and the requester is told", c do
      {:ok, pending} =
        StaffMarks.submit(c.head, preview!(c.head, marks(c, %{c.s1.id => "14"})), "Correction")

      assert {:error, :self_approval} = StaffMarks.refuse(c.head, pending.id, "Non")
      assert {:error, :reason} = StaffMarks.refuse(c.reviewer, pending.id, " ")
      assert {:ok, refused} = StaffMarks.refuse(c.reviewer, pending.id, "Pas de pièce jointe")
      assert refused.status == :refused
      assert refused.decided_by_id == c.reviewer.current_user.id
      assert refused.decision_reason == "Pas de pièce jointe"
      assert {:error, :already_decided} = StaffMarks.approve(c.reviewer, pending.id)
      assert [%{score: score}] = Assessment.list_marks(c.t, c.a)
      assert Decimal.equal?(score, Decimal.new(9))

      assert [%{params: %{"decision" => "refused", "reason" => "Pas de pièce jointe"}}] =
               Enum.filter(Notifications.bell(c.head).latest, &(&1.kind == :staff_mark_decided))

      refute Enum.any?(Notifications.bell(c.t).latest, &(&1.kind == :staff_mark_change))
    end

    test "the requester cancels their own request, nobody else can", c do
      {:ok, pending} =
        StaffMarks.submit(c.head, preview!(c.head, marks(c, %{c.s1.id => "14"})), "Correction")

      assert {:error, :forbidden} = StaffMarks.cancel(c.reviewer, pending.id)
      assert {:ok, %{status: :cancelled}} = StaffMarks.cancel(c.head, pending.id)
      assert {:error, :already_decided} = StaffMarks.approve(c.reviewer, pending.id)
      assert StaffMarks.awaiting_count(c.reviewer) == 0
    end

    test "a stale request cannot be approved and is closed", c do
      {:ok, pending} =
        StaffMarks.submit(c.head, preview!(c.head, marks(c, %{c.s1.id => "14"})), "Correction")

      assert {:error, :not_stale} = StaffMarks.close(c.reviewer, pending.id)

      {:ok, correction} =
        Assessment.request_correction(c.t, %{
          assessment_id: c.a.id,
          student_id: c.s1.id,
          requested_status: :graded,
          requested_score: Decimal.new(17),
          motive: :copie_retrouvee
        })

      {:ok, _} = Assessment.approve_correction(c.reviewer, correction)

      assert {:error, :stale} = StaffMarks.approve(c.reviewer, pending.id)
      assert {:ok, still} = StaffMarks.fetch_history(c.head, pending.id)
      assert still.status == :pending
      assert {:stale, _} = StaffMarks.pending_state(c.reviewer, still)

      assert {:ok, closed} = StaffMarks.close(c.reviewer, pending.id)
      assert closed.status == :closed
      assert [%{score: score}] = Assessment.list_marks(c.t, c.a)
      assert Decimal.equal?(score, Decimal.new(17))

      assert [%{params: %{"decision" => "closed"}}] =
               Enum.filter(Notifications.bell(c.head).latest, &(&1.kind == :staff_mark_decided))
    end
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

    assert {:error, :restore_conflict} = StaffMarks.reverse_preview(c.head, archived.id)
    assert [%{id: id}] = Assessment.list_assessments(c.t, c.tc, c.seq)
    assert id == replacement.id

    assert {:ok, sheet} = StaffMarks.sheet(c.head, c.tc.id, c.seq.id, c.a.id)
    assert [%{archive_batch_id: batch_id}] = sheet.archived
    assert batch_id == archived.id
  end

  defp combine!(c) do
    {:ok, other} =
      Enrollment.create_class_group(c.head, c.year, %{label: "4e B", level: c.cg.level})

    {:ok, s3} = Enrollment.add_student(c.head, other, %{full_name: "Chantal", sex: :f})

    {:ok, context} =
      Curriculum.assign_teacher(c.head, other, c.t.current_user, %{subject: c.tc.subject})

    {:ok, _course} = Curriculum.combine_course(c.head, [c.tc, context])
    %{context: context, s3: s3}
  end

  defp request(c, operation),
    do: %{operation: operation, context_id: c.tc.id, sequence_id: c.seq.id, assessment_id: c.a.id}

  defp marks(c, marks), do: Map.put(request(c, "marks"), :marks, %{c.a.id => marks})

  defp preview!(scope, request) do
    assert {:ok, preview} = StaffMarks.preview(scope, request)
    preview
  end
end
