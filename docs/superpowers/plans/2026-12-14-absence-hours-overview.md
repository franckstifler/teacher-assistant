# « Heures d'absence » overview Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a school page listing every class's typed-absence status for a séquence, and a class typing screen that saves and moves on to the next class.

**Architecture:** two new functions in `TeacherAssistant.Attendance` compute the overview rows and the next class, reading all rosters and typed records in a few queries. The new `School.AbsenceHoursOverviewLive` renders them. The existing `School.AbsenceHoursLive` gains a back link, « Enregistrer et classe suivante » and a name box. Storage, counting and bulletins are unchanged.

**Tech Stack:** Phoenix 1.8 LiveView, Ash 3 (multitenant), daisyUI, gettext FR/EN.

**Spec:** `docs/superpowers/specs/2026-12-14-absence-hours-overview-design.md`

## Global Constraints

- Conduct managers only (`Discipline.can_manage_conduct?/1`) for the overview and the save-and-next button; form masters keep today's screen.
- The page belongs to the « discipline » module (`lib/teacher_assistant/modules.ex`).
- A class is complete when `typed_absences_missing` would be 0: blanks are « non saisi ».
- Roll-call classes (`Attendance.effective_absence_source/2 == :roll_call`) have no count and don't count in « x / y classes faites ».
- Copy in French in templates via `gettext`; after `mix gettext.extract --merge`, fill the EN msgstr and remove every new `fuzzy` flag (guard test).
- Phone first; any flush `sticky bottom-0` footer uses `ta-stickyfoot`.
- Tests with `MIX_TEST_PARTITION=7`; finish with `mix precommit`.

## Review Focus

1. A class typed per trimester while the picked séquence is the 2nd of its trimester: the row counts the trimester, links to `?period=trim:<id>&from=<seq id>`, and « Toutes les classes » returns to that séquence, not the trimester's first.
2. Save-and-next on the last class still missing: returns to the overview with « Toutes les classes sont saisies. », not a loop to the same class.
3. Save-and-next when the save is refused (bad number): stays on the page, red boxes, no navigation.
4. Name box filtering while values are typed but not saved: the hidden rows keep and post their values.
5. A pupil who left before the period's first day is not counted (rosters `on:` the period's first day, like the class screen).

---

### Task 1: Overview data in `Attendance`

**Files:**
- Modify: `lib/teacher_assistant/attendance.ex` (next to `typed_absences_missing/3`)
- Test: `test/teacher_assistant/academics/typed_absence_overview_test.exs` (setup copied from `typed_absence_sheet_test.exs`: a school, default calendar, classes « 6e A » and « 6e B » and « 5e A », pupils)

**Interfaces:**
- Produces:
  - `Attendance.typed_absence_overview(scope, %Sequence{} = seq) :: [row]`. Rows come in `Enrollment.list_class_groups/2` order, one per class of the current year. Each row is `%{class_group: cg, source: :roll_call | :typed_per_sequence | :typed_per_term, period: nil | {:sequence, seq} | {:trimester, term}, missing: non_neg_integer | nil, total: non_neg_integer | nil}`.
    - Roll call: `period`, `missing` and `total` are nil.
    - Per séquence: the period is `{:sequence, seq}`.
    - Per trimester: the period is `{:trimester, term}`, where `term` is the séquence's term from `Organization.list_terms/2`, with its séquences loaded.
  - `Attendance.next_typed_class(scope, %Sequence{} = seq, current_class_group_id) :: row | nil`. It returns the first row after the current class with `missing > 0`, else the first such row before it, else nil. It never returns the current class.

- [ ] **Step 1: Write the failing tests**
  - `"each typed class counts pupils still missing a figure; roll call has no count"`:
    - 6e A is per séquence with 2 pupils, one typed for s1 → `missing: 1, total: 2`.
    - 6e B is roll call → `missing: nil`. Set `:roll_call` with the « appel » module on; without it the class reads as per séquence.
    - For each typed row, `missing` equals `Attendance.typed_absences_missing(scope, cg, row.period)`.
  - `"a class typed per trimester counts the séquence's trimester"`: 5e A per term, with s2 picked → `period == {:trimester, t1}`. The count goes to 0 once `save_typed_absences(scope, cg5, {:trimester, t1}, ...)` has typed every pupil.
  - `"a pupil who left before the séquence is not counted"`: `Enrollment.leave/3` with `left_on` = the year's start → `total` drops by one.
  - `"next_typed_class skips complete classes and wraps"`:
    - With 6e A complete and 5e A missing, the next class from 6e A is 5e A.
    - From 5e A, with 6e A missing again, it wraps to 6e A.
    - When only the current class is missing → nil.
  - `"rows follow the class list order"`: `Enum.map(rows, & &1.class_group.id) == Enum.map(Enrollment.list_class_groups(scope, year), & &1.id)`.

- [ ] **Step 2: Run, expect failures (undefined function)**

