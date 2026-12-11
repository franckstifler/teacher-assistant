# « Qui êtes-vous ? » + « Saisie rapide » Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop teachers from creating schools by mistake, and let staff type a class × subject paper sheet for every open séquence on one screen, with a printable blank sheet.

**Architecture:**
- A new onboarding LiveView `/welcome` replaces the dashboard's no-school redirect.
- A domain module `Academics.QuickEntry` builds the grid and saves one cell through the existing `Assessment` write functions. `School.QuickEntryLive` and a JS hook drive it.
- A print controller renders the blank « Fiche de notes ».

**Tech Stack:** Phoenix 1.8 LiveView, Ash 3, gettext, daisyUI.

**Spec:** `docs/superpowers/specs/2026-12-11-welcome-and-quick-entry-design.md`

## Global Constraints
- Worktree `.claude/worktrees/compassionate-kirch-541646`, run tests with `MIX_TEST_PARTITION=7`. Stage explicit paths and never use `commit -a`. Never reset the dev DB.
- Every new LiveView/controller action is mapped in `lib/teacher_assistant/modules.ex`: QuickEntry → `:notes`. WelcomeLive is not school-scoped, so check how `CreateSchoolLive` is treated and do the same.
- UI copy is French gettext msgids. Run `MIX_TEST_PARTITION=7 MIX_ENV=test mix gettext.extract --merge`, fill English, leave French msgstr empty, and remove new fuzzy flags.
- Templates start with `<Layouts.app flash={@flash} current_scope={@current_scope} …>`. No inline `<script>`; hooks go in `assets/js/hooks/` and are registered in `app.js`.
- Marks are written only via `Assessment.upsert_marks/3`, `Assessment.create_assessment/4` and `Assessment.create_combined_assessment/4`.
- Finish with `mix precommit`.

## Review Focus
1. A séquence that closes while the page is open: the save is refused, an error flash is shown, and the cell goes back to the stored value. Test this in Task 2 with a frozen clock past the deadline.
2. Two placeholder saves in a row for the same séquence must create one evaluation, not two. The grid re-reads after each create. Test in Task 2.
3. A combined course: the placeholder creates evaluations for every member class, and rows show only this class. Test in Task 2.
4. A teacher, or a censeur of an unverified school, opening `/school/quick-entry` or the print is redirected. Test in Tasks 3 and 4.
5. A user who already has a school opening `/welcome` goes to `/school`. Test in Task 1.

---

### Task 1: `/welcome` choice page

**Files:**
- Create: `lib/teacher_assistant_web/live/onboarding/welcome_live.ex`
- Modify:
  - `router.ex`: the `:onboarding` live_session gets `live "/welcome", Onboarding.WelcomeLive`
  - `live/school/dashboard_live.ex:44`: `[] ->` pushes `~p"/welcome"`
  - `live/onboarding/create_school_live.ex`: the teacher line above the form
  - `modules.ex`, if needed
- Test: `test/teacher_assistant_web/live/onboarding/welcome_live_test.exs`

**Interfaces:** Produces the route `/welcome` and `/welcome?as=teacher`.

- [ ] **Step 1: Write the failing tests.**
  - A user with no school opening `/school` is redirected to `/welcome`, and the page has `#welcome-head` and `#welcome-teacher`.
  - Clicking `#welcome-teacher` patches to `?as=teacher` and shows `#welcome-identity` with the user's phone (or e-mail when there is no phone). `#welcome-whatsapp` has an href starting with `https://wa.me/?text=`.
  - `#welcome-head` navigates to `/schools/new`.
  - `#welcome-check` with still no school shows « Pas encore » and stays. After the user is added to a workspace (fixture), `#welcome-check` redirects to `/school`.
  - A user who already belongs to a school mounting `/welcome` is redirected to `/school`.
  - `/schools/new` has `#create-school-teacher-hint` linking to `/welcome?as=teacher`.
- [ ] **Step 2: Run them.** `MIX_TEST_PARTITION=7 mix test test/teacher_assistant_web/live/onboarding/welcome_live_test.exs` fails.
- [ ] **Step 3: Implement.**
  - Mount: `Organization.list_workspaces_for(%Scope{current_user: user})` returning `[_ | _]` → `push_navigate("/school")`.
  - `handle_params` sets `@as` (`"teacher"` or nil).
  - The WhatsApp text is « Bonjour, merci de m'ajouter à notre établissement sur Scolaka : <phone|email> », URI-encoded.
  - The layout follows `CreateSchoolLive`.
- [ ] **Step 4: Run the tests** and the existing dashboard and create-school tests: `mix test test/teacher_assistant_web/live/onboarding test/teacher_assistant_web/live/school/dashboard_live_test.exs`. They pass. Fix any test that expected `/schools/new` from the dashboard.
- [ ] **Step 5: Commit** with `feat(onboarding): « Qui êtes-vous ? » after sign-up — teachers are told their school adds them`.

