defmodule TeacherAssistant.Academics.ResultsSynthesis do
  @moduledoc """
  « Synthèse statistique des taux de réussite » (2026-12-09): the paper form a school
  hands the delegation, one sheet per section. Per class, then per group of classes
  (« Total Génie électrique ») and for the section (« Total Section Industrielle »):
  effectif G/F/T, pupils at 10 or more, success rate, best and lowest average with the
  pupils' names (every one at that average), general average. Then, with several
  sections, a recap page: each section's total and the school's « TOTAL GÉNÉRAL ».

  The pupils and averages are those of « Résultats de l'établissement »
  (`ReportCards.class_pupils/4`, `PassCounts`). The groupings are the school's
  (`SchoolProfile.results_layout`), else `default_layout/1`: a class belongs to the group
  listing its key — its série or filière, else its level (`class_key/1`).
  """
  use Gettext, backend: TeacherAssistantWeb.Gettext

  require Ash.Query

  alias TeacherAssistant.{Accounts, Enrollment, ReportCards, Scope}

  alias TeacherAssistant.Academics.{
    AcademicYear,
    PassCounts,
    SchoolResults,
    SchoolTemplates,
    Student
  }

  # Technical filières by family (confirmed by a technical school's censeur, 2026-12-09),
  # matched on the key's first token (« MACO/MENU » → MACO, « F4-BA » → F4).
  @families [
    {:industrielle, :electrique, ~w(ELEQ F3 F2 ELEC ELT)},
    {:industrielle, :civil, ~w(MACO MENU F4 IB AMEB BOIS EB BA TP)},
    {:industrielle, :mecanique, ~w(MEAU MEFA F1 MA MECA MEMA)},
    {:industrielle, :habillement, ~w(COME IH IHA)},
    {:stt, :tertiaire,
     ~w(ACA ACC AC SES ESCOM CG GESTION G1 G2 G3 COMPTA TCCOM SECRETARIAT STT CF)},
    {:stt, :social, ~w(ESF)}
  ]

  @doc "A class's key in a grouping: its série or filière, else its level."
  def class_key(%{serie: serie}) when is_binary(serie) and serie != "", do: String.trim(serie)
  def class_key(%{level: level}) when is_binary(level), do: String.trim(level)
  def class_key(_class), do: ""

  @doc """
  The school's groupings: the saved ones, else `default_layout/1` of `classes`.
  `[%{name, groups: [%{name, keys}]}]`.
  """
  def layout(%Scope{} = scope, classes) do
    case Accounts.fetch_school_profile(scope) do
      {:ok, %{results_layout: saved}} when is_list(saved) ->
        Enum.map(saved, fn section ->
          %{
            name: section.name,
            groups: Enum.map(section.groups, &%{name: &1.name, keys: &1.keys})
          }
        end)

      _ ->
        default_layout(classes)
    end
  end

  @doc "Whether the school has saved its own groupings."
  def saved?(%Scope{} = scope),
    do:
      match?(
        {:ok, %{results_layout: list}} when is_list(list),
        Accounts.fetch_school_profile(scope)
      )

  @doc """
  The groupings when the school has saved none: technical filières by family (Section
  Industrielle, Section STT), every other class under « Enseignement général » — or one
  section per subsystem in a bilingual school — one group per level in the first cycle
  and per série in the second.
  """
  def default_layout(classes) do
    keyed =
      classes
      |> Enum.sort_by(&SchoolTemplates.class_sort_key/1)
      |> Enum.map(&{class_key(&1), &1})
      |> Enum.reject(&(elem(&1, 0) == ""))

    {technical, general} = Enum.split_with(keyed, fn {key, _} -> family(key) != nil end)

    technical_sections(Enum.uniq_by(technical, &elem(&1, 0))) ++ general_sections(general)
  end

  @doc "The keys of `classes` no group of `layout` lists, in class order."
  def unassigned(layout, classes) do
    known = MapSet.new(for s <- layout, g <- s.groups, k <- g.keys, do: k)

    classes
    |> Enum.sort_by(&SchoolTemplates.class_sort_key/1)
    |> Enum.map(&class_key/1)
    |> Enum.uniq()
    |> Enum.reject(&(&1 == "" or MapSet.member?(known, &1)))
  end

  @doc """
  The sheets for `period` and their recap (`{:ok, %{sheets: sheets, recap: recap}}`, or
  `{:error, :forbidden}` for whoever may not open « Résultats de l'établissement »).

  One sheet per section of the school's layout with classes this year (then « Autres
  classes » for keys no group lists): `[%{name, class_group, lines, total}]`, `lines`
  being `{:class, row}` and `{:total, group_name, row}` (none for a group of one class)
  in print order, `total` the section's (« Total <section> »).

  The recap (2026-12-11), nil for a single sheet: `%{lines, total}`, `lines` each sheet's
  total under the section's name, `total` the whole school's (« TOTAL GÉNÉRAL »).
  A row is `%{label, g, f, t, with_average, passed, rate, best, lowest, mean}`;
  `best` / `lowest` are `%{average, ids, names}` (every pupil at that average) or nil, `rate` whole percent or nil.
  """
  def sheets(%Scope{} = scope, %AcademicYear{} = year, period) do
    if ReportCards.can_publish?(scope) do
      classes = Enrollment.list_class_groups(scope, year)
      {:ok, build(scope, year, classes, period, layout(scope, classes))}
    else
      {:error, :forbidden}
    end
  end

  defp build(scope, year, classes, period, layout) do
    sources = ReportCards.class_pupils(scope, classes, period)
    names = names(scope, sources)

    # A pupil listed in two classes (moved during the period) counts in totals once, with
    # the class they are enrolled in — as on « Résultats de l'établissement ».
    {kept, _unresolved} =
      SchoolResults.unique_pupils(
        scope,
        year,
        for(
          cg <- classes,
          p <- Map.fetch!(sources, cg.id).pupils,
          do: Map.merge(p, %{class_id: cg.id, level: cg.level})
        )
      )

    counted = MapSet.new(kept, &{&1.id, &1.class_id})

    class_rows =
      Map.new(classes, fn cg ->
        {cg.id, row(cg.label, Map.fetch!(sources, cg.id).pupils, names)}
      end)

    by_key =
      classes |> Enum.sort_by(&SchoolTemplates.class_sort_key/1) |> Enum.group_by(&class_key/1)

    others =
      case unassigned(layout, classes) do
        [] ->
          []

        keys ->
          [%{name: gettext("Autres classes"), groups: [%{name: gettext("Autres"), keys: keys}]}]
      end

    sheets =
      (layout ++ others)
      |> Enum.map(&sheet(&1, by_key, {sources, counted}, class_rows))
      |> Enum.reject(&(&1.lines == []))

    %{
      sheets: Enum.map(sheets, &Map.delete(&1, :classes)),
      recap: recap(sheets, {sources, counted}, class_rows)
    }
  end

  # The whole school, from the same pupils and rules as the sheets: one line per
  # section, then « TOTAL GÉNÉRAL ». A single section would only repeat its sheet.
  defp recap(sheets, _sources, _class_rows) when length(sheets) < 2, do: nil

  defp recap(sheets, sources, class_rows) do
    all = sheets |> Enum.flat_map(& &1.classes) |> Enum.uniq_by(& &1.id)

    %{
      lines: Enum.map(sheets, &%{&1.total | label: &1.name}),
      total: total(gettext("TOTAL GÉNÉRAL"), all, sources, class_rows)
    }
  end

  # --- Default layout ---------------------------------------------------------------

  defp family(key) do
    token =
      key |> String.upcase() |> String.split(["/", "-", " ", "_"], trim: true) |> List.first()

    Enum.find(@families, fn {_section, _family, tokens} -> token in tokens end)
  end

  defp technical_sections([]), do: []

  defp technical_sections(keyed) do
    by_family = Enum.group_by(keyed, fn {key, _} -> elem(family(key), 1) end, &elem(&1, 0))

    for section <- [:industrielle, :stt],
        groups =
          for(
            {^section, fam, _} <- @families,
            keys = Map.get(by_family, fam, []),
            keys != [],
            do: %{name: family_name(fam), keys: keys}
          ),
        groups != [],
        do: %{name: section_name(section), groups: groups}
  end

  defp general_sections([]), do: []

  defp general_sections(keyed) do
    subsystems = keyed |> Enum.map(fn {_, cg} -> cg.subsystem end) |> Enum.uniq()

    if length(subsystems) > 1 do
      # A key both subsystems use cannot sit on one sheet: it waits under « À classer ».
      shared =
        keyed
        |> Enum.group_by(&elem(&1, 0), fn {_, cg} -> cg.subsystem end)
        |> Enum.filter(fn {_, subs} -> length(Enum.uniq(subs)) > 1 end)
        |> MapSet.new(&elem(&1, 0))

      for subsystem <- [:francophone, :anglophone],
          keys =
            for({key, %{subsystem: ^subsystem}} <- keyed, key not in shared, uniq: true, do: key),
          keys != [] do
        %{name: section_name(subsystem), groups: Enum.map(keys, &general_group/1)}
      end
    else
      [
        %{
          name: gettext("Enseignement général"),
          groups: keyed |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.map(&general_group/1)
        }
      ]
    end
  end

  defp general_group(key), do: %{name: key, keys: [key]}

  defp section_name(:industrielle), do: gettext("Section Industrielle")
  defp section_name(:stt), do: gettext("Section STT")
  defp section_name(:francophone), do: gettext("Section francophone")
  defp section_name(:anglophone), do: gettext("Section anglophone")

  defp family_name(:electrique), do: gettext("Génie électrique")
  defp family_name(:civil), do: gettext("Génie civil")
  defp family_name(:mecanique), do: gettext("Génie mécanique")
  defp family_name(:habillement), do: gettext("Habillement")
  defp family_name(:tertiaire), do: gettext("Tertiaire")
  defp family_name(:social), do: gettext("Social")

  # --- Figures ----------------------------------------------------------------------

  defp sheet(section, by_key, sources, class_rows) do
    groups =
      for group <- section.groups,
          classes = Enum.flat_map(group.keys, &Map.get(by_key, &1, [])),
          classes != [] do
        {group.name, classes}
      end

    # A group of one class prints no « Total » line: it would repeat the class's.
    lines =
      Enum.flat_map(groups, fn {name, classes} ->
        rows = Enum.map(classes, &{:class, class_rows[&1.id]})

        case classes do
          [_] ->
            rows

          _ ->
            rows ++
              [
                {:total, name,
                 total(gettext("Total %{group}", group: name), classes, sources, class_rows)}
              ]
        end
      end)

    all = Enum.flat_map(groups, &elem(&1, 1))

    %{
      name: section.name,
      class_group: List.first(all),
      lines: lines,
      classes: all,
      total: total(gettext("Total %{group}", group: section.name), all, sources, class_rows)
    }
  end

  # Only the pupils `counted` (once each, in their class of the year); best and lowest
  # are among its classes' own.
  defp total(label, classes, sources, class_rows) do
    rows = Enum.map(classes, &class_rows[&1.id])

    {sources, counted} = sources

    classes
    |> Enum.flat_map(fn cg ->
      for p <- Map.fetch!(sources, cg.id).pupils, MapSet.member?(counted, {p.id, cg.id}), do: p
    end)
    |> row_figures()
    |> Map.merge(%{
      label: label,
      best: rows |> Enum.map(& &1.best) |> tied(&Enum.max_by/3),
      lowest: rows |> Enum.map(& &1.lowest) |> tied(&Enum.min_by/3)
    })
  end

  # The extreme of the classes' own best (or lowest): every pupil at that average, in
  # class order.
  defp tied(extremes, pick) do
    case Enum.reject(extremes, &is_nil/1) do
      [] ->
        nil

      list ->
        %{average: average} = pick.(list, & &1.average, Decimal)

        # A pupil listed in two of the classes (moved) once; two pupils who share a
        # name both.
        {ids, names} =
          for(
            e <- list,
            Decimal.equal?(e.average, average),
            pair <- Enum.zip(e.ids, e.names),
            uniq: true,
            do: pair
          )
          |> Enum.unzip()

        %{average: average, ids: ids, names: names}
    end
  end

  defp row(label, pupils, names) do
    graded = Enum.reject(pupils, &is_nil(&1.average))

    pupils
    |> row_figures()
    |> Map.merge(%{
      label: label,
      best: extreme(graded, &Enum.max_by/3, names),
      lowest: extreme(graded, &Enum.min_by/3, names)
    })
  end

  defp row_figures(pupils) do
    %{all: all, f: f, m: m} = PassCounts.counts(pupils)
    averages = for %{average: %Decimal{} = a} <- pupils, do: a

    %{
      g: m.enrolled,
      f: f.enrolled,
      t: all.enrolled,
      with_average: all.with_average,
      passed: all.passed,
      rate: PassCounts.percent(all),
      mean: mean(averages)
    }
  end

  defp extreme([], _pick, _names), do: nil

  defp extreme(graded, pick, names) do
    pupils = at_extreme(graded, pick)

    %{
      average: hd(pupils).average,
      ids: Enum.map(pupils, & &1.id),
      names: Enum.map(pupils, &Map.get(names, &1.id, ""))
    }
  end

  # Every graded pupil at the best (or lowest) average: ties all print.
  defp at_extreme(graded, pick) do
    %{average: average} = pick.(graded, & &1.average, Decimal)
    Enum.filter(graded, &Decimal.equal?(&1.average, average))
  end

  defp mean([]), do: nil

  defp mean(averages),
    do:
      averages |> Enum.reduce(&Decimal.add/2) |> Decimal.div(length(averages)) |> Decimal.round(2)

  # The names of every class's best and lowest pupils, in one read.
  defp names(scope, sources) do
    ids =
      for %{pupils: pupils} <- Map.values(sources),
          graded = Enum.reject(pupils, &is_nil(&1.average)),
          graded != [],
          pick <- [&Enum.max_by/3, &Enum.min_by/3],
          pupil <- at_extreme(graded, pick),
          uniq: true,
          do: pupil.id

    case ids do
      [] ->
        %{}

      ids ->
        Student
        |> Ash.Query.filter(id in ^ids)
        |> Ash.Query.select([:id, :full_name])
        |> Ash.read!(scope: scope)
        |> Map.new(&{&1.id, &1.full_name})
    end
  end
end
