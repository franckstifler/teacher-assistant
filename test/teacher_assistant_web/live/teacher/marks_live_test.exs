defmodule TeacherAssistantWeb.Teacher.MarksLiveTest do
  use TeacherAssistantWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias TeacherAssistant.Assessment
  alias TeacherAssistant.Enrollment
  alias TeacherAssistant.Organization
  alias TeacherAssistant.TeacherFixtures
  setup :register_and_log_in_user

  setup %{workspace: ws, year: year, actor: head, scope: scope} do
    :ok = TeacherAssistant.TeacherFixtures.verify_school!(scope)

    seq = Organization.list_sequences(scope, year) |> List.first()

    ctx =
      TeacherFixtures.assigned_context_fixture(scope, year, %{
        subject: "Maths",
        level: "3ème",
        teacher: head
      })

    {:ok, cg} = Enrollment.fetch_owned_class_group(scope, ctx.class_group_id)
    {:ok, s1} = Enrollment.add_student(scope, cg, %{full_name: "Awa", sex: :f})
    {:ok, a} = Assessment.create_assessment(scope, ctx, seq, %{label: "Devoir 1"})
    %{ws: ws, ctx: ctx, seq: seq, a: a, s1: s1, cg: cg, scope: scope}
  end

  test "resume opens the pending assessment, hides entered rows and shows newly completed work",
       c do
    {:ok, second} = Enrollment.add_student(c.scope, c.cg, %{full_name: "Bella", sex: :f})
    {:ok, pending} = Assessment.create_assessment(c.scope, c.ctx, c.seq, %{label: "Devoir 2"})

    :ok =
      Assessment.upsert_marks(c.scope, c.a, [
        %{student_id: c.s1.id, score: Decimal.new(10)},
        %{student_id: second.id, score: Decimal.new(11)}
      ])

    :ok = Assessment.upsert_marks(c.scope, pending, [%{student_id: c.s1.id, status: :excused}])

    {:ok, courses, _} = live(c.conn, ~p"/school/courses")
    assert has_element?(courses, "#resume-mark-entry", "Devoir 2")
    assert has_element?(courses, "#resume-mark-entry", "1 note à saisir")

    {:ok, marks, _} =
      courses |> element("#resume-mark-entry") |> render_click() |> follow_redirect(c.conn)

    assert has_element?(marks, "#marks-missing-only[aria-pressed=true]")
    refute has_element?(marks, "#mark-row-#{c.s1.id}")
    assert has_element?(marks, "#mark-row-#{second.id}")
    marks |> element("#keypad-open") |> render_click()
    assert has_element?(marks, "#keypad-student", second.full_name)

    render_hook(marks, "keypad_next", %{
      "assessment" => pending.id,
      "student" => second.id,
      "value" => "14"
    })

    refute has_element?(marks, "#keypad-student")
    # The row stays where it was once saved: the list never jumps under the finger.
    assert has_element?(marks, "input[data-mark-input][data-student='#{second.id}'][value='14']")
    refute has_element?(marks, "#mark-row-#{c.s1.id}")

    marks |> element("#marks-missing-only") |> render_click()
    assert has_element?(marks, "#mark-row-#{c.s1.id}")
    assert has_element?(marks, "input[data-mark-input][data-student='#{second.id}'][value='14']")

    # Turned on again, the list is taken afresh: nothing is missing any more.
    marks |> element("#marks-missing-only") |> render_click()
    assert has_element?(marks, "#marks-no-missing")
    refute has_element?(marks, "#mark-row-#{second.id}")

    # A mark cleared with the list off is missing again when it is turned back on.
    marks |> element("#marks-missing-only") |> render_click()
    blur(marks, second.id, "")
    marks |> element("#marks-missing-only") |> render_click()
    assert has_element?(marks, "#mark-row-#{second.id}")
  end

  test "asks which séquence to use when both accept marks and pins the chosen one", c do
    {first, second} = overlap_sequences!(c)

    assert {:ok, later} =
             Assessment.create_assessment(c.scope, c.ctx, second, %{label: "Devoir suivant"})

    {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks")
    assert has_element?(view, "#marks-sequence-choice")
    assert has_element?(view, "#choose-sequence-#{first.id}", "1 note manquante")
    assert has_element?(view, "#choose-sequence-#{second.id}")
    refute has_element?(view, "#marks-table")

    view |> element("#choose-sequence-#{first.id}") |> render_click()
    assert_patch(view, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{first.id}")
    assert has_element?(view, "#marks-table", c.a.label)
    view |> element("#keypad-open") |> render_click()
    # On the course · class line, so the keypad header keeps two lines (A8).
    assert has_element?(view, "#marks-keypad header p #keypad-sequence", "Séq. #{first.number}")
    assert has_element?(view, "#marks-keypad header p", c.ctx.subject)

    view |> element("#seq-tab-#{second.id}") |> render_click()
    assert has_element?(view, "#marks-table", later.label)

    render_hook(view, "save_mark", %{
      "assessment" => c.a.id,
      "student" => c.s1.id,
      "value" => "12"
    })

    render_hook(view, "toggle_absent", %{"assessment" => c.a.id, "student" => c.s1.id})
    assert Assessment.list_marks(c.scope, c.a) == []
    assert Assessment.list_marks(c.scope, later) == []
    blur(view, c.s1.id, "14")
    assert [%{score: score}] = Assessment.list_marks(c.scope, later)
    assert Decimal.equal?(score, Decimal.new(14))
  end

  test "uses the only open séquence and shows a later opening date on a direct link", c do
    {first, second} = overlap_sequences!(c)
    tomorrow = Date.add(TeacherAssistant.Academics.Reference.today(), 1)
    update_sequence!(c.scope, second, %{entry_opening_date: tomorrow})

    {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks")
    assert has_element?(view, "#seq-tab-#{first.id}[aria-current='page']")
    refute has_element?(view, "#marks-sequence-choice")
    assert has_element?(view, "#marks-table", c.a.label)

    view |> element("#seq-tab-#{second.id}") |> render_click()
    assert has_element?(view, "#upcoming-banner", "Saisie à partir du")
    refute has_element?(view, "#new-eval-empty")
  end

  test "shows the last séquence opened, read-only, when no entry window is open", c do
    today = TeacherAssistant.Academics.Reference.today()
    {first, second} = overlap_sequences!(c)
    update_sequence!(c.scope, first, %{entry_deadline: Date.add(today, -1)})
    update_sequence!(c.scope, second, %{entry_opening_date: Date.add(today, 1)})

    # Not the calendar's séquence, which is not open for entry yet.
    {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks")
    assert has_element?(view, "#seq-tab-#{first.id}[aria-current='page']")
    assert has_element?(view, "#locked-banner")
    refute has_element?(view, "#marks-sequence-choice")
    refute has_element?(view, "#new-eval-empty")

    view |> element("#seq-tab-#{second.id}") |> render_click()
    assert has_element?(view, "#upcoming-banner")
  end

  test "opens a direct assessment link and refuses a stale assessment target", c do
    {:ok, view, _html} =
      live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?assessment=#{c.a.id}")

    assert has_element?(view, "#marks-table", c.a.label)

    path =
      ~p"/teacher/contexts/#{c.ctx.id}/marks?#{[seq: c.seq.id, assessment: Ash.UUID.generate()]}"

    render_patch(view, path)
    assert has_element?(view, "#marks-target-unavailable")
    refute has_element?(view, "#marks-table")
  end

  test "preserves the evaluation form when a date belongs to another séquence", c do
    {first, second} = overlap_sequences!(c)
    date = Date.to_iso8601(second.start_date)

    {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{first.id}")
    open_new_eval(view)

    view
    |> form("#new-assessment-form", %{
      "assessment" => %{"label" => "Devoir daté", "given_on" => date, "max_score" => "15"}
    })
    |> render_submit()

    assert has_element?(view, "#assessment-date-warning", "séquence #{second.number}")
    assert Enum.map(Assessment.list_assessments(c.scope, c.ctx, first), & &1.id) == [c.a.id]
    view |> element("#switch-assessment-sequence") |> render_click()
    assert_patch(view, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{second.id}")
    assert has_element?(view, "#new-assessment-form input[value='Devoir daté']")
    assert has_element?(view, "#new-assessment-form input[value='#{date}']")

    view |> form("#new-assessment-form") |> render_submit()

    assert [%{label: "Devoir daté", given_on: given_on, max_score: max}] =
             Assessment.list_assessments(c.scope, c.ctx, second)

    assert given_on == second.start_date
    assert Decimal.equal?(max, Decimal.new(15))
  end

  test "allows a teacher to confirm the original séquence for an out-of-period date", c do
    {first, second} = overlap_sequences!(c)

    {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{first.id}")
    open_new_eval(view)

    view
    |> form("#new-assessment-form", %{
      "assessment" => %{"label" => "Exception", "given_on" => Date.to_iso8601(second.start_date)}
    })
    |> render_submit()

    view |> element("#keep-assessment-sequence") |> render_click()

    assert %{given_on: given_on} =
             Enum.find(
               Assessment.list_assessments(c.scope, c.ctx, first),
               &(&1.label == "Exception")
             )

    assert given_on == second.start_date
    assert Assessment.list_assessments(c.scope, c.ctx, second) == []
  end

  describe "séquence targets and closed entry" do
    test "the choice tells « rien ne manque » from « aucune évaluation »", c do
      {first, second} = overlap_sequences!(c)
      :ok = Assessment.upsert_marks(c.scope, c.a, [%{student_id: c.s1.id, score: Decimal.new(9)}])

      {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks")
      assert has_element?(view, "#choose-sequence-#{first.id}", "rien ne manque")
      assert has_element?(view, "#choose-sequence-#{second.id}", "aucune évaluation")
      refute has_element?(view, "#choose-sequence-#{second.id}", "rien ne manque")
    end

    test "a stale ?seq= says the séquence is unavailable", c do
      {:ok, view, _html} =
        live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?#{[seq: Ash.UUID.generate()]}")

      assert has_element?(view, "#marks-target-unavailable", "Séquence indisponible")
      refute has_element?(view, "#marks-table")
      refute has_element?(view, "#marks-sequence-choice")
      assert has_element?(view, "#seq-tab-#{c.seq.id}")
    end

    test "a stale evaluation says the evaluation is unavailable and keeps the others", c do
      path =
        ~p"/teacher/contexts/#{c.ctx.id}/marks?#{[seq: c.seq.id, assessment: Ash.UUID.generate()]}"

      {:ok, view, _html} = live(c.conn, path)
      assert has_element?(view, "#marks-target-unavailable", "Évaluation indisponible")
      refute has_element?(view, "#marks-target-unavailable", "Séquence ou évaluation")
      assert has_element?(view, "#eval-card-#{c.a.id}")
    end

    test "an explicit link opens a locked séquence read-only, without the choice", c do
      {first, second} = overlap_sequences!(c)
      update_sequence!(c.scope, first, %{entry_deadline: Date.add(first.end_date, 0)})

      {:ok, view, _html} =
        live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{first.id}")

      assert has_element?(view, "#locked-banner")
      refute has_element?(view, "#marks-sequence-choice")
      assert has_element?(view, "input[data-mark-input][data-student='#{c.s1.id}'][disabled]")
      refute has_element?(view, "#new-eval-card")
      assert has_element?(view, "#seq-tab-#{second.id}")
    end

    test "an explicit link opens a séquence whose entry opens later, read-only", c do
      {_first, second} = overlap_sequences!(c)
      tomorrow = Date.add(TeacherAssistant.Academics.Reference.today(), 1)
      update_sequence!(c.scope, second, %{entry_opening_date: tomorrow})

      {:ok, view, _html} =
        live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{second.id}")

      assert has_element?(
               view,
               "#upcoming-banner",
               "Saisie à partir du #{TeacherAssistantWeb.Dates.day_month(tomorrow)}"
             )

      refute has_element?(view, "#marks-sequence-choice")
      refute has_element?(view, "#new-eval-empty")

      html = render_click(view, "new_assessment", %{"assessment" => %{"label" => "X"}})
      assert html =~ "La saisie de cette séquence n&#39;est pas encore ouverte."
      refute html =~ "Séquence verrouillée."
    end

    test "with no open séquence and a locked default, it says why and when entry opens", c do
      {first, second} = overlap_sequences!(c)
      today = TeacherAssistant.Academics.Reference.today()
      update_sequence!(c.scope, first, %{entry_deadline: Date.add(today, -1)})
      update_sequence!(c.scope, second, %{start_date: Date.add(today, 3), entry_deadline: nil})

      {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks")
      assert has_element?(view, "#seq-tab-#{first.id}[aria-current='page']")
      assert has_element?(view, "#locked-banner")
      refute has_element?(view, "#marks-sequence-choice")

      assert has_element?(
               view,
               "#marks-no-open-sequence",
               "La saisie de la séquence #{second.number} ouvre le #{TeacherAssistantWeb.Dates.day_month(Date.add(today, 3))}"
             )

      html = render_click(view, "new_assessment", %{"assessment" => %{"label" => "X"}})
      assert html =~ "Séquence verrouillée."
    end

    test "a mark typed after entry was closed (opening moved later) is refused and says so", c do
      {first, _second} = overlap_sequences!(c)

      {:ok, view, _html} =
        live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{first.id}&assessment=#{c.a.id}")

      refute has_element?(view, "#upcoming-banner")
      tomorrow = Date.add(TeacherAssistant.Academics.Reference.today(), 1)
      update_sequence!(c.scope, first, %{entry_opening_date: tomorrow})

      blur(view, c.s1.id, "12")

      assert Assessment.list_marks(c.scope, c.a) == []
      assert render(view) =~ "La saisie de cette séquence n&#39;est pas encore ouverte."
      assert has_element?(view, "#upcoming-banner")
      assert has_element?(view, "input[data-mark-input][data-student='#{c.s1.id}'][disabled]")
    end

    test "the desktop header names the séquence", c do
      {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{c.seq.id}")
      assert has_element?(view, "#marks-header h1", "Séquence #{c.seq.number}")
    end
  end

  describe "writes from an outdated screen" do
    test "a mark sent for another evaluation is not saved and says so", c do
      {:ok, other} = Assessment.create_assessment(c.scope, c.ctx, c.seq, %{label: "Devoir 2"})

      {:ok, view, _html} =
        live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{c.seq.id}&assessment=#{c.a.id}")

      html =
        render_hook(view, "save_mark", %{
          "assessment" => other.id,
          "student" => c.s1.id,
          "value" => "12"
        })

      assert html =~ "Note non enregistrée : l&#39;évaluation affichée a changé."
      assert Assessment.list_marks(c.scope, c.a) == []
      assert Assessment.list_marks(c.scope, other) == []
    end

    test "an unchanged value from an outdated box says nothing", c do
      {:ok, other} = Assessment.create_assessment(c.scope, c.ctx, c.seq, %{label: "Devoir 2"})

      :ok =
        Assessment.upsert_marks(c.scope, other, [%{student_id: c.s1.id, score: Decimal.new(12)}])

      {:ok, view, _html} =
        live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{c.seq.id}&assessment=#{c.a.id}")

      html =
        render_hook(view, "save_mark", %{
          "assessment" => other.id,
          "student" => c.s1.id,
          "value" => "12"
        })

      refute html =~ "Note non enregistrée"
    end

    test "the keypad ✕ always closes it, even for an outdated evaluation", c do
      {:ok, other} = Assessment.create_assessment(c.scope, c.ctx, c.seq, %{label: "Devoir 2"})

      {:ok, view, _html} =
        live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{c.seq.id}&assessment=#{c.a.id}")

      view |> element("#keypad-open") |> render_click()
      assert has_element?(view, "#marks-keypad")
      assert has_element?(view, "#keypad-sequence", "Séq. #{c.seq.number}")

      html =
        render_hook(view, "keypad_close", %{
          "assessment" => other.id,
          "student" => c.s1.id,
          "value" => "15"
        })

      refute has_element?(view, "#marks-keypad")
      assert html =~ "Note non enregistrée"
      assert Assessment.list_marks(c.scope, other) == []
    end

    test "an absence toggled for another evaluation is not saved and says so", c do
      {:ok, other} = Assessment.create_assessment(c.scope, c.ctx, c.seq, %{label: "Devoir 2"})

      {:ok, view, _html} =
        live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{c.seq.id}&assessment=#{c.a.id}")

      html = render_hook(view, "toggle_absent", %{"assessment" => other.id, "student" => c.s1.id})
      assert html =~ "Note non enregistrée"
      assert Assessment.list_marks(c.scope, other) == []
    end
  end

  describe "date mismatch on a new evaluation" do
    defp submit_dated(view, label, date) do
      view
      |> form("#new-assessment-form", %{"assessment" => %{"label" => label, "given_on" => date}})
      |> render_submit()
    end

    test "a missing date keeps the selected séquence, with no question", c do
      {first, _second} = overlap_sequences!(c)
      {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{first.id}")
      open_new_eval(view)
      submit_dated(view, "Sans date", "")

      refute has_element?(view, "#assessment-date-warning")

      assert Enum.any?(
               Assessment.list_assessments(c.scope, c.ctx, first),
               &(&1.label == "Sans date")
             )
    end

    test "a date in no séquence offers no destination, only keeping this one", c do
      {first, _second} = overlap_sequences!(c)
      outside = Date.add(first.start_date, -40) |> Date.to_iso8601()
      {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{first.id}")
      open_new_eval(view)
      submit_dated(view, "Hors période", outside)

      assert has_element?(view, "#assessment-date-warning[role=status][aria-live=polite]")
      assert has_element?(view, "#assessment-date-warning[phx-mounted]")
      assert has_element?(view, "#assessment-date-warning", "aucune autre séquence")
      refute has_element?(view, "#switch-assessment-sequence")
      assert has_element?(view, "#keep-assessment-sequence")
    end

    test "a date in two séquences at once never picks one", c do
      {first, second} = overlap_sequences!(c)
      today = TeacherAssistant.Academics.Reference.today()
      [_, _, third | _] = Organization.list_sequences(c.scope, c.year)

      update_sequence!(c.scope, third, %{
        start_date: Date.add(today, 5),
        end_date: Date.add(today, 20)
      })

      both = Date.add(today, 7)
      assert Date.compare(both, second.end_date) != :gt

      {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{first.id}")
      open_new_eval(view)
      submit_dated(view, "Ambiguë", Date.to_iso8601(both))

      assert has_element?(view, "#assessment-date-warning", "aucune autre séquence")
      refute has_element?(view, "#switch-assessment-sequence")
    end

    test "a destination whose entry is not open says so instead of offering it", c do
      {first, second} = overlap_sequences!(c)
      tomorrow = Date.add(TeacherAssistant.Academics.Reference.today(), 1)
      update_sequence!(c.scope, second, %{entry_opening_date: tomorrow})

      {:ok, view, _html} = live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{first.id}")
      open_new_eval(view)
      submit_dated(view, "Plus tard", Date.to_iso8601(second.start_date))

      assert has_element?(
               view,
               "#assessment-date-warning",
               "séquence #{second.number}, dont la saisie ouvre le #{TeacherAssistantWeb.Dates.day_month(tomorrow)}"
             )

      refute has_element?(view, "#switch-assessment-sequence")
      assert has_element?(view, "#keep-assessment-sequence")
    end
  end

  defp overlap_sequences!(c) do
    today = TeacherAssistant.Academics.Reference.today()
    [first, second | _] = Organization.list_sequences(c.scope, c.year)

    first =
      update_sequence!(c.scope, first, %{
        start_date: Date.add(today, -20),
        end_date: Date.add(today, -1),
        entry_deadline: Date.add(today, 5)
      })

    second =
      update_sequence!(c.scope, second, %{
        start_date: today,
        end_date: Date.add(today, 10),
        entry_deadline: Date.add(today, 15)
      })

    {first, second}
  end

  defp update_sequence!(scope, sequence, attrs) do
    sequence
    |> Ash.Changeset.for_update(:update, attrs, scope: scope)
    |> Ash.update!()
  end

  test "enters a mark for a student", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    blur(view, s1.id, "15")

    assert [m] = Assessment.list_marks(scope, a)
    assert Decimal.equal?(m.score, Decimal.new("15"))
  end

  test "deletes an assessment created by mistake, while it has no marks", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    scope: scope
  } do
    {:ok, keep} = Assessment.create_assessment(scope, ctx, seq, %{label: "Devoir 2"})

    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    assert view |> element("#delete-assessment") |> render_click() =~ "Évaluation supprimée."
    assert Enum.map(Assessment.list_assessments(scope, ctx, seq), & &1.id) == [keep.id]
    assert has_element?(view, "#marks-table th", "Devoir 2")
  end

  test "no delete once a mark is entered", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    assert has_element?(view, "#delete-assessment")
    blur(view, s1.id, "15")
    refute has_element?(view, "#delete-assessment")

    # A stale page (the button still shown elsewhere) is refused by the server.
    assert render_hook(view, "delete_assessment", %{}) =~ "a déjà des notes"
    assert [_] = Assessment.list_assessments(scope, ctx, seq)
  end

  test "rejects an out-of-range mark with an error and saves nothing", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    blur(view, s1.id, "25")

    assert has_element?(view, "#mark-error-#{s1.id}", "Note entre 0 et 20")
    assert has_element?(view, "input[data-mark-input][data-student='#{s1.id}'][value='25']")
    assert has_element?(view, "#save-state", "1 note à corriger")
    assert Assessment.list_marks(scope, a) == []
  end

  test "accepts a French decimal comma", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    blur(view, s1.id, "13,5")

    assert [m] = Assessment.list_marks(scope, a)
    assert Decimal.equal?(m.score, Decimal.new("13.5"))
  end

  test "rejects a non-numeric mark with an error and saves nothing", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    blur(view, s1.id, "abc")

    assert has_element?(view, "#mark-error-#{s1.id}", "Note entre 0 et 20")
    assert has_element?(view, "input[data-mark-input][data-student='#{s1.id}'][value='abc']")
    assert Assessment.list_marks(scope, a) == []

    # Correcting the cell clears its error.
    blur(view, s1.id, "11")
    refute has_element?(view, "#mark-error-#{s1.id}")
  end

  test "blur with an unchanged value does not write", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    :ok = Assessment.upsert_marks(scope, a, [%{student_id: s1.id, score: Decimal.new(12)}])
    [before] = Assessment.list_marks(scope, a)

    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    blur(view, s1.id, "12,0")
    [after_blur] = Assessment.list_marks(scope, a)
    assert after_blur.updated_at == before.updated_at
    refute has_element?(view, "#save-state", "Enregistré")
  end

  test "each mark input saves on blur", %{conn: conn, ctx: ctx, seq: seq, a: a, s1: s1} do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    assert has_element?(
             view,
             "input[data-mark-input][data-student='#{s1.id}'][phx-blur='save_mark']"
           )

    refute has_element?(view, "#marks-submit")
  end

  test "the absent toggle marks and unmarks", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    view |> element("#absent-#{s1.id}") |> render_click()
    assert [%{status: :absent, score: nil}] = Assessment.list_marks(scope, a)
    assert has_element?(view, "input[data-mark-input][data-student='#{s1.id}'][value='abs']")
    refute has_element?(view, "input[data-mark-input][data-student='#{s1.id}'][disabled]")
    assert has_element?(view, "#mark-appreciation-#{s1.id}", "Absent")

    view |> element("#absent-#{s1.id}") |> render_click()
    refute Enum.any?(Assessment.list_marks(scope, a), &(&1.status == :absent))
  end

  test "an absent box stays editable: clearing it removes the absence", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    view |> element("#absent-#{s1.id}") |> render_click()
    assert [%{status: :absent}] = Assessment.list_marks(scope, a)
    blur(view, s1.id, "")
    assert Assessment.list_marks(scope, a) == []
  end

  test "a saved mark shows its appreciation and « Enregistré »", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    blur(view, s1.id, "15")

    expected =
      TeacherAssistant.Academics.Marks.mention(Decimal.new(15), Assessment.grading_rules(scope))

    assert has_element?(view, "#mark-appreciation-#{s1.id}", expected.label)
    assert has_element?(view, "#save-state", "Enregistré")
  end

  test "a mark under 10/20 shows in red", %{conn: conn, ctx: ctx, seq: seq, a: a, s1: s1} do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    blur(view, s1.id, "8")
    assert has_element?(view, "input[data-mark-input][data-student='#{s1.id}'].text-error")
  end

  test "without ?seq= the current séquence is open, its assessments listed", %{
    conn: conn,
    ctx: ctx
  } do
    {:ok, view, html} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks")

    # The test clock (2025-09-15) is inside the first séquence, where « Devoir 1 » is.
    assert html =~ "Devoir 1"
    assert has_element?(view, "#new-eval-card")
    assert has_element?(view, "#new-eval-chip")
  end

  test "unknown teaching context redirects to /school", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/school"}}} =
             live(conn, ~p"/teacher/contexts/#{Ecto.UUID.generate()}/marks")
  end

  test "each score input has the student name as its accessible label", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    assert has_element?(
             view,
             "input[data-mark-input][data-student='#{s1.id}'][aria-label='#{s1.full_name}']"
           )
  end

  test "shows entry progress and live average preview", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    cg: cg,
    scope: scope
  } do
    {:ok, s2} = Enrollment.add_student(scope, cg, %{full_name: "Beba", sex: :m})

    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    assert has_element?(view, "#marks-progress")

    blur(view, s1.id, "14")
    blur(view, s2.id, "10")

    assert view |> element("#marks-progress") |> render() =~ "2"
    # average preview: (14 + 10) / 2 = 12
    assert view |> element("#marks-average-preview") |> render() =~ "12"
  end

  test "the header carries the séquence tabs; evaluations are chips and cards", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    assert has_element?(view, "#marks-header #seq-tabs")
    assert has_element?(view, "#eval-cards #eval-card-#{a.id}[aria-current='page']", "Devoir 1")
    assert has_element?(view, "#eval-chips #eval-chip-#{a.id}", "/20")
    assert has_element?(view, "#marks-toolbar #eval-menu", "Devoir 1")
    refute has_element?(view, "#marks-table th", "Absent")
  end

  test "creating an assessment in solo mode creates it and selects it", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    scope: scope
  } do
    {:ok, view, _html} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")

    open_new_eval(view)

    view
    |> form("#new-assessment-form", %{"assessment" => %{"label" => "Composition"}})
    |> render_submit()

    assert Enum.any?(Assessment.list_assessments(scope, ctx, seq), &(&1.label == "Composition"))
    # the newly created assessment is now the selected column — its sheet renders
    assert has_element?(view, "#marks-table thead", "Composition")
  end

  test "the assessment date links to that day's read-only roll-call history", c do
    {:ok, view, _} =
      live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{c.seq.id}&assessment=#{c.a.id}")

    refute has_element?(view, "#assessment-roll-calls")
    date = Date.to_iso8601(c.seq.start_date)
    open_new_eval(view)

    view
    |> form("#new-assessment-form", %{
      "assessment" => %{"label" => "Devoir daté", "given_on" => date}
    })
    |> render_submit()

    expected = ~p"/school/courses/#{c.ctx.id}/roll-calls?#{[seq: c.seq.id, date: date]}"
    assert has_element?(view, "#assessment-roll-calls a[href='#{expected}']")
    {:ok, history, _} = live(c.conn, expected)
    assert has_element?(history, "#history-sessions", "Aucun appel enregistré")
    refute has_element?(history, "#history-view-students")
  end

  test "an existing assessment can be dated and its date can be removed", c do
    {:ok, view, _} =
      live(c.conn, ~p"/teacher/contexts/#{c.ctx.id}/marks?seq=#{c.seq.id}&assessment=#{c.a.id}")

    date = Date.to_iso8601(c.seq.start_date)

    for value <- [date, ""] do
      render_click(view, "open_sheet", %{"sheet" => "edit_eval"})

      view
      |> form("#edit-assessment-form", %{
        "edit" => %{"label" => c.a.label, "max_score" => "20", "given_on" => value}
      })
      |> render_submit()

      assert has_element?(view, "#assessment-roll-calls a[data-phx-link='redirect']") ==
               (value != "")
    end
  end

  test "a blank assessment label is rejected and creates nothing", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    scope: scope
  } do
    existing = Assessment.list_assessments(scope, ctx, seq)

    {:ok, view, _html} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")

    open_new_eval(view)

    view
    |> form("#new-assessment-form", %{"assessment" => %{"label" => ""}})
    |> render_submit()

    # {:error, form} branch: nothing persisted, the toolbar form stays put
    assert Assessment.list_assessments(scope, ctx, seq) == existing
    assert has_element?(view, "#new-assessment-form")
  end

  test "the deadline chip names the closing date and the days left", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    days = Date.diff(seq.grade_entry_deadline, TeacherAssistant.Academics.Reference.today())
    assert has_element?(view, "#deadline-chip", "Clôture")
    assert has_element?(view, "#deadline-chip", "J-#{days}")
    assert has_element?(view, "#seq-picker-open", "J-#{days}")
    assert has_element?(view, "#marks-shortcuts", "dès que vous quittez la case")
  end

  test "the course picker lists the teacher's courses, searchable, keeping the séquence", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    scope: scope,
    year: year,
    actor: head
  } do
    other =
      TeacherFixtures.assigned_context_fixture(scope, year, %{
        subject: "Physique",
        level: "4ème",
        teacher: head
      })

    {:ok, view, _} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")
    refute has_element?(view, "#course-sheet")

    view |> element("#course-picker-open") |> render_click()

    assert has_element?(
             view,
             "#course-option-#{other.id}[href='/teacher/contexts/#{other.id}/marks?seq=#{seq.id}']",
             "0 éval."
           )

    # the current course is highlighted, with its séquence progress (0 of 1 mark)
    assert has_element?(view, "#course-option-#{ctx.id}[aria-current='true']", "0/1")

    view |> element("#course-search") |> render_change(%{"q" => "physique"})
    assert has_element?(view, "#course-option-#{other.id}")
    refute has_element?(view, "#course-option-#{ctx.id}")

    view |> element("#course-sheet button[aria-label='Fermer']") |> render_click()
    refute has_element?(view, "#course-sheet")
  end

  test "séquence tabs name their state and switch the séquence", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    scope: scope,
    year: year
  } do
    {:ok, view, _} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")
    assert has_element?(view, "#seq-tab-#{seq.id}", "Séquence #{seq.number} · ouverte")

    [_, seq2 | _] = Organization.list_sequences(scope, year)
    view |> element("#seq-tab-#{seq2.id}") |> render_click()
    assert_patch(view, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq2.id}")
  end

  test "the side panel counts what is left before the deadline", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a
  } do
    {:ok, view, _} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    assert has_element?(view, "#marks-missing", "1 note à saisir avant le")
    assert has_element?(view, "#marks-shortcuts", "Entrée")
  end

  test "the grid carries the shortcuts hook", %{conn: conn, ctx: ctx, seq: seq, a: a} do
    {:ok, view, _} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    assert has_element?(view, "#marks-table[phx-hook$='MarksGrid']")
  end

  defp blur(view, student_id, value),
    do:
      view
      |> element("input[data-mark-input][data-student='#{student_id}']")
      |> render_blur(%{"value" => value})

  defp open_new_eval(view), do: view |> element("#new-eval-card") |> render_click()

  test "on an unverified school a blur that changes nothing flashes nothing", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    operator = TeacherFixtures.admin_user_fixture()
    {:ok, profile} = TeacherAssistant.Accounts.fetch_school_profile(scope)

    {:ok, _} =
      TeacherAssistant.Accounts.reject_school(profile, operator.id, "test", actor: operator)

    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    refute blur(view, s1.id, "") =~ "en attente de vérification"
    assert blur(view, s1.id, "12") =~ "en attente de vérification"
  end

  test "the Absent toggle keeps its label, asks before replacing a mark, links errors", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    refute has_element?(view, "#absent-#{s1.id}[data-confirm]")
    blur(view, s1.id, "14")
    assert has_element?(view, "#absent-#{s1.id}[data-confirm]")

    view |> element("#absent-#{s1.id}") |> render_click()
    assert [%{status: :absent}] = Assessment.list_marks(scope, a)
    assert has_element?(view, "#absent-#{s1.id}", "Retirer l'absence")

    view |> element("#absent-#{s1.id}") |> render_click()
    blur(view, s1.id, "25")

    assert has_element?(
             view,
             "input[data-mark-input][data-student='#{s1.id}'][aria-describedby='mark-error-#{s1.id}']"
           )
  end

  test "switching assessment with an uncorrected cell warns that its text is dropped", %{
    conn: conn,
    ctx: ctx,
    seq: seq,
    a: a,
    s1: s1,
    scope: scope
  } do
    {:ok, other} = Assessment.create_assessment(scope, ctx, seq, %{label: "Devoir 2"})

    {:ok, view, _html} =
      live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

    blur(view, s1.id, "25")
    html = view |> element("#eval-card-#{other.id}") |> render_click()
    assert html =~ "1 note non enregistrée abandonnée"
  end

  describe "APC competence (bulletin v2)" do
    defp apc_on(scope) do
      {:ok, _} =
        Assessment.update_bulletin_settings(scope, %{
          "language" => "by_class",
          "elements" => ["apc", "rank"]
        })
    end

    test "APC on: competence field above the marks and a reminder while empty", %{
      conn: conn,
      ctx: ctx,
      seq: seq,
      scope: scope
    } do
      apc_on(scope)
      {:ok, view, _} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")

      assert has_element?(view, "#sequence-competence")
      assert has_element?(view, "#competence-reminder")

      view
      |> form("#sequence-competence", %{competence: %{text: "Résoudre une équation"}})
      |> render_submit()

      refute has_element?(view, "#competence-reminder")
      assert has_element?(view, "#sequence-competence input[value='Résoudre une équation']")

      assert Assessment.sequence_competences(scope, [ctx.id], [seq.id]) ==
               %{{ctx.id, seq.id} => "Résoudre une équation"}
    end

    test "reminder can be dismissed and marks still save", %{
      conn: conn,
      ctx: ctx,
      seq: seq,
      a: a,
      s1: s1,
      scope: scope
    } do
      apc_on(scope)

      {:ok, view, _} =
        live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}&assessment=#{a.id}")

      view |> element("#competence-reminder button") |> render_click()
      refute has_element?(view, "#competence-reminder")

      blur(view, s1.id, "12")
      assert [_] = Assessment.list_marks(scope, a)
    end

    test "APC off: no competence field", %{conn: conn, ctx: ctx, seq: seq} do
      {:ok, view, _} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")
      refute has_element?(view, "#sequence-competence")
      refute has_element?(view, "#competence-reminder")
      open_new_eval(view)
      refute has_element?(view, "#new-eval-competence")
    end

    test "phones: a banner while the competence is missing, one line once written", %{
      conn: conn,
      ctx: ctx,
      seq: seq,
      scope: scope
    } do
      apc_on(scope)
      {:ok, view, _} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")

      assert has_element?(
               view,
               "#competence-open",
               "Compétence de la séquence #{seq.number} à écrire"
             )

      :ok = Assessment.put_sequence_competence(scope, ctx, seq, "Résoudre une équation")
      {:ok, view, _} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")

      assert has_element?(view, "#competence-open", "Compétence : Résoudre une équation")
    end

    test "« Nouvelle évaluation » asks the séquence's competence while it has none", %{
      conn: conn,
      ctx: ctx,
      seq: seq,
      scope: scope
    } do
      apc_on(scope)
      {:ok, view, _} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")

      open_new_eval(view)
      assert has_element?(view, "#new-eval-competence")

      view
      |> form("#new-assessment-form", %{
        "assessment" => %{"label" => "Devoir 2"},
        "competence" => %{"text" => " Résoudre une équation "}
      })
      |> render_submit()

      assert Enum.any?(Assessment.list_assessments(scope, ctx, seq), &(&1.label == "Devoir 2"))

      assert Assessment.sequence_competences(scope, [ctx.id], [seq.id]) ==
               %{{ctx.id, seq.id} => "Résoudre une équation"}

      # written once for the séquence: the next évaluation does not ask again
      open_new_eval(view)
      refute has_element?(view, "#new-eval-competence")
    end

    test "« Nouvelle évaluation » left without a competence still creates it", %{
      conn: conn,
      ctx: ctx,
      seq: seq,
      scope: scope
    } do
      apc_on(scope)
      {:ok, view, _} = live(conn, ~p"/teacher/contexts/#{ctx.id}/marks?seq=#{seq.id}")

      open_new_eval(view)

      view
      |> form("#new-assessment-form", %{
        "assessment" => %{"label" => "Devoir 2"},
        "competence" => %{"text" => ""}
      })
      |> render_submit()

      assert Enum.any?(Assessment.list_assessments(scope, ctx, seq), &(&1.label == "Devoir 2"))
      assert Assessment.sequence_competences(scope, [ctx.id], [seq.id]) == %{}
    end
  end
end
