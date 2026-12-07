# Résultats de l’établissement

Date: 2026-12-07

The censeur can already open **Classes → Résultats** for one class, choose a
séquence, trimester, or school year, and see the class pass rate and girls’ and
boys’ breakdowns. The new report brings those same figures together for the
school, its levels, and its classes.

## Report and access

- Add **Résultats de l’établissement** in the censeur’s **Suivi pédagogique**
  section and the head’s **Pilotage** section. Both roles can see all classes
  in their school. Enforce the role and workspace on direct access as well.
- Use the school’s current academic year on the first release. Offer every
  configured séquence and trimester for that year, plus **Année scolaire**.
  Default to the existing calendar séquence, with the selection in the URL.
  Show an empty state when the school has no academic calendar or classes.
- Show a school total and a table grouped by level, with a subtotal per level
  and one row per class. Keep classes with no computed results visible. Link
  each class to its existing **Résultats** page for the selected period.
- For the total, each level and each class, show overall, girls’, and boys’
  success rates with the number who passed, the number with a computed general
  average, and the number enrolled in the period cohort. Display the counts
  next to the rate, for example **72/100 · 72 %** with **120 inscrits**.
  Include a separate breakdown for unspecified sex if such pupils are present.
  Keep the school-wide view aggregate. Pupil details are available through the
  existing authorized class view.

## Calculations and source

- Use the same general averages and period roster as **Classes → Résultats**.
  A pupil passes at **10/20 or above**, based on the computed general average
  under the school’s existing grading rules. The denominator is the number of
  pupils with a computed general average. Pupils without one are counted in
  **Inscrits** and excluded from the success-rate denominator. Use **—** for a
  rate with no computed averages and show **0 %** when pupils have averages
  but none passed. Label the count **Avec moyenne**, since a pupil can have a
  computed average while some marks are still missing.
- Sum the underlying counts for level and school totals and divide once before
  rounding for display. Apply the same rule within each sex group. Use the
  academic year’s canonical enrolment and the period roster rules. If source
  records present the same pupil in more than one class, count that pupil once
  in each applicable aggregate using the canonical enrolment to resolve the
  class. Surface unresolved records as a data issue instead of publishing a
  misleading total.
- Match the source of each class’s **Résultats** page. Séquence data is live.
  For a trimester or year, use the current published snapshot for each class
  that has one and live figures for the others. Label each row’s source and
  show how many classes are published in the summary so a mixed total is
  visible. Show enrolment counts even if a class has yet to produce results,
  using the class roster on the first day of the selected period.
- Reuse the shared report-card results and roster rules in a server-side report
  query. Build the report from counts and the minimum pupil fields needed to
  derive them. Avoid rendering full report cards or loading unrelated
  guardian, photo, or discipline details. Selecting a period reads the
  school’s matching results using workspace-scoped inputs.

## Verification

- Check censeur and head access, denied access for other roles, and cross-school
  and cross-year period isolation. Check the selected-period links into class
  results.
- Verify figures against **Classes → Résultats** for a séquence, trimester,
  and whole year. Include a published class, a live class, and a class with
  pupils but no results.
- Use unequal class sizes to verify school and level totals, and cover pupils
  on the 10/20 boundary, missing averages, unknown sex, and zero denominators.
  Verify duplicate handling and that historical published figures survive later
  changes to live marks.

## Later reports

- **Résultats par matière et par niveau.** Compare results and grading coverage
  for a subject across parallel classes.
- **Évolution des résultats.** Compare classes or levels across sequences and
  trimesters with each period’s grading coverage.
- **Élèves à suivre.** For class councils, identify pupils with declining
  averages, missing marks, or repeated absences and show the reason for each
  pupil’s inclusion.
