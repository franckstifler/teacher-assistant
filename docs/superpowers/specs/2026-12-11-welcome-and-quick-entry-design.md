# « Qui êtes-vous ? » after sign-up, and staff « Saisie rapide » — design

Date: 2026-12-11. Approved by the user in conversation ("Yes, both").

## A. « Qui êtes-vous ? » after sign-up

### Why
Many teachers create a school instead of joining theirs. Today a new account with no school
is sent straight to « Créer mon établissement » (`School.DashboardLive` pushes
`/schools/new`), and nothing on that path tells a teacher their school adds them.
Unverified schools cannot enter marks, so these teachers end up stuck in an empty
school and you have to clean up afterwards.

### What
- New page `/welcome` (`Onboarding.WelcomeLive`, in the `:onboarding` live_session next to
  `/schools/new`). A signed-in user who already belongs to a school is sent to `/school`.
- It shows two choices:
  - « Je dirige ou j'administre un établissement » → `/schools/new`.
  - « Je suis enseignant(e) » → the same page with `?as=teacher`. It says « C'est votre
    établissement qui vous ajoute. Donnez ce numéro (ou cette adresse) à votre censeur ou
    à votre proviseur. » Below that:
    - the account's phone, or its e-mail if it has no phone, shown large;
    - a WhatsApp share button (`https://wa.me/?text=…`) with a ready-made message;
    - « J'ai été ajouté(e) », which checks again and goes to `/school` once they belong to
      a school, or says « Pas encore… » if not;
    - a small link « Je dirige un établissement » → `/schools/new`.
- `DashboardLive`: the no-school case pushes `/welcome` instead of `/schools/new`.
- `CreateSchoolLive`: one line above the form, « Vous êtes enseignant(e) ? Ne créez pas
  d'établissement — votre école vous ajoute. », linking to `/welcome?as=teacher`.
