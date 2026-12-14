# « Heures d'absence » for the whole school — short design

Date: 2026-12-14. Status: for the user's approval.

## Why

The discipline master types each class's bulletin absence hours from a paper sheet, one
sheet per class, with each pupil's total already counted. Today, every class means going
Classes → the class → Vie scolaire → « Heures d'absence au bulletin » → pick the period
→ type → Enregistrer, then back again. That's about 40 trips per séquence at Ngog, and no
screen shows which classes are done.

## Goals

- One place to see, for a period, which classes are typed and which are left.
- Type class after class without going back through the menus.

## Non-goals

- No change to how hours are stored, counted, or printed. The class's source setting
  (roll call / per séquence / per trimester) stays as is.
- A blank box still means « non saisi ». A pupil with no absences gets a 0, as today:
  the bulletin publication checklist and « Bilan des absences » already treat blanks
  that way.
- No overview for form masters. They type their own class from its page, as today.

## Approaches

- **A. Overview page + faster class screen (picked).** A school page lists the classes
  with their status. Each class opens the existing typing screen, which gains « Enregistrer
  et classe suivante » and a return link. There's still only one typing screen.
- **B. One dedicated entry page.** Choose the period and the class at the top, type below,
  and saving moves on without leaving the page. Slightly smoother, but it copies the class
  screen's form, so two screens would need to stay in step.
- **Rejected: every pupil of the school in one list.** Doesn't match one sheet per class,
  and too heavy for old phones.

## Design

1. **Page `/school/absence-hours`, « Heures d'absence ».** It sits in the Vie scolaire
   menu, right after « Bilan des absences ». Conduct managers only
   (`Discipline.can_manage_conduct?/1`), the same as « Bilan des absences ».
2. **Period picker: the year's séquences**, labelled « Séquence 2 (Trimestre 1) ». It
   defaults to the séquence the class screen opens on. *My call:* séquences only, because
   a class typed per trimester can be shown through the séquence's trimester (point 3).
3. **One row per class, grouped by level, in the class list's order:**
   - **Per séquence:** « ✓ » when no pupil is missing a figure, else « 12 / 50 ».
   - **Per trimester:** the same count, for the séquence's trimester, labelled
     « Trimestre 1 ».
   - **Roll call:** greyed out, « appel », with no count.
   - **Count rule:** it comes from `Attendance.typed_absences_missing/3`, the same count
     the publication checklist uses.
   - **Header:** « 31 / 40 classes faites », not counting roll-call classes.
   - **Link:** each typed class opens its typing screen at the matching period.
4. **Class typing screen**, for conduct managers:
   - « Enregistrer et classe suivante » next to « Enregistrer ». It saves, then opens the
     next class in the overview's order that still has missing figures, for the same
     séquence or its trimester. When none is left, it returns to the overview with « Toutes
     les classes sont saisies ». A refused save stays on the page with the red boxes, as
     today.
   - A link « Toutes les classes » back to the overview at the same séquence.
   - **Name box:** a search box like « Saisie rapide »'s, for sheets not in alphabetical
     order. It filters the list without losing typed values (*my call*: hidden rows still
     post their values).
5. **Speed:** the overview reads all rosters and typed figures in a few queries
   (`Enrollment.list_rosters/3` and one read of typed records), not one read per class.

## Left to the builder

The page's layout and styling (daisyUI, phone first), how the name box keeps values, and
the tests (overview counts, next-class order, the last class returning to the overview,
access refused to teachers).
