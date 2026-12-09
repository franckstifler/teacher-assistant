# Synthèse des taux de réussite Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** One A4 sheet per section with per-class, per-group and per-section success figures, from a per-school grouping of filières/levels.

**Architecture:** Embedded `results_layout` on `SchoolProfile`; pure module `ResultsSynthesis` (default layout, figures); print controller; settings LiveView; links from `SchoolResultsLive`.

**Spec:** `docs/superpowers/specs/2026-12-09-synthese-taux-reussite-design.md`

## Global Constraints

- Figures from `ReportCards.class_pupils/4` and `PassCounts` (pass mark 10, whole-percent rounding).
- Access `ReportCards.can_publish?/1`; layout edits by `:admin` axis (head, censeur).
- Migration via `mix ash.codegen`; never reset the dev DB; `MIX_TEST_PARTITION=7`.

## Review Focus

- A saved layout missing a key present this year → class still printed (« Autres classes »).
- A class with no averages → dashes, out of the rate and the averages.
- A pupil enrolled in two classes → counted once in totals.
- Empty school (no classes / no séquence) → no crash, redirect or empty state.
- A teacher (non-admin) opening the print or settings URL → redirected.

### Task 1: layout storage + `ResultsSynthesis.layout/2`, `default_layout/1`
- Embedded `Accounts.ResultsSection {name, groups: [ResultsGroup {name, keys}]}`; `SchoolProfile.results_layout {:array, ResultsSection}`; action `:update_results_layout` (policy admin axis); `Accounts.update_results_layout/2`.
- `ResultsSynthesis.class_key/1`, `default_layout/1` (rules in the spec), `layout/2` (saved or default), `unassigned/2`.
- Tests: technical defaults (ELEQ+F3 → Génie électrique; MACO, MENU → Génie civil; ESF → STT Social); general first cycle by level, second by série; bilingual → two sections; saved layout round-trips; missing key → unassigned.

### Task 2: `ResultsSynthesis.sheets(scope, year, period)`
- Per section: rows `[{:class, row} | {:total, group_name, row} ]` + grand total; row = `%{label, g, f, t, passed, with_average, rate, best: {avg, name}|nil, lowest, mean}`.
- Tests: counts, rate, best/lowest names, totals over classes, class without averages, pupil in two classes counted once.

### Task 3: print + settings + links
- `GET /school/results/synthesis/print?period=` → `ResultsSynthesisPrintController` (A4, page break per section, editable conclusion, signatures).
- `live /school/settings/results-groups` → `School.ResultsLayoutLive`: move a key to a group (select), rename/add group & section, delete empty group, reset to defaults.
- `SchoolResultsLive`: « Imprimer la synthèse par section » (current period) + « Regroupements ».
- Router modules map: `:notes`. Tests for each.

### Task 4: finish — gettext (en filled, no fuzzy), browser check on the demo school, precommit, commit.