### Task 2: `Academics.QuickEntry` (grid + save)

**Files:**
- Create: `lib/teacher_assistant/academics/quick_entry.ex`
- Test: `test/teacher_assistant/academics/quick_entry_test.exs`

**Interfaces (Produces):**
- `grid(scope, course_id) :: {:ok, grid} | {:error, :forbidden | :invalid}`. The grid is:
  `%{course: %TeachingContext{class_group, teacher}, combined?: boolean, columns: [column], closed: [%Sequence{}], rows: [row]}`
  - A `column` is `%{key: String.t(), sequence: %Sequence{}, assessment: %Assessment{} | nil, label: String.t(), max: Decimal.t(), read_only?: boolean, filled: non_neg_integer}`.
    - `key` is the assessment id, or `"new:" <> sequence.id` for a placeholder.
    - `read_only?` is true when the class has a published bulletin for the séquence's term (or one with a nil term_id), using the same filter as `StaffMarks.publications/5`.
  - A `row` is `%{number: pos_integer, student: %Student{}, values: %{key => String.t()}}`, with values from `MarkEntry.format/2` and `""` when there is no mark.
  - Columns cover séquences from `Organization.list_sequences(scope, year)` where `Lock.entry_open?/1` holds. `closed` lists the others.
  - Rows come from `Enrollment.list_roster(scope, class_group)` minus `Curriculum.exempt_student_ids(scope, course)`.
- `save(scope, course_id, key, student_id, raw) :: {:ok, grid} | {:error, :unreadable | :out_of_range | :read_only | :forbidden | :invalid | term}`
  - Parse with `MarkEntry.parse/1`: `:blank` → score nil, `:absent`/`:excused` → status, `{:graded, d}` → score.
  - A placeholder key first finds an assessment labelled `Séquence N` in that séquence, otherwise creates it: `create_combined_assessment` when `course.combined_course_id` is set (load the `CombinedCourse` the way `marks_live.ex` does), else `create_assessment`, with `%{label: "Séquence #{n}"}` and the default max via `ApplyDefaults`.
  - Then `Assessment.upsert_marks(scope, assessment, [%{student_id: id, score: s, status: st}])`.
  - Returns the rebuilt grid.
  - Access: `StaffMarks.manage?/1` or `{:error, :forbidden}`. The course must be in the current year with a class.

- [ ] **Step 1: Write the failing tests.** Use the fixtures from `test/teacher_assistant/academics/staff_marks_test.exs` (censeur, verified school, class, course, séquences, `Reference` clock frozen as in the existing marks tests).
  - "columns are the open séquences; closed ones are listed apart": two séquences, one past its deadline. `columns` has one sequence and `closed` has the other.
  - "a séquence without evaluation gives one placeholder « Séquence N »": `key` starts with `"new:"` and `assessment == nil`.
  - "saving into a placeholder creates one evaluation, a second save reuses it": two saves for two pupils, then `Assessment.list_assessments` has exactly 1 with label `"Séquence 1"` and 2 marks.
  - "a combined course creates the evaluation for every member class": `list_assessments` for each member context has 1.
  - "« 12,5 », « abs », blank": the value becomes `"12,5"`, then `"abs"`, then `""`, and the mark is deleted.
  - "out of range and unreadable are refused, nothing written": `"25"` → `{:error, :out_of_range}`, `"x"` → `{:error, :unreadable}`.
  - "a published bulletin makes the séquence read-only": `read_only?: true`, and save → `{:error, :read_only}`.
  - "the séquence closes between grid and save": move the clock past the deadline, then save → `{:error, _}` with no mark.
  - "exempt pupils are left out; rows numbered in name order".
  - "a teacher, and a censeur of an unverified school, get :forbidden".
