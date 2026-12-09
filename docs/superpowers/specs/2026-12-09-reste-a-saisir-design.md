# « Reste à saisir » — what a teacher still has to enter (design)

Approved by the user on 2026-12-09 from the mockup (approach A).

## Why

A censeur cannot tell a teacher exactly which pupils and evaluations are still without
a mark, and a teacher cannot see in one place what is left across their courses. The
tracking page's teacher bar counts « cours commencés », so a course with one mark
looks done.

## Goals

- One list per teacher and séquence: course (class · subject) → evaluation → names of
  the pupils still without a mark; « complet ✓ » evaluations; courses with no
  evaluation; the APC competence still to write where one is due.
- The same list for the censeur (any teacher) and for the teacher (themselves only).
- Censeur: copy it as a ready-to-send message (WhatsApp), print it (A4), send
  « Relancer » that links the teacher to it.
- Teacher: a card at the top of « Mes cours » with the totals and « Voir la liste »;
  « Saisir » on an evaluation opens the marks page on its missing pupils; « Créer »
  on a course without an evaluation opens its marks page.
- Suivi → par enseignant: « Notes saisies » (entered / expected, %) instead of
  « Cours commencés », a « Reste » column, rows open the teacher's list.

## Non-goals

- No change to how expected marks are counted (`EntryProgress`: the class on the
  séquence's first day minus exemptions; ABS/ABJ count as entered; departed pupils
  without a mark are not expected).
- The par classe / par matière / par élève views are unchanged.
- No new notification kind.

## Approach

A (chosen over in-place expansion and printed slips): one domain function builds the
list from `EntryProgress.missing_entries/4` over the teacher's courses
(`TeacherCourses.list/2` with the teacher as current user), one LiveView shows it at
`/school/reste-a-saisir?seq=…[&teacher=…]`, one controller prints it.

## Decided

- Access: staff who may open Suivi des séquences (`Organization.can_manage_calendar?`)
  see any teacher's list; anyone else sees only their own (`teacher` ignored).
- Séquence: the `seq` asked, else the open séquence(s) (a switch when two are open),
  else the calendar's default.
- « Relancer » (existing reminders) links to the list instead of one course's marks.

## My calls (correct me)

- Names: every missing pupil is listed; on screen a class with more than 8 shows 8 and
  « et N autres » expands the rest; the message and the print list them all, except
  when nobody in the evaluation has a mark yet: « aucune note saisie (N élèves) ».
- The message ends with the sender's name and their role in the school
  (« Censeur », « Proviseur »…).
- A combined course is listed class by class (each class's own evaluations).
- The subject table keeps « Cours commencés » for now.
