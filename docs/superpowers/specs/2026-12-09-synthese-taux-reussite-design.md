# « Synthèse statistique des taux de réussite » (design)

Approved by the user on 2026-12-09 from the mockup.

## Why

Schools hand the delegation a paper form per section (Ngog-Mapubi, Trimestre 2, 2024/2025):
per class the effectif G/F/T, the pupils at 10 or more, the success rate, the best and the
lowest average with the pupil's name, the class's general average; a total line per group of
filières and a grand total per section; a typed conclusion; two signatures.

## Goals

- One A4 sheet per section, for a trimester or the year (a séquence works too), from the same
  pupils and averages as « Résultats de l'établissement » (`ReportCards.class_pupils/4`).
- Lines: classes of a group, « Total <groupe> », then « Total général » (no « G »/« L » suffix).
- Conclusion typed on the sheet before printing (free text, several lines); signatures
  « Le Responsable de la pédagogie » and « Le Proviseur ».
- Groupings set once per school, kept across years, editable by the head and the censeur.

## Decided

- A class's key is its série/filière, else its level. Groups are lists of keys.
- Default layout when the school has saved none:
  - technical filières by family — Section Industrielle: Génie électrique (ELEQ, F3, F2),
    Génie civil (MACO, MENU, MACO/MENU, F4-BA, F4-TP, bois/ameublement), Génie mécanique
    (MEAU, F1, MA…), Habillement (COME, IH); Section STT: Tertiaire (ACA, ACC, SES, ESCOM, CG,
    GESTION, G1–G3…), Social (ESF);
  - every other class in « Enseignement général » (or « Section francophone » / « Section
    anglophone » when the school has both), one group per level in the first cycle and per
    série in the second.
- A key not in a saved layout prints under « Autres classes » and waits under « À classer »
  in the settings.
- Taux de réussite = pupils at 10 or more ÷ pupils with an average (`PassCounts`). A class
  without averages shows dashes. In a total: best and lowest over all its classes; general
  average = mean of its pupils' averages. Effectif counts every pupil; G/F by sex.
- Access: who may open « Résultats de l'établissement » (`ReportCards.can_publish?/1`).

## Approach

The layout is an embedded list on `SchoolProfile` (`results_layout`, nil = defaults), like
`sanction_points`. A pure module computes the default layout and the sheet's figures; a print
controller renders the sheets; a settings LiveView edits the layout; « Résultats de
l'établissement » links to both.

## My calls

- The conclusion is not saved: typed on the print page (editable box), printed with it.
- The sheet's period is the one chosen on « Résultats de l'établissement ».
- A group of a single class prints no « Total » line (it would repeat the class line).
- The groupings screen lives at `/school/results/groups`; a filière moves by picking its
  group in a list; only empty groups and sections can be deleted; « Revenir aux
  regroupements proposés » clears the saved layout.