- [ ] **Step 2: Run them.** `MIX_TEST_PARTITION=7 mix test test/teacher_assistant/academics/quick_entry_test.exs` fails.
- [ ] **Step 3: Implement** in `quick_entry.ex`. Use a single marks read per grid (`Mark :for_assessments` with every column's assessment ids).
- [ ] **Step 4: Run them.** They pass.
- [ ] **Step 5: Commit** with `feat(saisie-rapide): grid and cell save for staff`.

### Task 3: `School.QuickEntryLive` + hook + entry points

**Files:**
- Create:
  - `lib/teacher_assistant_web/live/school/quick_entry_live.ex`
  - `assets/js/hooks/quick_entry.js`
- Modify:
  - `assets/js/app.js`: register the hook
  - `router.ex`: next to `/school/marks-management`
  - `modules.ex`: `W.School.QuickEntryLive` in the `:notes` list
  - `spaces.ex`: `quick_entry/0` item « Saisie rapide », icon `hero-table-cells`, placed wherever `staff_marks/1` is used
  - `live/school/marks_backlog_live.ex`: « Saisir à sa place » when `not @own?` and the viewer can manage
- Test: `test/teacher_assistant_web/live/school/quick_entry_live_test.exs`

**Interfaces:**
- Consumes: `QuickEntry.grid/2` and `QuickEntry.save/5`, plus `StaffMarks.courses/2`.
- Produces: element ids used by the tests:
  - `#quick-entry-class`, `#quick-entry-course`, `#quick-entry-search`, `#quick-entry-grid`, `#quick-entry-missing-only`, `#quick-entry-print`, `#quick-entry-print-class`
  - `#qe-row-<student_id>`
  - cell inputs `#qe-cell-<student_id>-<key>`
  - column headers `#qe-col-<key>`
  - `#quick-entry-closed`

- [ ] **Step 1: Write the failing tests.**
  - The censeur opens `/school/quick-entry`, picks a class and then a course, and the URL is patched with `class` and `course`.
  - Typing « 12,5 » in a cell (`render_change` on the cell form, event `save`) stores the mark. The header shows `1/N`.
  - « 25 » shows the cell error and stores nothing.
  - Search « awa » leaves only the matching rows (accent-insensitive: « Élodie » matches « elo »).
  - The missing-only toggle hides finished rows.
  - `#quick-entry-closed` lists the closed séquences with a link to `/school/marks-management`.
  - A teacher is redirected to `/school`.
  - On « Reste à saisir », the censeur viewing another teacher's course sees `Saisir à sa place` linking to `/school/quick-entry?class=…&course=…`.
- [ ] **Step 2: Run them.** They fail.
- [ ] **Step 3: Implement.**
  - Each cell is its own small form (`phx-change="save"` with `phx-debounce="blur"`) carrying `key` and `student`.
  - Filtering happens on the server: a `search` assign, normalised with the same accent-folding the app already uses for name search (grep `normalize`/`fold` in `lib/teacher_assistant`; reuse it).
  - The hook handles Entrée and Tab. In the search box, Entrée focuses the first `[data-qe-cell]` of the first visible row. In a cell, it goes to the next `[data-qe-cell]` in the row (`data-qe-row`). On the last one, it clears and focuses the search and pushes `search` with `""`.
  - The name column is sticky and the grid scrolls sideways (`overflow-x-auto`).
- [ ] **Step 4: Run them.** They pass. Also run `marks_backlog_live` tests.
- [ ] **Step 5: Commit** with `feat(saisie-rapide): staff screen, menu entry, link from Reste à saisir`.

### Task 4: « Fiche de notes » print

**Files:**
- Create:
  - `lib/teacher_assistant_web/controllers/quick_entry_print_controller.ex`
  - `quick_entry_print_html.ex`
  - `quick_entry_print_html/show.html.heex`
- Modify:
  - `router.ex`: `get "/school/quick-entry/print"`, in the same scope as the other `/print` routes
  - `modules.ex`: `{W.QuickEntryPrintController, :show} => :notes`
- Test: `test/teacher_assistant_web/controllers/quick_entry_print_controller_test.exs`

**Interfaces:** Consumes `StaffMarks.courses/2`, `Enrollment.list_roster/3`, `Curriculum.exempt_student_ids/2`, `Organization.list_sequences/2` and `ReportCards.template/2`. Model it on `class_list_print_controller.ex`, `results_synthesis_print_controller.ex` and their templates.

- [ ] **Step 1: Write the failing tests.**
  - `?course=` renders « Fiche de notes », the subject, the teacher, the numbered pupils in name order without exempt pupils, and one header per séquence (`S1`…`Sn`).
  - `?class=` renders one `.sheet` per course of the class.
  - A teacher is redirected. An unknown or foreign id redirects to `/school/quick-entry` with a flash.
- [ ] **Step 2: Run them.** They fail.
- [ ] **Step 3: Implement.** A4 portrait with a page break per sheet. Empty mark cells tall enough to write in (about 7 mm). « Signature de l'enseignant » at the bottom.
- [ ] **Step 4: Run them.** They pass.
- [ ] **Step 5: Commit** with `feat(saisie-rapide): printable blank « Fiche de notes »`.

### Task 5: Translations, precommit, browser check
- [ ] Run `MIX_TEST_PARTITION=7 MIX_ENV=test mix gettext.extract --merge`. Fill English for the new msgids, leave French empty, unflag the new fuzzy entries, and run the gettext guard test.
- [ ] Run `MIX_TEST_PARTITION=7 mix precommit`. Everything passes.
- [ ] Browser check on the dev server (port 4010), demo school, as censeur@demo.test:
  - the grid: search, Entrée flow, placeholder creation, read-only column;
  - the print;
  - `/welcome` with a fresh account, on a phone width too.
- [ ] Commit with `chore: translations for saisie rapide and welcome`.
