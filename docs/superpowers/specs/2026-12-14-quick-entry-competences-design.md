# Competences in « Saisie rapide » — short design

Date: 2026-12-14. Status: approved by the user in chat (« Competences only »).

## Why
When the Proviseur or Censeur types a teacher's paper sheet in « Saisie rapide », the
séquence's APC competence (one text per course and séquence, printed on the report
card) can only be written from the teacher's marks page. Staff want to see and fix it
in the same grid, for faster updates.

## Goals / non-goals
- See each open séquence's competence in the grid and edit it in place.
- No change to how competences are stored or printed; no change for teachers.
- Nothing shows when the school's report card has no APC element.

## Approaches
- **Picked: a line under each « Séquence n » heading** with the text (or « Compétence à
  écrire »), edited in place, saved on blur/Entrée.
- Rejected: a separate competences page per class (another screen to visit, the
  opposite of « faster »).
- Rejected: a drawer per séquence (extra taps for a 140-character line).

## Design
1. When APC is on (`Assessment.competences_due/3` is not nil), the grid head gets one
   cell per séquence group, under its heading: a text input (140 characters max,
   placeholder « Compétence à écrire ») holding the saved text, with a warning tint while
   empty.
2. Saving goes through `Assessment.put_sequence_competence/4` with the grid's course, so a
   combined course updates every member class, exactly as on the teacher's page. Empty
   text clears it. Saved on blur and on Entrée; unchanged text saves nothing; a short
   « Compétence enregistrée » confirmation, an error flash on refusal.
3. A séquence whose report cards are published (its columns are read-only) shows the
   text without an input.
4. My calls: saving a competence notifies no one (the teacher sees it on their page);
   the « Compétence à écrire » warning never blocks typing marks.

## Left to the builder
Exact markup and styling (daisyUI, phone first), tests: APC off shows nothing; APC on
shows the saved text; typing saves (and clears); a combined course saves for every
class; a published séquence is read-only.
