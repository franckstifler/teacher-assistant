# Finishing the 2026-12-07 features — review checklist

Review of the work received on 2026-12-07 (commit 0abfb41): three fresh reviewers, one per
feature, against the specs `2026-12-07-marks-entry-and-staff-corrections-design.md` and
`2026-12-07-school-results-report-design.md`. Full suite green (2830), formatting,
translations and migrations up to date. No Critical finding. Nothing browser-checked yet.

## A. Marks-entry safeguards (opening date, séquence choice)

Core works: opening date, server refusal, picker for 0/1/2+ open séquences, explicit and
stale targets, assessment id on every write, date-mismatch prompt.

- [x] **A1 (Important)** Opening date checked against the effective deadline (end + grace
  days) only in `CalendarRules`; not in the `Sequence :update` action nor the DB check.
  Add a resource validation; recheck when the school's grace days change.
- [x] **A2 (Important)** Other screens ignore the opening date: Mes cours subtitle and
  countdown (`courses_live.ex:169,210`), Ma journée (`my_day_live.ex:239`), marks summary
  « en cours » (`marks_summary_live.ex:147`), bulletin timeline « Ouvertes à partir du »
  (`bulletin_timeline.ex:57`), censeur tracking (`sequence_tracking_live.ex:381`).
- [x] A3 Writes from an outdated screen are dropped silently; keypad ✕ can stay stuck.
- [x] A4 `marks_summary_live.ex:468` passes the calendar default `seq`, skipping the choice.
- [x] A5 Mes cours « compétence manquante » links lost their `seq`.
- [x] A6 Wording: two texts for « not open », « Séquence verrouillée » for not-open,
  unavailable-target text, hidden switch button, « 0 missing » vs « no evaluation ».
- [x] A7 Date-mismatch box: `role="status"`, focus.
- [x] A8 Keypad header third line on 360 px.
- [x] A9 Missing tests: Cameroon-time boundary, stale `?seq=`, save after entry closes,
  explicit link to a locked/not-open séquence, missing/ambiguous date, desktop label,
  settings field and errors, censeur edits the date.

## B. « Gestion des notes » (staff entry, corrections, move, archive, approval)

Core sound: one locked transaction, stale-preview check, authorization in Ash, archived
evaluations excluded everywhere they should be.

- [x] **B1 (Important)** `details` stored as an Erlang term blob: not queryable, breaks on
  key renames. Use a map/jsonb plus real columns (context, séquence, assessment ids).
- [x] **B2 (Important)** `operation`/`status` are bare strings: use `Ash.Type.Enum`.
- [x] **B3 (Important)** A pending request can't be refused or cancelled, can go stale
  forever; approvers aren't told, no menu badge, requester not told the outcome.
- [x] **B4 (Important)** Solo courses with two evaluations of the same label: select shows
  one, pupils listed twice, every action fails with `:conflict`.
- [x] **B5 (Important)** Typed marks lost on « Annuler » or a stale refresh; score errors
  don't name the pupil.
- [x] B6 Course-scoped history reachable from the teacher's notice; history with actor,
  time (Cameroon), class, filters; hide reverse/restore once done.
- [x] B7 Archive: separate confirmation. Restore: grading-impact preview. Link to the
  Bulletins withdraw/republish flow. Notice summary (counts, classes, séquence).
- [x] B8 Smaller: create preview omits « Noté sur »; counts labelled after the change;
  teachers see a staff-only instruction; actor notified of own change; `nil` reported as
  `:already_decided`; conflict copy names the wrong séquence; `Ash.read!` crashes; phone
  rows too tall, long course select.
- [x] B9 Tests: combined move and reversal, create in a locked séquence, stale approval,
  cross-school history, a teacher calling `staff_relocate`, LiveView flows.

## C. Résultats de l'établissement

Figures match Classes → Résultats for séquence, trimester and year; access rules hold.

- [x] **C1 (Important)** Whole published snapshots loaded (guardians, photos, discipline):
  read only roster `{id, sex}` and averages.
- [x] **C2 (Important)** ~5–7 queries per live class, synchronous: ~250 queries for 40
  classes. Batch, and load in the background with a loading state.
- [x] **C3 (Important)** Phone: 672 px table scrolls sideways, row labels scroll away.
- [x] **C4 (Important)** Class-page logic copied instead of shared
  (`ReportCards.results_and_roster/3` from the plan); a published row is never compared
  with the class page in tests.
- [x] C5 Copy: « 72/100 · 72 % » format, « 1 inscrits », prompt option selectable,
  published count shown on séquences, « reçus » vs « admis », half-percent rounding.
- [x] C6 Tests: menu items in `spaces_test`, level subtotals and per-class « — »/« 0 % »
  rendered, mixed published/live summary.

## Everywhere

- [x] Replace the `_dev` migrations (12 Nov, 7 Dec ×2) with final ones (`mix ash.codegen <name>`).
- [x] Browser check, desktop and 360–375 px.
- [x] `mix precommit`, then merge; a push deploys.

## Status (2026-12-07)

All items above done on `review/latest-commits` (A, B, C each finished on its own branch
and merged), final migration `20261207171720`, browser-checked on desktop and 375 px,
final whole-branch review: no Critical. Fixed from it: old keypad script after a deploy,
evaluations editable while entry isn't open yet, « Gestion des notes » hidden for
unverified schools.

## Follow-ups (not blocking)

- Backfill `pupil_results` on publications made before the deploy (one rpc), so the school
  results page stops decoding their whole snapshots.
- Archived evaluations still block removing a course or deleting an evaluation type
  (`curriculum.ex:588`, `AssessmentType.usage_count`).
- [x] Approval rule: a published period now always needs approval (deadline moved or
  not); the school's only head/censeur approves their own request, shown as « sans
  second approbateur » in history and the teacher's notice.
- [x] `Assessment.combined_for` takes the class locks only when a class misses a column.
- eqrcode 0.3.0: glance at one printed bulletin/receipt QR code.
- [x] `teacher_statistics.ex` uses `ReportCards.classes_results_and_roster/4` (and the
  bulletin's roster for its headcount).
- [x] Report cards: a departed student gets a period's card only with a graded mark in
  it (user's choice, 2026-12-07).
- Remove the old-keypad compatibility clause in `marks_live.ex` after a release or two.

