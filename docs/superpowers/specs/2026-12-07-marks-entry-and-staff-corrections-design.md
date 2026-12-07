# Marks entry and staff corrections

Date: 2026-12-07

Teachers can finish grading one séquence after the next one begins. Today a general
marks link defaults to the calendar séquence, even if both séquences accept marks.
A censeur or head of school can review a teacher's locked-mark correction request.
The marks screen itself is restricted to assigned courses, and the existing
deletion flow refuses evaluations with marks or recorded absences.

## Opening mark entry

- Give each séquence an optional school-wide mark-entry opening date in the academic-year calendar editor, next to **Limite de saisie**,
  editable by the censeur and head. With no date configured, entry opens on the
  séquence start date, including for existing schools and séquences. An opening
  date must fall between the calendar start and the effective entry deadline,
  inclusive. Use Cameroon school dates and enforce the window on the server.
- Keep the calendar start and current séquence independent of this setting. Before
  entry opens, show **Saisie à partir du [date]** and make the marks sheet read-only.
  The censeur or head can bring the opening date forward to today once the
  séquence has started. Teachers can finish the preceding séquence until its own
  entry deadline. Keep the deadline day open.
- On a general marks link, show a choice before enabling entry when two or more
  séquences are open. List each open séquence, its entry deadline, and missing
  marks for this course where the count is available. With one open séquence,
  open it directly. With none, show the calendar default in read-only mode and
  explain why entry is unavailable.
- Keep a chosen séquence in the URL and show it next to the course and evaluation
  in both the desktop grid and mobile keypad. An intentional link to a specific
  séquence or evaluation opens that target directly using its current entry state.
  Treat links that merely pass the calendar default as general entry links.
  For an invalid or stale target, show the selection state or a clear unavailable
  message. Never redirect a pending mark write to another séquence or evaluation.
- When creating an evaluation, use its assessment date, if provided, to detect a
  mismatch with the selected calendar séquence. Offer to switch when the date maps
  unambiguously to another séquence. Preserve the form details and recheck the
  destination's entry window. Teachers can confirm an intentional exception in
  the original séquence. A missing or ambiguous date never chooses a destination.

## Gestion des notes

Add an admin-only screen under **Censorat**. The censeur and head of school can
choose any teaching assignment in their school, including another teacher's.
Require explicit class, subject, séquence, and evaluation context before accepting
changes. Display the assigned teacher and keep the staff member's identity on
each action. Enforce roles, school boundaries, and academic-year restrictions
in the action itself. Preserve the existing teacher-request workflow.

### Enter and correct marks

- Staff can create an evaluation for an eligible course, enter missing marks and
  absences, and correct or clear individual entries. Reuse the existing roster,
  score limits, and combined-course rules. Show the planned changes and require
  a reason before applying them. A closed séquence uses the staff correction
  workflow rather than a general unlock.
- Preserve the existing mark journal and record each staff action with the actor,
  time, reason, affected evaluation and pupils, and before-and-after values.
  Apply a batch in one transaction. If the affected data changed after the
  preview, show the conflict and require a fresh review before writing.

### Move an evaluation

- Allow staff to move an evaluation and all its marks and absences to another
  séquence in the same academic year and course. Show the source, destination,
  evaluation date, affected classes, and counts of marks and absences before
  confirmation. Keep assessment IDs and their journals. Move every member of a
  combined evaluation in one transaction.
- Block an occupied destination for the same logical evaluation and flag a roster
  mismatch or pending correction that would make the move unsafe. Never overwrite,
  merge, or silently drop marks. Offer a reverse move from history using the same
  preview, validation, and approval rules.

### Archive and restore an evaluation

- Offer **Archiver l’évaluation** for an evaluation with or without marks. Preview
  the title, class, subject, séquence, teacher, and counts of marks and absences.
  Require a reason and a separate confirmation. For a combined evaluation, preview
  and archive all member assessments in one operation.
- Retain the assessment, marks, absences, and history. Archived assessments are
  read-only and excluded from active grades, completeness counts, statistics, and
  new report-card calculations. Stale marks screens must reject edits to an
  archived assessment. Apply the same pending-correction check as for moving.
- Provide **Restaurer** in the archive and in action history. Show the original
  destination and grading impact before confirmation. If another evaluation
  would conflict, keep the archive intact and explain the conflict. Restoration
  reactivates the same assessment and entries.

## Published report cards and notifications

- After an affected séquence's entry deadline, a staff action that changes the
  underlying results of an issued report card requires approval from a different
  censeur or head. Include both source and destination when moving an evaluation.
  Show the affected classes and published periods in the preview. Treat affected
  annual and trimester results as in scope. Recheck the data, entry window, and
  publication state when applying the approval.
- Published report cards are immutable snapshots. A committed correction updates
  live results. Staff can use the existing withdrawal and republication workflow
  to issue a revised card and retain the original in publication history. Show
  any affected published cards and the republication step to staff. A request
  awaiting approval leaves marks and published cards untouched.
- Notify the assigned teacher after a committed staff action, including creation,
  entry, correction, move, reversal, archive, and restoration. Group the notice
  by action and teacher. Include the actor, change summary, reason, and a link to
  course-scoped history. Keep individual pupil results in the authenticated
  history. A failed transaction sends no notice. Use the current in-app
  notification system with retry protection against duplicate notices.

## Verification

- Cover the calendar start, configured opening, overlapping windows, last
  permitted entry day, and closed sequences in Cameroon time. Check both general
  links and direct links, desktop and mobile, and a form or mark save after its
  sequence or evaluation state changes.
- Verify school and role boundaries, ordinary teacher entry, and the existing
  teacher-request flow. Exercise staff mark entry and corrections, stale previews,
  conflicts, combined evaluation moves and archive/restore operations, and
  preservation of marks, absences, and journal entries.
- Check active results, missing-mark counts, and report-card computations before
  and after a move, archive, or restore. Verify publication snapshots and
  independent approval, and check that only successful actions notify the
  relevant teachers.
