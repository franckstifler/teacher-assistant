# « Reste à saisir » Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One list per teacher and séquence of what is still to enter (pupils without a mark, courses without an evaluation, competence to write), shared by the censeur (copy, print, remind) and the teacher (« Mes cours » card, « Saisir »).

**Architecture:** A domain module `MarksBacklog` builds the list from `EntryProgress.missing_entries/4` over the teacher's courses (`TeacherCourses.list/2`). One LiveView renders it at `/school/reste-a-saisir`, one controller prints it; the tracking page's teacher table and « Mes cours » link to it.

**Tech Stack:** Phoenix 1.8 LiveView, Ash 3, gettext FR/EN, daisyUI/Tailwind v4.

**Spec:** `docs/superpowers/specs/2026-12-09-reste-a-saisir-design.md`

## Global Constraints

- Expected marks exactly as `EntryProgress` counts them (ABS/ABJ entered; exemptions out; departed pupils without a mark not expected).
- Staff = `Organization.can_manage_calendar?(scope)`; anyone else sees only their own list.
- French copy as in the mockup (« Reste à saisir », « notes manquantes », « Aucune évaluation créée », « complet ✓ », « Copier le message », « Imprimer », « Relancer », « Saisir », « Créer », « Voir la liste », « Notes saisies », « Tout est saisi ✓ »); every new msgid gets its English entry, no fuzzy.
- Run tests with `MIX_TEST_PARTITION=7`; stage explicit paths; never reset the dev DB.

## Review Focus

- A teacher opening `?teacher=<someone else>` sees their own list, never the other's.
- A teacher with no course, or a séquence with nothing expected: an empty state, no crash.
- A `seq` id of another school or garbage: falls back to the default séquence.
- Combined course: each member class listed with its own evaluations and pupils.
- Clipboard unavailable (http, old Android): the message is still selectable on screen.

---

### Task 1: `MarksBacklog` domain module

**Files:**
- Create: `lib/teacher_assistant/academics/marks_backlog.ex`
- Test: `test/teacher_assistant/academics/marks_backlog_test.exs`

**Interfaces:**
- Produces:
  - `MarksBacklog.for_teacher(scope, year, seq, teacher :: User.t()) :: %{teacher, sequence, courses: [course], missing: integer, no_assessment: integer, competences: integer}`
  - `course :: %{context_id, class_label, subject, students: integer, competence_missing?: boolean, evaluations: [%{id, label, max_score, missing: [%{id, name}], complete?: boolean}]}` — classes in level order, evaluations by `given_on`/insertion, pupils by name. A combined course gives one `course` per member context.
  - `MarksBacklog.message(backlog, sender_name :: String.t(), sender_role :: String.t() | nil, url :: String.t()) :: String.t()`
  - `MarksBacklog.visible_teacher(scope, teacher_id | nil) :: User.t()` — the asked teacher for staff (a member of the school), else the current user.

- [ ] **Step 1: Failing tests** (fixture: `MarksFixtures.marks_world/0` + a second evaluation):
  - `"lists the pupils without a mark, by evaluation"` — 1 graded, 1 blank → `missing == [%{name: s2}]`, other evaluation `complete?: true`, `backlog.missing == 1`.
  - `"ABS and ABJ count as entered"` — status `:absent` → no missing.
  - `"a course without an evaluation is counted"` — second class course, no assessment → `evaluations == []`, `no_assessment == 1`.
  - `"a combined course is listed class by class"`.
  - `"message lists every evaluation, names and the link"` — asserts lines `"• 6e A Maths – Devoir 1 : <name>"`, `"aucune évaluation créée"`, the url, the sender line `"<name>, Censeur"`; an evaluation with no mark at all reads `"aucune note saisie (N élèves)"`.
  - `"visible_teacher gives a teacher only themselves"`.
- [ ] **Step 2:** Run `MIX_TEST_PARTITION=7 mix test test/teacher_assistant/academics/marks_backlog_test.exs` — FAIL (module undefined).
- [ ] **Step 3:** Implement. Contexts from `TeacherCourses.list(%{scope | current_user: teacher}, seq)` (`contexts`, `competence`); one `EntryProgress.missing_entries/4` call; pupil names in one `Student` read of all missing ids. Message header: « Bonjour <nom>,\nvoici ce qui reste à saisir pour la Séquence N (date limite : <date>) : ».
- [ ] **Step 4:** Tests pass.
- [ ] **Step 5:** Commit.

### Task 2: the list page, print and copy

