# Competences in « Saisie rapide » Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** an editable APC competence line under each séquence heading of the « Saisie rapide » grid.

**Architecture:** the LiveView reads `Assessment.competences_due/3` per séquence group of the grid (nil when APC is off) and saves through `Assessment.put_sequence_competence/4`. No domain change.

**Tech Stack:** Phoenix LiveView 1.2, Ash 3, daisyUI, gettext FR/EN.

**Spec:** `docs/superpowers/specs/2026-12-14-quick-entry-competences-design.md`

## Global Constraints
- Proviseur/Censeur only (the page already is). APC off → nothing new renders.
- 140 characters max (`SequenceCompetence.text`).
- Gettext: fill EN, remove new fuzzy flags. `MIX_TEST_PARTITION=7`; finish with `mix precommit`.

## Review Focus
1. A combined course: the save reaches every member class (`put_sequence_competence` with the grid's `course`).
2. A published séquence (read-only columns): text shown, no input, a forged event refused.
3. Blur with unchanged text does not write (no churn, no flash).
4. Clearing the text removes the competence.
5. Several open séquences: each input saves to its own séquence.

---

### Task 1: Competence line in the grid head

**Files:** Modify `lib/teacher_assistant_web/live/school/quick_entry_live.ex`, `priv/gettext`; Test `test/teacher_assistant_web/live/school/quick_entry_live_test.exs` (new `describe "APC competences"`, APC switched on with `Assessment.update_bulletin_settings(head, %{"language" => "by_class", "elements" => ["apc", "rank"]})` as in `marks_live_test.exs`).

**Interfaces:** assigns `competences: nil | %{sequence_id => text | nil}` built after each grid load; event `"save_competence"` with `%{"seq" => id, "value" => text}`; element ids `#qe-competence-<seq id>` (input) and `#qe-competence-text-<seq id>` (read-only text).

- [ ] **Step 1: failing tests**
  - `"APC off: no competence line"`: `refute has_element?(view, "#qe-competence-#{c.seq.id}")`.
  - `"APC on: the saved text shows and a blur saves a new one"`: put « Lire un texte » with `Assessment.put_sequence_competence(c.head, c.tc, c.seq, ...)`; the input has `value="Lire un texte"`; `render_blur(element(view, "#qe-competence-#{c.seq.id}"), %{value: "Écrire une lettre"})` → `Assessment.sequence_competences(c.head, [c.tc.id], [c.seq.id])[{c.tc.id, c.seq.id}] == "Écrire une lettre"`.
  - `"an emptied competence is cleared"`: blur with `""` → no entry.
  - `"a published séquence shows the text read-only"`: publish as the existing read-only test does (reuse its setup) → `#qe-competence-text-<id>` present, no `#qe-competence-<id>`; `render_hook(view, "save_competence", %{"seq" => id, "value" => "x"})` changes nothing.
- [ ] **Step 2: run, expect the new tests to fail**
  `MIX_TEST_PARTITION=7 mix test test/teacher_assistant_web/live/school/quick_entry_live_test.exs`
- [ ] **Step 3: implement** — load after each `grid` assign (`handle_params`, `save`) for `groups(grid.columns)`; input `phx-blur="save_competence"` `phx-value-seq`, `maxlength="140"`, Entrée blurs (`phx-keydown` with `phx-key="Enter"` → same event); skip when unchanged; refuse when the group is read-only or the séquence is not in the grid.
- [ ] **Step 4: run, expect all pass; `mix gettext.extract --merge`, fill EN, clear fuzzy**
- [ ] **Step 5: commit** `feat(quick-entry): see and edit each séquence's competence`

### Task 2: Precommit, browser check (demo school with APC switched on and back off), whole-branch review.
