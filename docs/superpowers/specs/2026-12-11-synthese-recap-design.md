# « Synthèse des taux de réussite » — recap page (design)

Approved by the user on 2026-12-11. Follows `2026-12-09-synthese-taux-reussite-design.md`.

## Why

A school that uses the synthesis (sections « Industrielle » and « STT ») asked for a small
recap for the whole school: the total of each section, then a « TOTAL GÉNÉRAL » — enrolment
by sex and in number, success rate, general average, highest and lowest average with the
pupil's name.

## Decided

- The recap is its own last page: official header, « Récapitulatif — Synthèse des taux de
  réussite », period and year, a table with the sheets' columns, one line per section
  (labelled with its name, « Autres classes » included), then **TOTAL GÉNÉRAL**; a
  conclusion box and the two signatures, as on the sheets.
- Same figures as the sheets: same period, pass at 10 or more out of pupils with an
  average, general average = mean of the pupils' averages, a pupil who moved class counted
  once.
- Ties: a best or lowest cell lists every pupil at that average, comma-separated — on every
  line of the print (classes, group totals, section totals, recap). A total line lists the
  tied pupils of all its classes, in class order.
- Each sheet's last line is renamed « Total <section> » (« Total Section Industrielle »), so
  « TOTAL GÉNÉRAL » only means the whole school.

## Approaches

- **Computed in `ResultsSynthesis` (chosen):** the recap's school line uses the same
  `total` over every class of every sheet; section lines are the sheets' totals. One place
  owns the rules.
- Summed in the template from the section lines: fine for counts, but the mean and the
  tied names would be computed a second time by other code — two documents could disagree.

## My calls

- No recap page when the school has a single section (it would repeat that sheet's total).
- The recap prints under the first sheet's official header.