Run: `MIX_TEST_PARTITION=7 mix test test/teacher_assistant/academics/typed_absence_overview_test.exs`
Expected: 5 failures, `typed_absence_overview/2 is undefined`.

- [ ] **Step 3: Implement both functions**

How to build them:
- Read the classes once and the terms once. Each class's source comes from `effective_absence_source/2`.
- Get the rosters with `Enrollment.list_rosters(scope, ids, on: date)`, one call per distinct first day: the séquence's start for per-séquence classes, `Organization.period_first_day(scope, {:trimester, term})` for per-term classes. That's at most 2 calls.
- Read the typed records once with `typed_records_by_enrollment/2` over all enrollment ids.
- For each pupil, `missing` is `not TypedAbsences.complete?(records, typed_span(scope, period), rhythm)`, the same rule as `typed_absences_missing/3`.
- `next_typed_class/3` filters `typed_absence_overview/2`.

- [ ] **Step 4: Run, expect 5 passes**

Run: the same command. Expected: `5 tests, 0 failures`.

- [ ] **Step 5: Commit**

```bash
git add lib/teacher_assistant/attendance.ex test/teacher_assistant/academics/typed_absence_overview_test.exs
git commit -m "feat(absences): typed absence overview and next class to type"
```

### Task 2: The « Heures d'absence » school page

**Files:**
- Create: `lib/teacher_assistant_web/live/school/absence_hours_overview_live.ex`
- Modify:
  - `lib/teacher_assistant_web/router.ex`: `live "/school/absence-hours", School.AbsenceHoursOverviewLive, :index`, next to `/school/absence-totals`.
  - `lib/teacher_assistant/modules.ex`: add the module under `discipline:`.
  - `lib/teacher_assistant_web/spaces.ex`: an item `"absence-hours"`, « Heures d'absence », `hero-clock`, `~p"/school/absence-hours"`, right after `absence_totals()` in the surveillant space.
  - `priv/gettext`
- Test: `test/teacher_assistant_web/live/school/absence_hours_overview_live_test.exs`; add the nav id to the surveillant expectation in `test/teacher_assistant_web/spaces_test.exs` if it lists item ids.

**Interfaces:**
- Consumes: `Attendance.typed_absence_overview/2` (Task 1).
- Produces: the URL `/school/absence-hours?seq=<sequence id>`. Each typed class links to `/school/classes/<id>/absence-hours?period=<seq:… | trim:…>&from=<sequence id>`. Task 3 uses this `from`.

- [ ] **Step 1: Write the failing tests** (head user via `register_and_log_in_user`, as in `absence_hours_live_test.exs`)
  - `"lists classes by level with their status and the done count"`:
    - `#overview-done` contains « 1 / 2 » when one of two typed classes is complete.
    - `#overview-row-<id>` shows « ✓ » for the complete class and « 1 / 2 » for the other.
    - A roll-call class shows « appel » and has no link.
  - `"a class row opens its typing screen at the matching period"`: the per-séquence row's link `href` is `"/school/classes/#{id}/absence-hours?period=seq:#{s2.id}&from=#{s2.id}"`; the per-term row's link uses `trim:#{t1.id}`.
  - `"the séquence picker changes the period"`: `render_change` on `#overview-seq-form` with s2 → patched to `?seq=<s2.id>`, rows counted for s2.
  - `"a teacher is refused"`: a `member_scope_fixture` with `roles: [:teacher]` gets `{:error, {:live_redirect, %{to: "/school"}}}`.

- [ ] **Step 2: Run, expect failures (no route)**

Run: `MIX_TEST_PARTITION=7 mix test test/teacher_assistant_web/live/school/absence_hours_overview_live_test.exs`
Expected: 4 failures.

- [ ] **Step 3: Implement the page**
  - **Mount:** like `AbsenceTotalsLive`: needs a current year and `Discipline.can_manage_conduct?/1`, else flash « Access denied. » and redirect to `/school`.
  - **Séquence:** from `?seq=`; the default is `EntryProgress.default_sequence(sequences, Reference.today())`, as in `AbsenceHoursLive`.
  - **Picker:** labels « Séquence 2 (Trimestre 1) ».
  - **Rows:** grouped with `Enum.chunk_by(& &1.class_group.level)`, with headings per level; a per-term row's status is labelled « Trimestre n ».
  - **Header:** « x / y classes faites ».
  - **Empty state:** when the year has no séquence.
  - **Look:** a card list in the style of « Bilan des absences »; phone first.

- [ ] **Step 4: Run, expect 4 passes; then extract gettext and fill EN**

Run: `MIX_TEST_PARTITION=7 mix test test/teacher_assistant_web/live/school/absence_hours_overview_live_test.exs test/teacher_assistant_web/spaces_test.exs && mix gettext.extract --merge`
Expected: all pass. Afterwards, no new `#, fuzzy` lines in `priv/gettext/en/LC_MESSAGES/default.po`.

- [ ] **Step 5: Commit**

