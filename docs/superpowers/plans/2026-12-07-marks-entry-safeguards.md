# Marks Entry Safeguards Implementation Plan

**Goal**

Let the school decide when marks entry opens and require a deliberate choice
when more than one séquence is accepting marks.

**Architecture**

The server computes the entry window from each séquence. The teacher marks
screen uses that window to offer open séquences and keeps all writes tied to the
assessment the teacher chose. This is the first release of the
[marks-entry and staff corrections design](../specs/2026-12-07-marks-entry-and-staff-corrections-design.md).

**Tech stack**

Elixir, Ash, AshPostgres, Phoenix LiveView, Gettext, and ExUnit.

## Task 1 — Configure and enforce the opening date

**Files**

- `lib/teacher_assistant/academics/sequence.ex`, `lock.ex`, and `calendar_rules.ex`
- `lib/teacher_assistant/organization.ex`
- `lib/teacher_assistant_web/live/school/settings_live.ex`
- `lib/teacher_assistant/academics/assessment/sequence_open.ex` and
  `lib/teacher_assistant/academics/mark/assessment_open.ex`
- `test/teacher_assistant/academics/calendar_rules_test.exs` and
  `test/teacher_assistant/academics/sequence_not_started_test.exs`

- [ ] Add tests for a nil opening date, an opening during the sequence, a date
  before its start, and a date after the effective entry deadline. Assert the
  existing calendar start still answers whether a sequence has started.
  Assert both assessment creation and mark writes fail between calendar start
  and the configured opening. Test the opening and deadline days as inclusive.
- [ ] Add an optional `entry_opening_date` to the Ash Sequence resource.
  Accept it in the calendar update action. Carry it through the proposed
  calendar and validate it against its proposed start and the proposed explicit
  deadline or proposed end plus the school's configured grace days. Use
  `mix ash.codegen --dev` for database changes.
- [ ] Place the field next to **Limite de saisie** in the academic-year
  calendar editor and show the start date as the default when blank. Use the
  existing inline calendar errors and default-date formatting.
- [ ] Add `Lock.entry_opens_on(sequence)` and
  `Lock.entry_not_open?(sequence, today)`. Use Cameroon-local dates for the
  default argument. Extend `Lock.sequence_state/2` to return `:not_open` for
  a started séquence before its configured entry date. Keep `:not_started`
  for the existing calendar rule. Reject assessment and mark writes during
  `:not_open` at their resource validations and reuse current handling of
  closed sequences and existing approved corrections.
- [ ] Run `mix test test/teacher_assistant/academics/calendar_rules_test.exs test/teacher_assistant/academics/sequence_not_started_test.exs test/teacher_assistant/academics/mark_correction_test.exs`.

## Task 2 — Protect the teacher's chosen sequence

**Files**

- `lib/teacher_assistant_web/live/teacher/marks_live.ex`,
  `lib/teacher_assistant_web/live/teacher/marks_components.ex`, and
  `lib/teacher_assistant_web/live/school/my_day_live.ex`
- `test/teacher_assistant_web/live/teacher/marks_live_test.exs`

- [ ] Add LiveView regressions for a generic link with zero, one, and two open
  windows, including when the newer sequence started but entry stays closed.
  Verify an explicit assessment or sequence link opens its actual target,
  a stale assessment ID shows an unavailable message, and delayed autosave
  cannot write into a newly selected assessment.
- [ ] In `MarksLive.handle_params/3`, resolve explicit targets before deriving
  a default. For generic links, filter the year's sequences using the two
  entry-window predicates. Show a picker for multiple open windows, choose
  the single open window directly, and show the calendar default read-only
  if no window is open. Display deadlines and reuse available course progress.
  Remove the implicit calendar `seq` parameter from the generic My Day entry
  link. Keep reminder and resume links explicit.
- [ ] Keep the selected sequence in the URL and label it on desktop and on the
  mobile keypad. Include the assessment identity in grade and absence writes
  and reject events that name another assessment. Keep the existing per-class
  routing for combined courses and reject writes in the unselected state.
- [ ] On evaluation creation, compare a provided `given_on` with the
  calendar sequence dates. Show a mismatch confirmation, keep the form
  values when switching, and validate the chosen sequence at the confirmed
  write. A missing date keeps the selected sequence. Cover switching and
  intentionally keeping the original in the LiveView tests.
- [ ] Run `mix test test/teacher_assistant_web/live/teacher/marks_live_test.exs test/teacher_assistant_web/live/school/sequence_tracking_live_test.exs`
  and `mix precommit`. Update the Gettext catalogues for the new status and
  confirmation text.

## Staff correction and recovery release

The remainder of the approved spec builds on a stable marks-entry workflow.
Start with staff direct entry and single-mark correction, with school-scoped
permissions and a durable reason and audit trail. Build the published-card
approval gate before exposing changes that require independent approval. Then
add atomic move, reverse move, archive, and restore, with stale-preview checks
and existing publication history preserved. Ship each staff action with its
teacher notification. Test that combined course operations commit together,
and that grades and absences survive moves and restoration.
