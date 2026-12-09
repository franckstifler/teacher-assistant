defmodule TeacherAssistant.Academics.MarksBacklogTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.Academics.MarksBacklog
  alias TeacherAssistant.{Assessment, Curriculum, Enrollment, Organization}
  alias TeacherAssistant.TeacherFixtures

  setup do
    head = TeacherFixtures.user_fixture()

    {:ok, school} =
      Organization.create_school(%TeacherAssistant.Scope{current_user: head}, %{name: "Lycée R"})

    scope = school_scope(head, school)
    :ok = TeacherFixtures.verify_school!(scope)

    {:ok, year} =
      Organization.create_academic_year(scope, %{
        name: "2025-2026",
        start_date: ~D[2025-09-08],
        end_date: ~D[2026-07-31],
        active: true
      })

    :ok = Organization.build_default_calendar(scope, year)
    seq = scope |> Organization.list_sequences(year) |> List.first()

    {:ok, cg} = Enrollment.create_class_group(scope, year, %{label: "6e A", level: "6ème"})
    {:ok, cg2} = Enrollment.create_class_group(scope, year, %{label: "5e B", level: "5ème"})

    {:ok, awa} = Enrollment.add_student(scope, cg, %{full_name: "Awa Mballa", sex: :f})
    {:ok, bob} = Enrollment.add_student(scope, cg, %{full_name: "Bob Ekani", sex: :m})
    {:ok, _dina} = Enrollment.add_student(scope, cg2, %{full_name: "Dina Kouam", sex: :f})

    teacher_scope = TeacherFixtures.member_scope_fixture(scope)
    teacher = teacher_scope.current_user

    {:ok, tc} = Curriculum.assign_teacher(scope, cg, teacher, %{subject: "Maths"})
    {:ok, tc2} = Curriculum.assign_teacher(scope, cg2, teacher, %{subject: "Maths"})
    {:ok, _} = Curriculum.assign_teacher(scope, cg2, head, %{subject: "Anglais"})

    {:ok, devoir} = Assessment.create_assessment(scope, tc, seq, %{label: "Devoir 1"})
    {:ok, interro} = Assessment.create_assessment(scope, tc, seq, %{label: "Interro 1"})

    %{
      head: scope,
      teacher_scope: teacher_scope,
      teacher: teacher,
      year: year,
      seq: seq,
      tc: tc,
      tc2: tc2,
      devoir: devoir,
      interro: interro,
      awa: awa,
      bob: bob
    }
  end

  defp mark(ctx, assessment, student, entry \\ %{score: Decimal.new(12)}) do
    :ok = Assessment.upsert_marks(ctx.head, assessment, [Map.put(entry, :student_id, student.id)])
  end

  defp backlog(ctx, scope \\ nil),
    do: MarksBacklog.for_teacher(scope || ctx.head, ctx.year, ctx.seq, ctx.teacher)

  defp evaluation(backlog, assessment) do
    backlog.courses
    |> Enum.flat_map(& &1.evaluations)
    |> Enum.find(&(&1.id == assessment.id))
  end

  test "lists the pupils without a mark, by evaluation", ctx do
    mark(ctx, ctx.devoir, ctx.awa)
    mark(ctx, ctx.interro, ctx.awa)
    mark(ctx, ctx.interro, ctx.bob)

    backlog = backlog(ctx)

    assert Enum.map(backlog.courses, &{&1.class_label, &1.subject}) == [
             {"6e A", "Maths"},
             {"5e B", "Maths"}
           ]

    assert %{missing: [%{name: "Bob Ekani"}], complete?: false} = evaluation(backlog, ctx.devoir)
    assert %{missing: [], complete?: true} = evaluation(backlog, ctx.interro)
    assert backlog.missing == 1
  end

  test "ABS and ABJ count as entered", ctx do
    for a <- [ctx.devoir, ctx.interro] do
      mark(ctx, a, ctx.awa, %{status: :absent})
      mark(ctx, a, ctx.bob, %{status: :excused})
    end

    assert backlog(ctx).missing == 0
  end

  test "a course without an evaluation is counted", ctx do
    backlog = backlog(ctx)
    course = Enum.find(backlog.courses, &(&1.context_id == ctx.tc2.id))

    assert course.evaluations == []
    assert course.students == 1
    assert backlog.no_assessment == 1
    refute MarksBacklog.done?(backlog)
  end

  test "the teacher's own scope reads the same list", ctx do
    mark(ctx, ctx.devoir, ctx.awa)
    assert backlog(ctx, ctx.teacher_scope).missing == backlog(ctx).missing
  end

  test "message lists every evaluation, names and the link", ctx do
    mark(ctx, ctx.devoir, ctx.awa)

    message =
      MarksBacklog.message(backlog(ctx), "Paul Abena", "Censeur", "https://x.test/reste")

    assert message =~ "voici ce qui reste à saisir pour la Séquence 1"
    assert message =~ "• 6e A Maths – Devoir 1 : Bob Ekani"
    assert message =~ "• 6e A Maths – Interro 1 : aucune note saisie (2 élèves)"
    assert message =~ "• 5e B Maths : aucune évaluation créée"
    assert message =~ "https://x.test/reste"
    assert String.ends_with?(message, "Paul Abena, Censeur")
  end

  test "visible_teacher gives staff the asked teacher, a teacher only themselves", ctx do
    assert MarksBacklog.visible_teacher(ctx.head, ctx.teacher.id).id == ctx.teacher.id
    assert MarksBacklog.visible_teacher(ctx.head, nil).id == ctx.head.current_user.id
    assert MarksBacklog.visible_teacher(ctx.head, "garbage").id == ctx.head.current_user.id

    head_id = ctx.head.current_user.id
    assert MarksBacklog.visible_teacher(ctx.teacher_scope, head_id).id == ctx.teacher.id
  end
end