**Files:**
- Create: `lib/teacher_assistant_web/live/school/marks_backlog_live.ex`, `lib/teacher_assistant_web/controllers/marks_backlog_print_controller.ex`, `.../marks_backlog_print_html.ex`, `.../marks_backlog_print_html/show.html.heex`
- Modify: `lib/teacher_assistant_web/router.ex` (live `/school/reste-a-saisir` next to `/school/courses`; get `/school/reste-a-saisir/print` next to `/school/sequences/print`)
- Test: `test/teacher_assistant_web/live/school/marks_backlog_live_test.exs`, `test/teacher_assistant_web/controllers/marks_backlog_print_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Produces: paths `~p"/school/reste-a-saisir?#{[seq: id, teacher: id]}"` and `.../print?...`; DOM ids `#backlog`, `#backlog-seq-<id>`, `#backlog-course-<context_id>`, `#backlog-eval-<assessment_id>`, `#backlog-copy`, `#backlog-print`, `#backlog-remind`, `#backlog-message`.

- [ ] **Step 1: Failing tests:**
  - teacher sees their list, `#backlog-eval-<id>` names the missing pupil and has a « Saisir » link to `/teacher/contexts/<ctx>/marks?seq=…&assessment=…&missing=1`; no `#backlog-copy`/`#backlog-remind`.
  - teacher with `?teacher=<other>` still sees their own name.
  - censeur with `?teacher=<t>` sees t's list with `#backlog-copy`, `#backlog-print`, `#backlog-remind`; clicking remind sends `Assessment.remind_teachers/4` for t (flash « 1 rappel envoyé. »).
  - two open séquences → two `#backlog-seq-*` switches; unknown `seq` → default séquence.
  - more than 8 missing: 8 names then « et N autres ».
  - print returns 200 with the teacher name and a missing pupil; a teacher printing another's list gets their own.
- [ ] **Step 2:** Run — FAIL.
- [ ] **Step 3:** Implement. Séquences: open ones (`Lock.entry_open?/2`), else `Assessment.default_sequence/2`; `seq` param must be one of the year's. Copy: button `phx-click={JS.dispatch("phx:copy", detail: %{text: @message, status: "backlog-copy-status", success: …, failure: …})}` plus a `<details id="backlog-message">` holding the text (fallback). `<Layouts.app>` wraps the page.
- [ ] **Step 4:** Tests pass.
- [ ] **Step 5:** Commit.

### Task 3: tracking table and reminders lead to the list

**Files:**
- Modify: `lib/teacher_assistant_web/live/school/sequence_tracking_live.ex` (`teacher_rows/2`, `summary/3`, `teacher_table/1`), `lib/teacher_assistant/assessment.ex:383` (reminder link)
- Test: `test/teacher_assistant_web/live/school/sequence_tracking_live_test.exs`, the reminder test in `test/teacher_assistant/`

**Interfaces:** Consumes Task 2's path.

- [ ] **Step 1: Failing tests:** `#teacher-<id>` shows « 3 / 4 » entered/expected and a « Reste » cell « 1 note » / « Tout est saisi ✓ »; the row links to `/school/reste-a-saisir?seq=…&teacher=<id>`; the reminder notification's link is `/school/reste-a-saisir?seq=<id>`.
- [ ] **Step 2:** Run — FAIL.
- [ ] **Step 3:** Implement: `summary/3` adds `entered`, `expected` (sums of cells); column header « Notes saisies » with the meter on entered/expected; « Reste » column: missing marks and courses without evaluation; sort by lagging first, then entered ÷ expected.
- [ ] **Step 4:** Tests pass (update the existing assertions on « Cours commencés » in the teacher table only).
- [ ] **Step 5:** Commit.

### Task 4: « Mes cours » card

**Files:**
- Modify: `lib/teacher_assistant_web/live/school/courses_live.ex`
- Test: `test/teacher_assistant_web/live/school/courses_live_test.exs`

- [ ] **Step 1: Failing test:** with a blank mark in the current séquence, `#backlog-card` reads « 1 note manquante » and links to `/school/reste-a-saisir?seq=<id>`; with everything entered, no card.
- [ ] **Step 2:** Run — FAIL.
- [ ] **Step 3:** Implement from the totals `courses_live` already has (`progress.entered/expected`, `assessments == 0`) — no new query.
- [ ] **Step 4:** Tests pass.
- [ ] **Step 5:** Commit.

### Task 5: finish

- [ ] `MIX_ENV=test mix gettext.extract --merge`, fill English, no fuzzy.
- [ ] Browser check on the demo school (censeur + teacher, desktop and 375 px), dev data untouched.
- [ ] `MIX_TEST_PARTITION=7 mix precommit` green; commit.