```bash
git add lib/teacher_assistant_web/live/school/absence_hours_overview_live.ex lib/teacher_assistant_web/router.ex lib/teacher_assistant/modules.ex lib/teacher_assistant_web/spaces.ex test/teacher_assistant_web/live/school/absence_hours_overview_live_test.exs test/teacher_assistant_web/spaces_test.exs priv/gettext
git commit -m "feat(absences): « Heures d'absence » page for the whole school"
```

### Task 3: Save and next class, back link, name box on the class screen

**Files:**
- Modify: `lib/teacher_assistant_web/live/school/absence_hours_live.ex`, `priv/gettext`
- Test: `test/teacher_assistant_web/live/school/absence_hours_live_test.exs`

**Interfaces:**
- Consumes:
  - `Attendance.next_typed_class/3` (Task 1).
  - The `from` param (Task 2).
- Produces: nothing for later tasks.

**Behaviour:**
- **Overview séquence:** `@overview_seq` is the séquence `from` names. Without `from`, it is the period's séquence, or the trimester's first séquence. It is carried through `select_period` patches.
- **Back link:** `#overview-link` « Toutes les classes » goes to `/school/absence-hours?seq=<overview_seq id>`, for conduct managers only (`@can_set?`).
- **Save-and-next button:** `#typed-absences-save-next` is a second submit button, `name="next" value="1"`, for conduct managers only.
  - On a successful save with `"next" => "1"`, it looks up `next_typed_class(scope, overview_seq, cg.id)`.
  - When there is a next class, it flashes « Heures d'absence enregistrées. » and `push_navigate`s to that class's screen, with its row's period and `from`.
  - When there is none, it flashes « Toutes les classes sont saisies. » and `push_navigate`s to the overview.
  - A refused save behaves as today.
- **Name box:**
  - `#absence-search` is in its own form with `phx-change="search"`, case- and accent-insensitive. Copy `fold/1` from `quick_entry_live.ex` as a private function (Ruling: four private copies already exist; consolidating them is out of scope).
  - Non-matching rows get the `hidden` class but stay in the form.
  - The typing form gets `phx-change="edit"`, which merges `hours` into `@values`, so a re-render keeps the typed text. Inputs use `phx-debounce="300"`.

- [ ] **Step 1: Write the failing tests**
  - `"save and next opens the next class still missing, for the same séquence"`:
    - Set two classes per séquence, cg first in list order.
    - Submit `#typed-absences-form` with every pupil typed and `"next" => "1"` → `assert_redirect` to `/school/classes/#{cg2.id}/absence-hours?period=seq:#{s1.id}&from=#{s1.id}`.
  - `"save and next on the last class returns to the overview"`: every other typed class is complete → redirect to `/school/absence-hours?seq=#{s1.id}`, flash « Toutes les classes sont saisies. ».
  - `"a refused save stays on the page"`: « -2 » with `"next" => "1"` → still on the page, `#hours-error-<id>` present.
  - `"the back link returns to the séquence the overview showed"`: for a per-term class opened with `?period=trim:#{t1.id}&from=#{s2.id}`, the `#overview-link` href is `"/school/absence-hours?seq=#{s2.id}"`.
  - `"the name box hides other pupils but keeps typed values"`:
    - Add a second pupil « Élodie Mba ».
    - `render_change` on `#typed-absences-form` with Awa = « 3 », then `render_change` on the search form with `q: "elo"`.
    - Awa's row has class `hidden` and its input still shows `value="3"`.
  - `"a form master sees neither the back link nor save and next"`.

- [ ] **Step 2: Run, expect the 6 new tests to fail**

Run: `MIX_TEST_PARTITION=7 mix test test/teacher_assistant_web/live/school/absence_hours_live_test.exs`
Expected: the new tests fail; the existing ones pass.

- [ ] **Step 3: Implement the behaviour above**

- [ ] **Step 4: Run the file and gettext**

Run: `MIX_TEST_PARTITION=7 mix test test/teacher_assistant_web/live/school/absence_hours_live_test.exs && mix gettext.extract --merge`
Expected: all pass. Fill the EN strings and remove the new fuzzy flags.

- [ ] **Step 5: Commit**

```bash
git add lib/teacher_assistant_web/live/school/absence_hours_live.ex test/teacher_assistant_web/live/school/absence_hours_live_test.exs priv/gettext
git commit -m "feat(absences): save and next class, back link and name box when typing hours"
```

### Task 4: Precommit and browser check

- [ ] **Step 1:** `MIX_TEST_PARTITION=7 mix precommit` → exit 0, every test passes. If `mix format` moved lines, re-run `mix gettext.extract --merge` and precommit.
- [ ] **Step 2:** On the demo school (dev server on port 4010, signed in as a proviseur or surveillant from the demo seed, since prof@demo.test is a teacher), with two classes set to « par séquence »:
  - open « Heures d'absence » from the Vie scolaire menu;
  - type one class with « Enregistrer et classe suivante »;
  - check the name box on a phone viewport;
  - reset the viewport to desktop and stop the server.
- [ ] **Step 3:** Commit any fixes with explicit paths.
