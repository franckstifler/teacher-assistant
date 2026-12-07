# School Results Report Implementation Plan

**Goal**

Give the censeur and head of school one results page for the current academic
year, with pass rates by séquence, trimester, and year.

**Architecture**

A school-scoped report service derives exact counts from the class results and
their corresponding rosters. A LiveView renders the requested period,
publication status, and links back to individual class results.

**Tech stack**

Elixir, Ash, Phoenix LiveView, Gettext, and ExUnit.

## Global constraints

- Follow the [approved design](../specs/2026-12-07-school-results-report-design.md).
- Use the existing 10/20 threshold and period grading rules.
- Give each pupil one vote in the aggregate. Use published results for published
  classes and live results for the rest. Show the source.
- Register the page in the Notes module. Require the censeur or head role at the
  LiveView and report service entry points.
- Use the existing layouts, input components, and French Gettext workflow.

## Task 1 — Derive the report from class results

**Files**

- Create `lib/teacher_assistant/academics/school_results.ex`.
- Extend `lib/teacher_assistant/report_cards.ex` with a results-only input.
- Create `test/teacher_assistant/academics/school_results_test.exs`.
- Reuse `lib/teacher_assistant/assessment.ex`, `enrollment.ex`, and
  `organization.ex` in the same application directory.

**Interface**

`SchoolResults.build(scope, year, period_param)` returns
`{:ok, %{period: period, school: counts, levels: levels, published_count: count,
class_count: count, unresolved_pupil_count: count}}` or
`{:error, :forbidden | :invalid_period}`. Each level contains its name, counts,
and class rows. Each class row contains the class, counts, and
`source: :published | :live`. Counts are keyed by group
`[:all, :f, :m, :unspecified]`. Each group contains integer `enrolled`,
`with_average`, and `passed` counts. An aggregate with unresolved pupils is
marked incomplete and its rate is withheld.

- [ ] Add fixture-based assertions for two unequal classes in the same level:
  two pupils with averages of 10 and 9 in one class, and three with 11, 12,
  and no average in the other. Assert the school and level totals are five
  enrolled, four with averages, and three passing. Put girls and boys in
  both classes and assert the independent denominators. Include a second
  level with no grades and check that it still contributes enrolments.
- [ ] Cover a published trimester snapshot and a live class in the same report.
  Assert the published row retains its original results after changing a live
  underlying mark. Check that both rows match the existing class results.
  Add a séquence and annual assertion against the same class calculation.
- [ ] Run `mix test test/teacher_assistant/academics/school_results_test.exs`
  and verify the new assertions fail before the report service exists.
- [ ] Add `ReportCards.results_and_roster(scope, class, period)`, returning
  `%{source: source, results: results, roster: roster}`. Look up a current
  publication with `current_publication/4` and reuse its snapshot's results
  and roster when present. For live results, call
  `Assessment.class_results_for_period/3` and
  `Enrollment.list_roster(scope, class, on: first_day)`, where `first_day`
  comes from `Organization.period_first_day/2`. Keep student ID and sex when
  adapting the two roster shapes. A nil result represents no averages.
- [ ] In `SchoolResults.build/3`, first require
  `ReportCards.can_publish?(scope)` and the scope's current year. Resolve the
  period with `Organization.resolve_period/3` under the scoped year. Read
  classes with `Enrollment.list_class_groups/2`. For each roster row, look up
  `results.per_student[student.id].moyenne_generale`. Increment the overall
  group and the pupil's sex group once, counting a pass with
  `Decimal.compare(average, Decimal.new(10)) != :lt` when an average exists.
  For duplicate pupil IDs across rows, use the school year's unique enrolment
  to assign one class record to each affected aggregate. Exclude unresolved
  IDs from that aggregate, flag it incomplete, and withhold its rate.
- [ ] Run the report service, class results, and bulletin tests with
  `mix test test/teacher_assistant/academics/school_results_test.exs test/teacher_assistant_web/live/school/results_live_test.exs test/teacher_assistant/report_cards_test.exs`.
  Verify the existing class and publication behaviour still passes.

## Task 2 — Add the page and menu links

**Files**

- Create `lib/teacher_assistant_web/live/school/school_results_live.ex`.
- Modify `lib/teacher_assistant_web/router.ex`,
  `lib/teacher_assistant_web/spaces.ex`, and `lib/teacher_assistant/modules.ex`.
- Create `test/teacher_assistant_web/live/school/school_results_live_test.exs`.
- Update the tracked Gettext catalogues for the new visible strings.

**Interface**

`/school/results?period=seq:<id>`, `period=trim:<id>`, or `period=annee`
renders the Task 1 report. Each class link opens
`/school/classes/<id>/results?period=<period>`.

- [ ] Add LiveView tests for censeur and head access, redirect for a teacher
  and a disabled Notes module, rejection of a cross-school period, and no
  calendar or classes. Assert the period selector switches the results, the
  query parameter persists, and each class link carries it. Assert the page
  labels live and published data and renders a zero denominator as **—**.
- [ ] Run `mix test test/teacher_assistant_web/live/school/school_results_live_test.exs`
  and verify the route or assertions fail before the LiveView exists.
- [ ] Register `live "/school/results", School.SchoolResultsLive, :index` in
  the authenticated school session. Add the LiveView to `@views.notes` and
  one shared menu item to both admin sections. In `mount/3` authorize via
  `ReportCards.can_publish?/1` and assign the current-year calendar. In
  `handle_params/3`, use `Assessment.default_sequence/2` with
  `Reference.today/0` when the query has no period. When a supplied period is
  invalid, show a clear message and a usable selector. The select event calls
  `push_patch/2` using the recognized period parameter.
- [ ] Wrap the view in `<Layouts.app flash={@flash} current_scope={@current_scope}>`.
  Use the standard period input. Render the school total above a table with
  a subtotal per level and class rows underneath. Each group cell shows
  passed, with average, enrolled, and a percentage calculated at display time.
  Render **—** for no averages and **0 %** for a known denominator with zero
  passes. Show the published class count and the live/published row labels.
  Show the unresolved-pupil notice whenever a rate is withheld.
- [ ] Update Gettext with `MIX_ENV=test mix gettext.extract --merge`. Run the
  new targeted LiveView test, then `mix precommit`. If the existing Ash audit
  blocks precommit, run the later checks separately and report the audit
  blocker accurately.

## Acceptance tests

The school and level totals match the underlying pupil counts. Each class row
matches its current Results source. All three period types work from the URL.
Only the censeur and head can open the report for their school. A school with
incomplete marks can see the denominator and enrolment count for every class.
