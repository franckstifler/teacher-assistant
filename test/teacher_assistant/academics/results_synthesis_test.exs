defmodule TeacherAssistant.Academics.ResultsSynthesisTest do
  use TeacherAssistant.DataCase, async: true

  alias TeacherAssistant.{
    Accounts,
    Assessment,
    Curriculum,
    Enrollment,
    Organization,
    TeacherFixtures
  }

  alias TeacherAssistant.Academics.ResultsSynthesis

  describe "default_layout/1" do
    test "technical filières go to their family, ESF under STT" do
      classes = [
        cg("ELEQ 1", "1ère Année", "ELEQ"),
        cg("MACO 1", "1ère Année", "MACO"),
        cg("MACO/MENU 2", "2ème Année", "MACO/MENU"),
        cg("2nde F3", "2nde", "F3"),
        cg("1ère F4-BA", "1ère", "F4-BA"),
        cg("ESF 1", "1ère Année", "ESF"),
        cg("GESTION 2", "2ème Année", "GESTION")
      ]

      assert [
               %{
                 name: "Section Industrielle",
                 groups: [
                   %{name: "Génie électrique", keys: ["ELEQ", "F3"]},
                   %{name: "Génie civil", keys: ["MACO", "MACO/MENU", "F4-BA"]}
                 ]
               },
               %{
                 name: "Section STT",
                 groups: [
                   %{name: "Tertiaire", keys: ["GESTION"]},
                   %{name: "Social", keys: ["ESF"]}
                 ]
               }
             ] = ResultsSynthesis.default_layout(classes)
    end

    test "a general school: one group per level, then per série" do
      classes = [
        cg("Tle D", "Terminale", "D"),
        cg("6e A", "6ème", nil),
        cg("6e B", "6ème", nil),
        cg("2nde C", "2nde", "C"),
        cg("1ère C", "1ère", "C")
      ]

      assert [%{name: "Enseignement général", groups: groups}] =
               ResultsSynthesis.default_layout(classes)

      assert Enum.map(groups, & &1.keys) == [["6ème"], ["C"], ["D"]]
    end

    test "a key both subsystems use waits to be placed" do
      classes = [
        cg("2nde TI", "2nde", "TI"),
        %{cg("Lower Sixth TI", "Lower Sixth", "TI") | subsystem: :anglophone},
        %{cg("Form 1", "Form 1", nil) | subsystem: :anglophone}
      ]

      layout = ResultsSynthesis.default_layout(classes)
      assert [%{name: "Section anglophone", groups: [%{keys: ["Form 1"]}]}] = layout
      assert ResultsSynthesis.unassigned(layout, classes) == ["TI"]
    end

    test "a bilingual school: one section per subsystem" do
      classes = [cg("6e A", "6ème", nil), %{cg("Form 1", "Form 1", nil) | subsystem: :anglophone}]

      assert [
               %{name: "Section francophone", groups: [%{keys: ["6ème"]}]},
               %{name: "Section anglophone", groups: [%{keys: ["Form 1"]}]}
             ] = ResultsSynthesis.default_layout(classes)
    end
  end

  describe "sheets/3" do
    setup do
      %{scope: scope, head_user: head} = TeacherFixtures.school_fixture()
      :ok = TeacherFixtures.verify_school!(scope)

      {:ok, year} =
        Organization.create_academic_year(scope, %{
          name: "Année synthèse",
          start_date: ~D[2025-09-08],
          end_date: ~D[2026-07-31],
          active: true
        })

      :ok = Organization.build_default_calendar(scope, year)
      [term | _] = Organization.list_terms(scope, year)
      [seq | _] = term.sequences

      a = class!(scope, head, year, seq, "ELEQ 1", "1ère Année", "ELEQ", [{:f, 14}, {:m, 8}])
      b = class!(scope, head, year, seq, "2nde F3", "2nde", "F3", [{:m, 10}, {:m, 6}, {:f, nil}])
      e = class!(scope, head, year, seq, "ESF 1", "1ère Année", "ESF", [{:f, nil}])

      %{scope: scope, head: head, year: year, term: term, seq: seq, a: a, b: b, e: e}
    end

    test "per class, per group and per section", c do
      assert {:ok, %{sheets: [industrielle, stt], recap: recap}} = sheets(c)

      assert industrielle.name == "Section Industrielle"

      assert [{:class, eleq}, {:class, f3}, {:total, "Génie électrique", group}] =
               industrielle.lines

      assert %{label: "ELEQ 1", g: 1, f: 1, t: 2, with_average: 2, passed: 1, rate: 50} = eleq
      assert %{average: %Decimal{} = top, names: ["Élève ELEQ 1 1"]} = eleq.best
      assert Decimal.equal?(top, 14)
      assert eleq.lowest.names == ["Élève ELEQ 1 2"]
      assert Decimal.equal?(eleq.mean, 11)

      assert %{t: 3, g: 2, f: 1, with_average: 2, passed: 1, rate: 50} = f3

      assert %{label: "Total Génie électrique", t: 5, with_average: 4, passed: 2, rate: 50} =
               group

      assert Decimal.equal?(group.best.average, 14)
      assert Decimal.equal?(group.lowest.average, 6)
      assert group.lowest.names == ["Élève 2nde F3 2"]
      assert Decimal.equal?(group.mean, Decimal.new("9.5"))
      assert industrielle.total.label == "Total Section Industrielle"
      assert industrielle.total.t == 5

      # A class without any average: dashes, out of the rate. Alone in its group: no
      # « Total Social » repeating it.
      assert [{:class, esf}] = stt.lines
      assert %{t: 1, with_average: 0, rate: nil, best: nil, lowest: nil, mean: nil} = esf

      # The recap: each section's total under its name, then the whole school.
      assert [%{label: "Section Industrielle", t: 5}, %{label: "Section STT", t: 1}] =
               recap.lines

      assert %{label: "TOTAL GÉNÉRAL", g: 3, f: 3, t: 6, with_average: 4, passed: 2, rate: 50} =
               recap.total

      assert %{average: %Decimal{} = best, names: ["Élève ELEQ 1 1"]} = recap.total.best
      assert Decimal.equal?(best, 14)
      assert recap.total.lowest.names == ["Élève 2nde F3 2"]
      assert Decimal.equal?(recap.total.lowest.average, 6)
      assert Decimal.equal?(recap.total.mean, Decimal.new("9.5"))
    end

    test "a school with a single section prints no recap", c do
      {:ok, _} =
        Accounts.update_results_layout(c.scope, [
          %{name: "Tout", groups: [%{name: "G", keys: ["ELEQ", "F3", "ESF"]}]}
        ])

      assert {:ok, %{sheets: [%{name: "Tout"}], recap: nil}} = sheets(c)
    end

    test "ties list every pupil, on class and total lines", c do
      class!(c.scope, c.head, c.year, c.seq, "MACO 1", "1ère Année", "MACO", [{:m, 6}, {:f, 6}])

      assert {:ok, %{sheets: [industrielle | _], recap: recap}} = sheets(c)

      maco =
        Enum.find_value(industrielle.lines, fn
          {:class, %{label: "MACO 1"} = r} -> r
          _ -> nil
        end)

      assert maco.best.names == ["Élève MACO 1 1", "Élève MACO 1 2"]
      assert maco.lowest.names == ["Élève MACO 1 1", "Élève MACO 1 2"]

      assert industrielle.total.lowest.names ==
               ["Élève 2nde F3 2", "Élève MACO 1 1", "Élève MACO 1 2"]

      assert recap.total.lowest.names ==
               ["Élève 2nde F3 2", "Élève MACO 1 1", "Élève MACO 1 2"]
    end

    test "two pupils with the same name both print on a total line", c do
      class!(c.scope, c.head, c.year, c.seq, "MACO 1", "1ère Année", "MACO", [
        {:m, 6, "Élève 2nde F3 2"}
      ])

      assert {:ok, %{sheets: [industrielle | _], recap: recap}} = sheets(c)
      assert industrielle.total.lowest.names == ["Élève 2nde F3 2", "Élève 2nde F3 2"]
      assert recap.total.lowest.names == ["Élève 2nde F3 2", "Élève 2nde F3 2"]
    end

    test "a saved layout wins; a key it misses prints under « Autres classes »", c do
      {:ok, _} =
        Accounts.update_results_layout(c.scope, [
          %{name: "Section A", groups: [%{name: "Électricité", keys: ["ELEQ", "F3"]}]}
        ])

      assert {:ok, %{sheets: [a, others], recap: recap}} = sheets(c)
      assert a.name == "Section A"
      assert [{:class, _}, {:class, _}, {:total, "Électricité", _}] = a.lines
      assert others.name == "Autres classes"
      assert [{:class, %{label: "ESF 1"}}] = others.lines
      assert [%{label: "Section A"}, %{label: "Autres classes", t: 1}] = recap.lines
      assert recap.total.t == 6

      assert ResultsSynthesis.unassigned(
               ResultsSynthesis.layout(c.scope, Enrollment.list_class_groups(c.scope, c.year)),
               Enrollment.list_class_groups(c.scope, c.year)
             ) == ["ESF"]
    end

    test "a pupil who moved class counts once in totals, in the class of the year", c do
      {:ok, _} = TeacherFixtures.publish_trimester(c.scope, c.a, c.term)
      # The ELEQ pupil with 14 moves to 2nde F3 (no mark there yet).
      entry =
        Enum.find(
          Enrollment.list_roster(c.scope, c.a),
          &(&1.student.full_name == "Élève ELEQ 1 1")
        )

      {:ok, _} = Enrollment.transfer(c.scope, entry.enrollment, c.b)

      assert {:ok, %{sheets: [industrielle | _], recap: recap}} =
               ResultsSynthesis.sheets(c.scope, c.year, {:trimester, c.term})

      {:total, _, group} = List.last(industrielle.lines)
      # 8, 10, 6 with an average; the moved pupil once, without one (as on
      # « Résultats de l'établissement »).
      assert %{t: 5, with_average: 3, passed: 1, rate: 33} = group
      assert industrielle.total.t == 5
      # The whole school: the moved pupil once too, ESF's pupil without an average.
      assert %{t: 6, with_average: 3, passed: 1} = recap.total
    end

    test "an emptied layout stays empty: every class prints under « Autres classes »", c do
      {:ok, _} = Accounts.update_results_layout(c.scope, [])
      assert ResultsSynthesis.saved?(c.scope)
      assert {:ok, %{sheets: [%{name: "Autres classes"}], recap: nil}} = sheets(c)
    end

    test "the censeur may read it and save the groups, a teacher neither", c do
      censeur = TeacherFixtures.member_scope_fixture(c.scope, %{roles: [:vice_principal]})
      teacher = TeacherFixtures.member_scope_fixture(c.scope)

      assert {:ok, _} = ResultsSynthesis.sheets(censeur, c.year, {:sequence, c.seq})
      assert {:error, :forbidden} = ResultsSynthesis.sheets(teacher, c.year, {:sequence, c.seq})

      layout = [%{name: "S", groups: [%{name: "G", keys: ["ELEQ"]}]}]
      assert {:ok, _} = Accounts.update_results_layout(censeur, layout)
      assert {:error, %Ash.Error.Forbidden{}} = Accounts.update_results_layout(teacher, layout)
    end
  end

  defp sheets(c), do: ResultsSynthesis.sheets(c.scope, c.year, {:sequence, c.seq})

  defp cg(label, level, serie),
    do: %{label: label, level: level, serie: serie, subsystem: :francophone}

  defp class!(scope, head, year, seq, label, level, serie, entries) do
    {:ok, class} =
      Enrollment.create_class_group(scope, year, %{label: label, level: level, serie: serie})

    {:ok, context} = Curriculum.assign_teacher(scope, class, head, %{subject: "Mathématiques"})
    {:ok, assessment} = Assessment.create_assessment(scope, context, seq, %{label: "Devoir 1"})

    for {entry, i} <- Enum.with_index(entries, 1) do
      {sex, score, name} =
        case entry do
          {sex, score} -> {sex, score, "Élève #{label} #{i}"}
          named -> named
        end

      {:ok, student} = Enrollment.add_student(scope, class, %{full_name: name, sex: sex})

      if score,
        do:
          :ok =
            Assessment.upsert_marks(scope, assessment, [
              %{student_id: student.id, score: Decimal.new(score)}
            ])
    end

    class
  end
end