- Not changed:
  - `/schools/start` (the landing's « Inscrire mon établissement ») still goes straight
    to `/schools/new`: those visitors said they run a school;
  - invitation links still land on the invitation;
  - the switcher's « Créer un établissement » stays.
- No join code. The user decided the choice screen is enough for now.

## B. « Saisie rapide » — staff types a teacher's paper sheet

### Why
The user, or a censeur, has to type the marks of teachers who hand in paper. The paper is
one class and one subject, with a column per séquence, and the pupils are **not** in
alphabetical order. Today staff can only use « Gestion des notes », which handles one
course, one séquence and one evaluation at a time, behind a request/preview flow. Going
séquence after séquence is too slow.

### Goals
- One screen per class and subject, with pupils as rows and the open séquences as columns.
  Type and it saves.
- Finding a pupil from an out-of-order paper list is fast: type a few letters, type the
  marks, press Entrée, then go to the next name.
- A printable blank sheet in the app's order, so future paper can be typed top to bottom.

### Non-goals
- **Excel import/export.** The user said the paper is mostly handwritten, and the import
  needs two new libraries.
- **Closed or not-yet-open séquences.** These stay in « Gestion des notes », which keeps
  the approval rule for marks already on a published bulletin.
- **Comments and competences.** The teacher still writes those.

### Approaches considered
1. **A new staff grid writing through the normal mark path (chosen).**
   `Assessment.upsert_marks/3` already lets an admin write a mark in an open séquence; the
   `Mark` policy allows the Proviseur/Censeur, and every save is journaled.
2. **Opening the teacher's own marks screen to staff.** It is built for one séquence and
   one evaluation at a time, on a phone, and is scoped to the teacher's own courses.
   Widening it touches the most-used screen for no gain.
3. **Batch requests through « Gestion des notes ».** This means a preview, a reason and
   maybe an approval per séquence. That is safe for corrections, but it is the very
   friction the user wants gone for first entry.

### What
- **Route and module.**
  - Route: `live "/school/quick-entry", School.QuickEntryLive`, with params `?class=<class id>&course=<teaching context id>`.
  - Module: `:notes` in `modules.ex`.
  - Access: `StaffMarks.manage?/1`, i.e. Proviseur/Censeur of a verified school. Anyone
    else is redirected to `/school` with an error flash.
- **Menu.** « Saisie rapide » next to « Gestion des notes » (`spaces.ex`).
- **Link from « Reste à saisir ».**
  - On a course that is not the viewer's own (where « Saisir » is hidden today), a
    manager sees « Saisir à sa place ».
  - It goes to `/school/quick-entry?class=…&course=…`.
- **Pickers.**
  - A class select, then a course select (« Mathématiques — M. X »), from
    `StaffMarks.courses/2`.
  - Changing either one patches the URL.
- **Columns.**
  - One group per séquence of the current year that is open now (`Lock.entry_open?/1`),
    in number order.
  - Each group shows that séquence's active evaluations for this class's course
    (`Assessment.list_assessments/3`), in creation order.
  - With none, there is one placeholder column, « Séquence N ». The first mark typed in it
    creates the evaluation, with label `Séquence N`, the school's default maximum and no
    type:
    - for a combined course, through `Assessment.create_combined_assessment/4`, so
      every member class gets it;
    - otherwise through `Assessment.create_assessment/4`.
  - A column header shows the evaluation's label and « /max ».
- **Read-only columns.**
  - A séquence whose term already has a published bulletin for this class is shown
    read-only, with « Bulletin publié — passer par Gestion des notes » linking to
    `/school/marks-management?class=…&course=…&seq=…`.
  - Closed and not-yet-open séquences are not shown. One line lists them: « Séquences
    fermées : S1, S2 — corrections via Gestion des notes ».
- **Rows.**
  - The class roster today (`Enrollment.list_roster/3`, alphabetical), without the
    pupils exempted from the subject (`Curriculum.exempt_student_ids/2`).
  - Numbered 1…n, the same numbers as the printed sheet.
- **Cells.**
  - Values are typed as on the teacher's screen and parsed by `MarkEntry.parse/1`:
    « 12,5 », « abs », « abj », or blank to remove.
  - A cell saves when it changes, as one `upsert_marks` call for that cell.
  - An unreadable or out-of-range value is refused: the cell turns red, nothing is
    saved, and a message names the pupil.
  - Any other refusal (séquence closed meanwhile, pupil not enrolled on that date) gives
    an error flash, and the cell goes back to the stored value.
- **Name box (the out-of-order paper).**
  - A search field sits above the grid and filters rows by name as you type,
    accent-insensitive and case-insensitive.
  - Entrée in the box focuses the first editable cell of the first visible row.
  - In a cell, Entrée or Tab moves to the next editable cell of the same row. Entrée on
    the row's last editable cell clears the box and puts the cursor back in it.
  - This needs a small JS hook (`QuickEntry`), registered in `app.js`. No inline script.
- **Progress.**
  - Each column header shows « n/N » marks entered.
  - A row with every editable cell filled gets a check.
  - A toggle « Seulement les élèves sans note » hides finished rows.
- **Printed blank sheet, « Fiche de notes ».**
  - `GET /school/quick-entry/print?course=…` prints one course;
    `GET /school/quick-entry/print?class=…` prints every course of the class, one page
    each. Both sit behind the same `manage?` check, mapped to `:notes`.
  - A4 portrait, with the class's official header (`ReportCards.template/2`).
  - Title « Fiche de notes », then class, subject, teacher and year.
  - The same numbered pupil list as the screen, with one empty column per séquence of
    the year (S1…S6) and a « Signature de l'enseignant » line.
  - Buttons on the grid page: « Imprimer la fiche » (this course) and « Fiches de la
    classe » (all courses).

### Constraints
- Writes go only through `Assessment.upsert_marks/3`, `create_assessment/4` and
  `create_combined_assessment/4`. Policies, `AssessmentOpen`, `StudentEnrolled` and the
  journal stay the guard, so nothing is re-checked by hand beyond what the UI needs.
- French UI copy goes through gettext: fill in English, leave French empty, unflag fuzzy.
- Phones: the grid scrolls sideways with the name column sticky, and cells use
  `inputmode="decimal"`. The main use is a desktop, though.

### Left to the builder
- Exact layout and styling (daisyUI, Tableau theme), following `StaffMarksLive` and
  `MarksBacklogLive`.
- How the hook finds the "next" cell (data attributes on inputs).
