# Synthèse recap page Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a whole-school « Récapitulatif » page to the success-rate synthesis print, list every tied pupil in best/lowest cells, rename each sheet's last line « Total <section> ».

**Architecture:** `ResultsSynthesis.sheets/3` also returns the recap (section totals + a school `total/4` over every printed class), so all figures share one set of rules. The print template renders it as a last sheet.

**Tech Stack:** Elixir, Phoenix 1.8 controller + HEEx, Ash reads, Gettext.

**Spec:** `docs/superpowers/specs/2026-12-11-synthese-recap-design.md`

## Global Constraints

- UI copy in French via gettext; after `MIX_ENV=test mix gettext.extract --merge` fill the English msgstr, leave French empty, clear fuzzy flags.
- Tests run with a distinct `MIX_TEST_PARTITION` (this worktree: `MIX_TEST_PARTITION=31`).
- Never reset the dev DB; stage explicit paths; no merge/push.

## Review Focus

- A school with a single section: no recap page (it would repeat the sheet's total).
- A pupil who moved class: counted once in the school line too.
- « Autres classes » sheet: has its own recap line and is in TOTAL GÉNÉRAL.
- Ties across classes on a total line: names in class (print) order, no duplicates.
- A section whose classes have no average: dashes on its recap line, still counted in effectif.

---

### Task 1: Ties — every tied pupil's name

**Files:**
- Modify: `lib/teacher_assistant/academics/results_synthesis.ex` (`row/3`, `extreme/3`, `total/4`, `names/2`, moduledoc of `sheets/3`)
- Modify: `lib/teacher_assistant_web/controllers/results_synthesis_print_html.ex` (`name/1`)
- Test: `test/teacher_assistant/academics/results_synthesis_test.exs`

**Interfaces:**
- Produces: a row's `best` / `lowest` is `%{average: Decimal.t(), names: [String.t()]}` or nil (replaces `name`).

- [ ] **Step 1: Tests.** In « per class, per group and per section », change to
  `assert eleq.best == %{average: Decimal.new("14.00"), names: ["Élève ELEQ 1 1"]}`,
  `eleq.lowest.names == ["Élève ELEQ 1 2"]`, `group.lowest.names == ["Élève 2nde F3 2"]`.
  New test « ties list every pupil, on class and total lines »: add
  `class!(c.scope, head, c.year, c.seq, "MACO 1", "1ère Année", "MACO", [{:m, 6}, {:f, 6}])`
  (expose `head` from setup), then on the Industrielle sheet: the MACO class line has
  `best.names == lowest.names == ["Élève MACO 1 1", "Élève MACO 1 2"]`, and
  `industrielle.total.lowest.names == ["Élève 2nde F3 2", "Élève MACO 1 1", "Élève MACO 1 2"]`.
- [ ] **Step 2: Run** `MIX_TEST_PARTITION=31 mix test test/teacher_assistant/academics/results_synthesis_test.exs` — FAIL (`name` key).
- [ ] **Step 3: Implement.** `extreme/3` keeps every graded pupil whose average `Decimal.equal?` the max/min; `names/2` fetches all of them. `total/4`: extreme average over the rows' non-nil best/lowest, `names` = the rows' names at that average, in row order, `Enum.uniq`. Template helper `name(%{names: names})` → `Enum.join(names, ", ")`.
- [ ] **Step 4: Run** the test file — PASS.

### Task 2: Recap page + « Total <section> »

**Files:**
- Modify: `lib/teacher_assistant/academics/results_synthesis.ex` (`sheets/3`, `build_sheets/5`, `sheet/4`)
- Modify: `lib/teacher_assistant_web/controllers/results_synthesis_print_controller.ex`
- Modify: `lib/teacher_assistant_web/controllers/results_synthesis_print_html.ex`, `.../results_synthesis_print_html/show.html.heex`
- Test: `test/teacher_assistant/academics/results_synthesis_test.exs`, `test/teacher_assistant_web/live/school/results_synthesis_test.exs`

**Interfaces:**
- Consumes: Task 1's `best`/`lowest` shape.
- Produces: `sheets/3 :: {:ok, %{sheets: [sheet], recap: nil | %{lines: [row], total: row}}} | {:error, :forbidden}`. A section's `total.label` is `"Total <section name>"` (existing msgid `"Total %{group}"`). Recap `lines` = each sheet's total with `label: sheet.name`; recap `total.label` = `gettext("TOTAL GÉNÉRAL")`, computed with `total/4` over every class on every sheet. `recap` is nil when fewer than 2 sheets.

- [ ] **Step 1: Unit tests.** Update callers to `{:ok, %{sheets: [...]}}`. In « per class… »: `industrielle.total.label == "Total Section Industrielle"`, and
  `assert [%{label: "Section Industrielle", t: 5}, %{label: "Section STT", t: 1}] = recap.lines`,
  `assert %{label: "TOTAL GÉNÉRAL", g: 3, f: 3, t: 6, with_average: 4, passed: 2, rate: 50} = recap.total`,
  best `%{names: ["Élève ELEQ 1 1"]}` at 14, lowest `["Élève 2nde F3 2"]` at 6, mean 9.5.
  In « a pupil who moved class… »: `recap.total` has `t: 6, with_average: 3`.
  In « a saved layout wins… »: the « Autres classes » recap line exists and `recap.total.t == 6`.
  New: a saved layout with one section holding `["ELEQ", "F3", "ESF"]` → `recap == nil`.
- [ ] **Step 2: Web test.** In the print test, `"Total général"` → `"Total Enseignement général"` and `refute html =~ "synthesis-recap"`. New test: create a class `Tle C` (level "Tle", serie "C"), save a layout `[Section A: key of c.cg, Section B: "C"]`, GET the print → `html =~ ~s(id="synthesis-recap")`, `"Récapitulatif"`, `"TOTAL GÉNÉRAL"`, `"Total Section A"`, `~s(id="synthesis-conclusion-recap")`.
- [ ] **Step 3: Run** both test files — FAIL.
- [ ] **Step 4: Implement.** `sheet/4` labels its total `"Total %{group}"` with the section name and keeps its class list for `build_sheets` to feed the school `total/4`. Controller assigns `recap` (with `template` of the first sheet's `class_group`). Template: after the sheets, `<section :if={@recap} class="sheet" id="synthesis-recap">` — official header, `h1` « Récapitulatif — Synthèse des taux de réussite », meta, the same table head (extract a `synthesis_table/1` function component in `ResultsSynthesisPrintHTML` taking `rows`, used by sheets and recap), conclusion `synthesis-conclusion-recap`, signatures, printed-on. Recap rows: lines as `{nil, row}` + `{"grand", total}`.
- [ ] **Step 5: Run** both test files — PASS.

### Task 3: Translations, precommit, browser check, commit

- [ ] `MIX_ENV=test mix gettext.extract --merge`; fill English for « TOTAL GÉNÉRAL » (« GRAND TOTAL ») and « Récapitulatif » (« Summary »); clear fuzzy flags; drop nothing else.
- [ ] `MIX_TEST_PARTITION=31 mix precommit` — green, no warnings.
- [ ] Dev server, log in as `censeur@demo.test`, open `/school/results/synthesis/print?period=…` for a trimester: recap page after the sheets, ties joined, A4 print preview fits one page.
- [ ] Commit spec, plan, code, tests, `.po` files by explicit path.
