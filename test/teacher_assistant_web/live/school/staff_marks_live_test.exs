defmodule TeacherAssistantWeb.School.StaffMarksLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias TeacherAssistant.{Assessment, MarksFixtures, Notifications, Organization, TeacherFixtures}
  alias TeacherAssistant.Academics.{Reference, StaffMarks}

  setup %{conn: conn} do
    world = MarksFixtures.marks_world()
    {:ok, Map.put(world, :conn, school_conn(conn, world.head))}
  end

  test "staff can preview and confirm a correction and the teacher can view its history", c do
    {:ok, view, _html} = live(c.conn, sheet_path(c))

    view
    |> form("#staff-mark-form", %{"marks" => %{c.a.id => %{c.s1.id => "15"}}})
    |> render_submit()

    assert has_element?(view, "#staff-mark-delta", c.s1.full_name)
    assert Assessment.list_marks(c.t, c.a) == []

    result =
      view |> form("#staff-confirm", %{"reason" => "Saisie du bordereau"}) |> render_submit()

    {:ok, history, _html} = follow_redirect(result, c.conn)
    assert has_element?(history, "#staff-mark-delta", "15")
    assert [%{score: score}] = Assessment.list_marks(c.t, c.a)
    assert Decimal.equal?(score, Decimal.new(15))

    [%{link: link}] = Notifications.bell(c.t).latest
    teacher = school_conn(Phoenix.ConnTest.build_conn(), c.t)
    assert {:ok, course_history, _} = live(teacher, link)
    {:ok, [change]} = StaffMarks.history(c.head)
    assert has_element?(course_history, "#staff-change-#{change.id}", "Devoir 1")

    assert {:ok, own_history, _} = live(teacher, ~p"/school/marks-history/#{change.id}")
    assert has_element?(own_history, "#staff-mark-delta", c.s1.full_name)

    assert {:error, {:live_redirect, %{to: "/school"}}} =
             live(teacher, ~p"/school/marks-management")
  end

  test "a solo course shows no class column and the course list can be narrowed by class", c do
    {:ok, view, _html} = live(c.conn, sheet_path(c))
    assert has_element?(view, "#staff-mark-table")
    refute has_element?(view, "#staff-mark-table th", "Classe")

    {:ok, view, _html} = live(c.conn, ~p"/school/marks-management")
    view |> form("#staff-marks-selection", %{"class" => c.cg.id}) |> render_change()
    assert has_element?(view, "#staff-marks-selection select[name=course] option", c.tc.subject)
  end

  test "typed marks survive « Annuler »", c do
    {:ok, view, _html} = live(c.conn, sheet_path(c))

    view
    |> form("#staff-mark-form", %{"marks" => %{c.a.id => %{c.s1.id => "15"}}})
    |> render_change()

    view
    |> form("#staff-mark-form", %{"marks" => %{c.a.id => %{c.s1.id => "15"}}})
    |> render_submit()

    view |> element("#staff-cancel-preview") |> render_click()
    assert has_element?(view, "#staff-mark-#{c.a.id}-#{c.s1.id}[value='15']")
  end

  test "a stale preview keeps the typed values and names the pupils whose marks changed", c do
    {:ok, view, _html} = live(c.conn, sheet_path(c))

    view
    |> form("#staff-mark-form", %{"marks" => %{c.a.id => %{c.s1.id => "15"}}})
    |> render_submit()

    :ok =
      Assessment.upsert_marks(c.t, c.a, [
        %{student_id: c.s1.id, score: Decimal.new(12)},
        %{student_id: c.s2.id, score: Decimal.new(9)}
      ])

    html = view |> form("#staff-confirm", %{"reason" => "Bordereau"}) |> render_submit()
    assert html =~ "Awa"
    assert html =~ "Beti"
    assert has_element?(view, "#staff-stale-marks")
    assert has_element?(view, "#staff-mark-#{c.a.id}-#{c.s1.id}[value='15']")
    assert has_element?(view, "#staff-mark-#{c.a.id}-#{c.s2.id}[value='9']")
    assert has_element?(view, "#staff-mark-row-#{c.a.id}-#{c.s1.id} .staff-stale", "12")
    assert [_, _] = Assessment.list_marks(c.t, c.a)
  end

  test "an invalid mark names the pupil", c do
    {:ok, view, _html} = live(c.conn, sheet_path(c))

    html =
      view
      |> form("#staff-mark-form", %{"marks" => %{c.a.id => %{c.s2.id => "25"}}})
      |> render_submit()

    assert html =~ "Beti"
    refute has_element?(view, "#staff-mark-preview")
  end

  test "moving an evaluation, then undoing it from history", c do
    [_source, destination | _] = MarksFixtures.start_sequences!(c.head, c.year)
    {:ok, view, _html} = live(c.conn, sheet_path(c))

    view
    |> form("#staff-move-evaluation", %{"destination" => destination.id})
    |> render_submit()

    assert has_element?(view, "#staff-mark-preview", "Séquence #{destination.number}")

    {:ok, history, _} =
      view
      |> form("#staff-confirm", %{"reason" => "Mauvaise séquence"})
      |> render_submit()
      |> follow_redirect(c.conn)

    assert [%{id: id}] = Assessment.list_assessments(c.t, c.tc, destination)
    assert id == c.a.id

    {:ok, undo, _} =
      history |> element("#reverse-staff-change") |> render_click() |> follow_redirect(c.conn)

    assert has_element?(undo, "#staff-mark-preview")

    {:ok, reversal, _} =
      undo
      |> form("#staff-confirm", %{"reason" => "Retour"})
      |> render_submit()
      |> follow_redirect(c.conn)

    assert has_element?(reversal, "#staff-change-reversal")
    {:ok, [_reversal, original]} = StaffMarks.history(c.head)
    {:ok, original_view, _} = live(c.conn, ~p"/school/marks-history/#{original.id}")
    refute has_element?(original_view, "#reverse-staff-change")
    assert has_element?(original_view, "#staff-change-reversed")
  end

  test "archiving asks for a separate confirmation", c do
    {:ok, view, _html} = live(c.conn, sheet_path(c))
    view |> element("#staff-archive-evaluation") |> render_click()
    view |> form("#staff-confirm", %{"reason" => "Doublon"}) |> render_submit()

    assert has_element?(view, "#staff-archive-confirm")
    assert [%{archive_batch_id: nil}] = Assessment.list_assessments(c.t, c.tc, c.seq)

    {:ok, _history, _} =
      view
      |> element("#staff-archive-confirm-button")
      |> render_click()
      |> follow_redirect(c.conn)

    assert Assessment.list_assessments(c.t, c.tc, c.seq) == []
  end

  test "restoring shows the grading impact first", c do
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(12)}])
    {:ok, preview} = StaffMarks.preview(c.head, request(c, "archive"))
    {:ok, _} = StaffMarks.submit(c.head, preview, "Doublon")

    {:ok, view, _html} = live(c.conn, sheet_path(c))
    view |> element("#staff-restore-evaluation") |> render_click()
    assert has_element?(view, "#staff-grading-impact", c.cg.label)

    {:ok, _history, _} =
      view
      |> form("#staff-confirm", %{"reason" => "Nécessaire"})
      |> render_submit()
      |> follow_redirect(c.conn)

    assert [%{archive_batch_id: nil}] = Assessment.list_assessments(c.t, c.tc, c.seq)
  end

  test "the school's only head or censeur validates their own request from its page", c do
    :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(9)}])
    term = Enum.find(Organization.list_terms(c.head, c.year), &(&1.id == c.seq.term_id))
    {:ok, _} = TeacherFixtures.publish_trimester(c.head, c.cg, term)
    MarksFixtures.lock!(c, Date.add(Reference.today(), -1))

    {:ok, preview} =
      StaffMarks.preview(
        c.head,
        Map.put(request(c, "marks"), :marks, %{c.a.id => %{c.s1.id => "14"}})
      )

    {:ok, pending} = StaffMarks.submit(c.head, preview, "Procès-verbal")

    {:ok, view, _} = live(c.conn, ~p"/school/marks-history/#{pending.id}")
    refute has_element?(view, "#approve-staff-change")
    view |> element("#self-approve-staff-change") |> render_click()

    assert {:ok, %{status: :applied}} = StaffMarks.fetch_history(c.head, pending.id)
    assert render(view) =~ "Validée sans second approbateur"
  end

  describe "approval" do
    setup c do
      :ok = Assessment.upsert_marks(c.t, c.a, [%{student_id: c.s1.id, score: Decimal.new(9)}])
      term = Enum.find(Organization.list_terms(c.head, c.year), &(&1.id == c.seq.term_id))
      {:ok, published} = TeacherFixtures.publish_trimester(c.head, c.cg, term)
      MarksFixtures.lock!(c, Date.add(Reference.today(), -1))
      reviewer = TeacherFixtures.member_scope_fixture(c.head, %{roles: [:vice_principal]})

      {:ok, preview} =
        StaffMarks.preview(
          c.head,
          Map.put(request(c, "marks"), :marks, %{c.a.id => %{c.s1.id => "14"}})
        )

      {:ok, pending} = StaffMarks.submit(c.head, preview, "Procès-verbal")

      %{
        reviewer: reviewer,
        reviewer_conn: school_conn(Phoenix.ConnTest.build_conn(), reviewer),
        pending: pending,
        published: published
      }
    end

    test "another censeur approves, then the bulletins link shows", c do
      {:ok, view, _} = live(c.reviewer_conn, ~p"/school/marks-history/#{c.pending.id}")
      view |> element("#approve-staff-change") |> render_click()

      assert {:ok, %{status: :applied}} = StaffMarks.fetch_history(c.head, c.pending.id)

      assert has_element?(
               view,
               "#staff-published-impact a[href*='/school/bulletins'][href*='#{c.cg.id}']"
             )

      teacher = school_conn(Phoenix.ConnTest.build_conn(), c.t)
      {:ok, own, _} = live(teacher, ~p"/school/marks-history/#{c.pending.id}")
      refute has_element?(own, "#staff-published-impact")
    end

    test "the requests awaiting the reader are listed on the desk", c do
      {:ok, view, _} = live(c.reviewer_conn, ~p"/school/marks-management")
      assert has_element?(view, "#staff-awaiting #staff-awaiting-change-#{c.pending.id}")

      {:ok, own, _} = live(c.conn, ~p"/school/marks-management")
      refute has_element?(own, "#staff-awaiting")
    end

    test "another censeur refuses with a reason", c do
      {:ok, view, _} = live(c.reviewer_conn, ~p"/school/marks-history/#{c.pending.id}")
      view |> form("#refuse-staff-change", %{"reason" => "Pièce manquante"}) |> render_submit()
      assert {:ok, %{status: :refused}} = StaffMarks.fetch_history(c.head, c.pending.id)
      assert has_element?(view, "#staff-change-status", "Refusée")
    end

    test "the requester cancels their request", c do
      {:ok, view, _} = live(c.conn, ~p"/school/marks-history/#{c.pending.id}")
      refute has_element?(view, "#approve-staff-change")
      view |> element("#cancel-staff-change") |> render_click()
      assert {:ok, %{status: :cancelled}} = StaffMarks.fetch_history(c.head, c.pending.id)
    end

    test "a stale request is shown as such and can be closed", c do
      {:ok, correction} =
        Assessment.request_correction(c.t, %{
          assessment_id: c.a.id,
          student_id: c.s1.id,
          requested_status: :graded,
          requested_score: Decimal.new(17),
          motive: :copie_retrouvee
        })

      {:ok, _} = Assessment.approve_correction(c.reviewer, correction)

      {:ok, view, _} = live(c.reviewer_conn, ~p"/school/marks-history/#{c.pending.id}")
      assert has_element?(view, "#staff-change-stale")
      refute has_element?(view, "#approve-staff-change")
      assert has_element?(view, "#staff-change-renew")
      view |> element("#close-staff-change") |> render_click()
      assert {:ok, %{status: :closed}} = StaffMarks.fetch_history(c.head, c.pending.id)
    end
  end

  defp sheet_path(c),
    do: ~p"/school/marks-management?#{[course: c.tc.id, seq: c.seq.id, assessment: c.a.id]}"

  defp request(c, operation),
    do: %{operation: operation, context_id: c.tc.id, sequence_id: c.seq.id, assessment_id: c.a.id}

  defp school_conn(conn, scope) do
    conn
    |> log_in_user(scope.current_user)
    |> Plug.Conn.put_session(:workspace_id, scope.current_workspace.id)
  end
end
