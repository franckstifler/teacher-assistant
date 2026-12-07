defmodule TeacherAssistant.ReportCards do
  @moduledoc """
  Report-card publication (spec I2). A class's trimester or annual report cards are a
  draft (live figures) until the Proviseur or Censeur publishes them; publishing stores
  `live_view/3` as a snapshot, which every screen then renders instead of live figures.
  Séquence report cards are always live. `view_for/3` decides what a user may see:
  class managers see drafts and publications, teachers of the class publications only.
  """
  use Gettext, backend: TeacherAssistantWeb.Gettext
  require Ash.Query
  require Logger

  alias TeacherAssistant.{
    Accounts,
    Assessment,
    Attendance,
    Curriculum,
    Discipline,
    Enrollment,
    Notifications,
    Organization
  }

  alias TeacherAssistant.Councils

  alias TeacherAssistant.Accounts.Checks

  alias TeacherAssistant.Academics.{
    AcademicYear,
    BulletinPublication,
    BulletinLayout,
    BulletinTemplate,
    ClassGroup,
    EntryProgress,
    PassCounts,
    Reference,
    SchoolTemplates,
    Sequence,
    TeachingContext,
    Term
  }

  alias TeacherAssistant.Scope

  @doc "What the report card, class results and print render, computed now."
  def live_view(%Scope{} = scope, %ClassGroup{} = cg, period) do
    # A8: one profile read and one read of the year's marks for the whole card — the
    # trimester, the earlier ones and the year are sliced from the same inputs.
    {:ok, profile} = Accounts.fetch_school_profile(scope)
    terms = period_terms(scope, period)
    inputs = shared_inputs(scope, cg, period, profile)
    fm = Enrollment.form_master(scope, cg)
    results = Assessment.class_results_for_period(scope, cg, period, inputs: inputs)
    conduct = Attendance.bulletin_conduct(scope, cg, period, profile: profile)

    template =
      scope
      |> template_with(profile, head_name(scope, profile), cg)
      |> absences_shown(scope, cg, period, conduct)

    # The class as it stood on the period's first day (A7), as its results.
    roster =
      Enrollment.list_roster(scope, cg,
        on: Organization.period_first_day(scope, period),
        graded_in: scope |> Organization.period_sequences(period) |> Enum.map(& &1.id)
      )

    guardians = Enrollment.guardians_for_students(scope, Enum.map(roster, & &1.student.id))

    %{
      results: results,
      council: council_entry(scope, cg, period, results, profile),
      roster: Enum.map(roster, &plain_entry(&1, guardians)),
      # Spec bulletin v2: snapshots published before these keys read them with `Map.get`.
      competences: competences(scope, cg, period),
      sequences_per_term: sequences_per_term(period),
      prior_terms: prior_terms(scope, cg, period, template, {terms, inputs}),
      annual: annual_summary(scope, cg, period, template, {terms, inputs, profile}),
      conduct: conduct,
      discipline:
        scope
        |> Discipline.class_discipline(cg, period)
        |> Map.new(fn {id, summary} -> {id, plain_discipline(summary)} end),
      form_master:
        fm && %{name: fm.name, email: fm.email && to_string(fm.email), phone: fm.phone},
      group_subtotals?: profile.bulletin_group_subtotals? == true,
      template: template,
      teachers: teachers(scope, cg)
    }
  end

  # The year's trimesters, read once for the card (prior terms, last-term check).
  defp period_terms(scope, {:trimester, %Term{academic_year_id: year_id}}),
    do: Organization.list_terms(scope, %AcademicYear{id: year_id})

  defp period_terms(_scope, _period), do: []

  # The year's séquences, subjects and marks for a trimester or the year; a séquence
  # card reads its own séquence only.
  defp shared_inputs(scope, cg, {:trimester, %Term{academic_year_id: year_id}}, profile),
    do: year_inputs(scope, cg, %AcademicYear{id: year_id}, profile)

  defp shared_inputs(scope, cg, {:annual, %AcademicYear{} = year}, profile),
    do: year_inputs(scope, cg, year, profile)

  defp shared_inputs(_scope, _cg, _period, _profile), do: nil

  defp year_inputs(scope, cg, year, profile) do
    seqs = Organization.list_sequences(scope, year)
    Assessment.period_inputs(scope, cg, seqs, Assessment.grading_rules_of(profile))
  end

  # Each subject's teacher by teaching context (the class's own contexts, which the
  # subject rows carry; combined-course members are the class's contexts too).
  # Snapshots published before this key read it with `Map.get(view, :teachers, %{})`.
  defp teachers(scope, cg) do
    scope
    |> Curriculum.list_assignments_for_class(cg)
    |> Map.new(&{&1.id, Accounts.User.display_name(&1.teacher)})
  end

  @doc "The class's printed-card template under the school's current settings (spec I5)."
  def template(%Scope{} = scope, %ClassGroup{} = cg) do
    {:ok, profile} = Accounts.fetch_school_profile(scope)
    template_with(scope, profile, head_name(scope, profile), cg)
  end

  # `template/2` from an already read profile and head name (one read for many classes).
  defp template_with(scope, profile, head, cg) do
    template = BulletinTemplate.resolve(profile, scope.current_workspace.name, cg, head)

    # Operator console spec §1: no conduct without discipline; no absences without roll
    # call, unless typed by hand on the Discipline screens (spec 2026-10-30 §5).
    hidden =
      [absences: [:appel, :discipline], conduct: [:discipline]]
      |> Enum.reject(fn {_element, modules} -> Enum.any?(modules, &Scope.module?(scope, &1)) end)
      |> Enum.map(&elem(&1, 0))

    %{template | elements: template.elements -- hidden}
  end

  # Spec 2026-10-30 §5: no absence row where there is no figure to print — a séquence of
  # a class typed per trimester, or a school without roll call that typed nothing.
  defp absences_shown(template, scope, cg, period, conduct) do
    hide? =
      case {Attendance.effective_absence_source(scope, cg), period} do
        {:typed_per_term, {:sequence, _}} ->
          true

        {:roll_call, _} ->
          false

        _typed ->
          not Scope.module?(scope, :appel) and
            not Enum.any?(conduct, fn {_, c} -> c.recorded? end)
      end

    if hide?, do: %{template | elements: template.elements -- [:absences]}, else: template
  end

  @doc """
  Spec bulletin v2 §7: the head's printed name — the profile's `head_name` when set,
  else the first active member holding the head role.
  """
  def head_name(%Scope{} = scope) do
    case Accounts.fetch_school_profile(scope) do
      {:ok, profile} -> head_name(scope, profile)
      _ -> head_member_name(scope)
    end
  end

  defp head_name(_scope, %{head_name: name}) when is_binary(name) and name != "", do: name
  defp head_name(scope, _profile), do: head_member_name(scope)

  defp head_member_name(scope) do
    scope
    |> Accounts.list_members()
    |> Enum.find(&(:head in &1.roles))
    |> case do
      %{user: %Accounts.User{} = user} -> Accounts.User.display_name(user)
      _ -> nil
    end
  end

  @doc "The template a view renders with: its own (drafts, v3 snapshots), else the current settings."
  def template_of(%Scope{} = scope, %ClassGroup{} = cg, view),
    do: Map.get(view, :template) || template(scope, cg)

  @doc "The published snapshot when there is one, else the live draft."
  def class_view(%Scope{} = scope, %ClassGroup{} = cg, period) do
    case current_publication(scope, cg, period, snapshot: true) do
      nil -> {:draft, live_view(scope, cg, period)}
      pub -> {:published, pub, pub.snapshot}
    end
  end

  # Live classes computed at a time by `class_pupils/4`: a fixed number of reads per
  # batch, and at most this many classes' marks in memory at once.
  @live_batch 10

  @doc """
  What Classes → Résultats shows for the class and period: the publication's
  results and roster when the period is published, else live figures — the class's
  results and its roster on the period's first day (A7), as `live_view/3` computes them.

      %{source: :published | :live, publication: pub | nil, results: results | nil, roster: roster}

  The school results report counts the same pupils (`class_pupils/4`).
  """
  def results_and_roster(%Scope{} = scope, %ClassGroup{} = cg, period),
    do: scope |> classes_results_and_roster([cg], period) |> Map.fetch!(cg.id)

  @doc """
  `results_and_roster/3` for several classes: `%{class_group_id => ...}`. Published
  classes read their snapshot; the live ones are computed together (`live_results/4`).
  `opts`: the period's `:rules`, `:sequences` and `:first_day` when the caller has them,
  `conduct?: false` when only averages are needed.
  """
  def classes_results_and_roster(%Scope{} = scope, classes, period, opts \\ []) do
    publications = current_publications(scope, Enum.map(classes, & &1.id), period)

    published =
      publications
      |> Map.values()
      |> Ash.load!(:snapshot, scope: scope)
      |> Map.new(&{&1.class_group_id, published_results(&1)})

    live =
      case Enum.reject(classes, &Map.has_key?(publications, &1.id)) do
        [] -> %{}
        live_classes -> live_results(scope, live_classes, period, opts)
      end

    Map.merge(live, published)
  end

  @doc """
  `results_and_roster/3` as `scope` may see it (`view_for/3`'s rules): `:forbidden`,
  `:not_published` for a teacher before publication, else the results and roster.
  """
  def results_for(%Scope{} = scope, %ClassGroup{} = cg, period) do
    case access(scope, cg) do
      :none ->
        :forbidden

      :full ->
        results_and_roster(scope, cg, period)

      :published ->
        case current_publication(scope, cg, period, snapshot: true) do
          nil -> :not_published
          pub -> published_results(pub)
        end
    end
  end

  defp published_results(%BulletinPublication{snapshot: snapshot} = pub),
    do: %{
      source: :published,
      publication: pub,
      results: snapshot.results,
      roster: snapshot.roster
    }

  @doc """
  The pupils behind each class's `results_and_roster/3`, for the school results report:
  `%{class_group_id => %{source: :published | :live, pupils: [%{id, sex, average}]}}`.
  A published class is read from its publication's `pupil_results`, without the
  snapshot (only publications made before that field read their snapshot); live
  classes are computed in batches, a fixed number of reads each. `opts`: the period's
  `:sequences` and `:first_day` when the caller has them.
  """
  def class_pupils(%Scope{} = scope, classes, period, opts \\ []) do
    publications = current_publications(scope, Enum.map(classes, & &1.id), period)

    published =
      Map.new(publication_pupils(scope, Map.values(publications)), fn {id, pupils} ->
        {id, %{source: :published, pupils: pupils}}
      end)

    live =
      case Enum.reject(classes, &Map.has_key?(publications, &1.id)) do
        [] -> []
        live_classes -> live_pupils(scope, live_classes, period, opts)
      end

    Map.merge(published, Map.new(live))
  end

  # The period's rules, séquences and first day are read once for every batch.
  defp live_pupils(scope, classes, period, opts) do
    opts =
      opts
      |> Keyword.put_new_lazy(:rules, fn -> Assessment.grading_rules(scope) end)
      |> Keyword.put_new_lazy(:sequences, fn -> Organization.period_sequences(scope, period) end)
      |> Keyword.put_new_lazy(:first_day, fn -> Organization.period_first_day(scope, period) end)
      |> Keyword.put(:conduct?, false)

    classes
    |> Enum.chunk_every(@live_batch)
    |> Enum.flat_map(fn batch ->
      scope
      |> live_results(batch, period, opts)
      |> Enum.map(fn {id, %{results: results, roster: roster}} ->
        {id, %{source: :live, pupils: PassCounts.pupils(results, roster)}}
      end)
    end)
  end

  defp current_publications(_scope, _ids, {:sequence, _}), do: %{}
  defp current_publications(_scope, [], _period), do: %{}

  defp current_publications(scope, ids, period) do
    BulletinPublication
    |> Ash.Query.for_read(
      :current_for_classes,
      %{class_group_ids: ids, period_key: Organization.period_param(period)},
      scope: scope
    )
    |> Ash.read!()
    |> Map.new(&{&1.class_group_id, &1})
  end

  # `pupil_results` where stored; publications made before it read their snapshot once.
  defp publication_pupils(scope, publications) do
    {stored, legacy} = Enum.split_with(publications, &is_list(&1.pupil_results))

    legacy_pupils =
      if legacy == [] do
        []
      else
        legacy
        |> Ash.load!(:snapshot, scope: scope)
        |> Enum.map(
          &{&1.class_group_id, PassCounts.pupils(&1.snapshot.results, &1.snapshot.roster)}
        )
      end

    Enum.map(stored, &{&1.class_group_id, &1.pupil_results}) ++ legacy_pupils
  end

  # The live results and roster of `classes` for the period, in a fixed number of reads:
  # the rules, the rosters and every class's subjects and marks are read once for all.
  # The figures are those `live_view/3` computes. `conduct?: false` skips the conduct
  # notes the distinctions may need (the school report counts averages only).
  defp live_results(scope, classes, period, opts) do
    rules = Keyword.get_lazy(opts, :rules, fn -> Assessment.grading_rules(scope) end)

    seqs =
      Keyword.get_lazy(opts, :sequences, fn -> Organization.period_sequences(scope, period) end)

    first_day =
      Keyword.get_lazy(opts, :first_day, fn -> Organization.period_first_day(scope, period) end)

    rosters =
      Enrollment.list_rosters(scope, Enum.map(classes, & &1.id),
        on: first_day,
        graded_in: Enum.map(seqs, & &1.id)
      )

    subjects = Assessment.class_subjects_by_class(scope, classes, seqs)
    # With the conduct gate on, the distinctions need each pupil's conduct note: the
    # bulletin then reads its students itself.
    own_students? = rules.distinctions_require_conduct? and Keyword.get(opts, :conduct?, true)

    Map.new(classes, fn cg ->
      roster = Map.fetch!(rosters, cg.id)

      inputs = %{
        rules: rules,
        subjects_by_seq: Map.fetch!(subjects, cg.id),
        sequences: seqs,
        first_day: first_day,
        students: if(own_students?, do: nil, else: Enum.map(roster, &bulletin_student/1))
      }

      results = Assessment.class_results_for_period(scope, cg, period, inputs: inputs)
      {cg.id, %{source: :live, publication: nil, results: results, roster: roster}}
    end)
  end

  defp bulletin_student(%{student: s}), do: %{id: s.id, sex: s.sex, name: s.full_name}

  @doc """
  The publication in force for the class and period, or nil (always nil for a
  séquence). Read without its `snapshot` (A3) — a status check needs none; pass
  `snapshot: true` where the frozen view is rendered or printed.
  """
  def current_publication(scope, cg, period, opts \\ [])
  def current_publication(_scope, _cg, {:sequence, _}, _opts), do: nil

  def current_publication(%Scope{} = scope, %ClassGroup{id: cg_id}, period, opts) do
    BulletinPublication
    |> Ash.Query.for_read(
      :current,
      %{class_group_id: cg_id, period_key: Organization.period_param(period)},
      scope: scope
    )
    |> Ash.read_one!()
    |> case do
      %BulletinPublication{} = pub when opts != [] ->
        if Keyword.get(opts, :snapshot), do: Ash.load!(pub, :snapshot, scope: scope), else: pub

      other ->
        other
    end
  end

  @doc "Every publication of the class for the period, newest first."
  def history(_scope, _cg, {:sequence, _}), do: []

  def history(%Scope{} = scope, %ClassGroup{id: cg_id}, period) do
    key = Organization.period_param(period)

    BulletinPublication
    |> Ash.Query.for_read(:for_class, %{class_group_id: cg_id}, scope: scope)
    |> Ash.Query.filter(period_key == ^key)
    |> Ash.read!()
  end

  @doc "Publishes (freezes) the class's report cards for a trimester or the year."
  def publish(_scope, _cg, {:sequence, _}), do: {:error, :not_publishable}

  def publish(%Scope{} = scope, %ClassGroup{} = cg, {kind, _} = period)
      when kind in [:trimester, :annual] do
    TeacherAssistant.Repo.transaction(fn ->
      TeacherAssistant.Academics.AssessmentWriteLock.classes([cg.id])
      publish_locked(scope, cg, period)
    end)
    |> case do
      {:ok, {:ok, _} = result} ->
        _ = notify_published(scope, cg, period)
        result

      {:ok, result} ->
        result

      {:error, _} = error ->
        error
    end
  end

  defp publish_locked(scope, cg, {kind, _} = period) do
    cond do
      current_publication(scope, cg, period) ->
        {:error, :already_published}

      not council_ready?(scope, cg, period) ->
        {:error, :council_not_held}

      needs_annual_council?(scope, cg, period) and not annual_council_held?(scope, cg) ->
        {:error, :annual_council_not_held}

      true ->
        view = live_view(scope, cg, period)

        BulletinPublication
        |> Ash.Changeset.for_create(
          :publish,
          %{
            class_group_id: cg.id,
            academic_year_id: cg.academic_year_id,
            term_id: term_id(period),
            period_kind: kind,
            period_key: Organization.period_param(period),
            snapshot: view,
            pupil_results: PassCounts.pupils(view.results, view.roster)
          },
          scope: scope
        )
        |> Ash.create()
        |> case do
          # A concurrent publish won the race: the partial unique identity refused this one.
          {:error, %Ash.Error.Invalid{}} = error ->
            if current_publication(scope, cg, period),
              do: {:error, :already_published},
              else: error

          other ->
            other
        end
    end
  end

  # The class's form master and teachers hear of the publication; never the publisher.
  # A notification failure must not undo the publication.
  defp notify_published(scope, cg, period) do
    teachers = for tc <- Curriculum.list_assignments_for_class(scope, cg), do: tc.teacher_user_id
    recipients = [cg.form_master_user_id | teachers]
    recipients = Enum.reject(recipients, &(is_nil(&1) or &1 == scope.current_user.id))

    Notifications.deliver(
      scope,
      :bulletins_published,
      recipients,
      %{
        class: cg.label,
        period_kind: elem(period, 0),
        position: period_position(period),
        by: Accounts.User.display_name(scope.current_user)
      },
      "/school/bulletins?class=#{cg.id}&period=#{Organization.period_param(period)}"
    )
  rescue
    error ->
      Logger.warning("bulletins_published notification failed: #{Exception.message(error)}")
      :error
  end

  defp period_position({:trimester, %Term{position: n}}), do: n
  defp period_position(_), do: ""

  @doc "Withdraws a publication; `reason` is required."
  def withdraw(%Scope{} = scope, %BulletinPublication{} = pub, reason) do
    TeacherAssistant.Repo.transaction(fn ->
      TeacherAssistant.Academics.AssessmentWriteLock.classes([pub.class_group_id])

      if still_published?(scope, pub) do
        pub
        |> Ash.Changeset.for_update(:withdraw, %{reason: reason}, scope: scope)
        |> Ash.update()
      else
        {:error, :not_published}
      end
    end)
    |> case do
      {:ok, result} -> result
      {:error, _} = error -> error
    end
  end

  defp still_published?(scope, %BulletinPublication{id: id}) do
    case Ash.get(BulletinPublication, id, scope: scope) do
      {:ok, %{status: :published}} -> true
      _ -> false
    end
  end

  @doc """
  What the public verification page may say about a student's card in a publication
  (spec I5). The one read outside authentication: it bypasses policies, scoped to the
  workspace the signed token names, and returns no marks.
  """
  def verification(workspace_id, publication_id, student_id) do
    with {:ok, pub} <-
           Ash.get(BulletinPublication, publication_id,
             tenant: workspace_id,
             authorize?: false,
             load: [:workspace, :class_group, :term]
           ),
         %{student: student} <-
           Enum.find(pub.snapshot.roster, &(&1.student.id == student_id)) do
      {pub.status,
       %{
         student_name: student.full_name,
         school_name: pub.workspace.name,
         class_label: pub.class_group.label,
         period_kind: pub.period_kind,
         term_position: pub.term && pub.term.position,
         published_on: published_on(pub),
         withdrawn_on:
           pub.withdrawn_at && pub.withdrawn_at |> DateTime.add(3600) |> DateTime.to_date()
       }}
    else
      _ -> :invalid
    end
  end

  @doc "The school-local (WAT, UTC+1) date of a publication."
  def published_on(%{published_at: at}), do: at |> DateTime.add(3600) |> DateTime.to_date()

  @doc "`:full` (drafts and published), `:published` (published only) or `:none`."
  def access(%Scope{} = scope, %ClassGroup{} = cg) do
    cond do
      Enrollment.class_manager?(scope, cg) -> :full
      teaches_class?(scope, cg) -> :published
      true -> :none
    end
  end

  @doc """
  What `scope` may see of the class's report cards for `period`. Live figures are only
  ever computed for `:full` access.
  """
  def view_for(%Scope{} = scope, %ClassGroup{} = cg, period) do
    case access(scope, cg) do
      :none ->
        :forbidden

      :full ->
        class_view(scope, cg, period)

      :published ->
        case current_publication(scope, cg, period, snapshot: true) do
          nil -> :not_published
          pub -> {:published, pub, pub.snapshot}
        end
    end
  end

  @doc "Whether the scope may publish and withdraw (Proviseur, Censeur)."
  def can_publish?(%Scope{current_user: %{} = user, current_workspace: %{id: ws_id}}),
    do: Checks.SchoolRole.holds?(user, ws_id, :admin)

  def can_publish?(_scope), do: false

  @doc "The classes whose report cards the scope may open this year."
  def visible_classes(%Scope{current_user: user} = scope, %AcademicYear{} = year) do
    classes = Enrollment.list_class_groups(scope, year)

    if can_publish?(scope) do
      classes
    else
      taught = taught_class_ids(scope, year)
      Enum.filter(classes, &(&1.form_master_user_id == user.id or MapSet.member?(taught, &1.id)))
    end
  end

  @doc """
  The periods a bulletins page offers: the year's séquences (read-only), then its
  trimesters, then the year. Only trimesters and the year can be published.
  """
  def periods(%Scope{} = scope, %AcademicYear{} = year) do
    terms = Organization.list_terms(scope, year)

    sequences =
      scope
      |> Organization.list_sequences(year)
      |> Enum.sort_by(& &1.number)
      |> Enum.map(fn s ->
        period = {:sequence, s}
        {Organization.period_param(period), gettext("Séquence %{n}", n: s.number), period}
      end)

    trimesters =
      Enum.map(terms, fn t ->
        period = {:trimester, t}
        {Organization.period_param(period), gettext("Trimestre %{n}", n: t.position), period}
      end)

    sequences ++ trimesters ++ [{"annee", gettext("Année"), {:annual, year}}]
  end

  @doc """
  The pre-publish checks for a class and period: marks entered (`rate`, subjects
  without a teacher), conduct marks entered, the form master, the class council, and for a class on
  paper the roll calls still to type in (spec 2026-10-28, a warning). Each is
  `%{key, ok?, data}`; the page words them.
  """
  def publish_checklist(%Scope{} = scope, %ClassGroup{} = cg, period, view \\ nil) do
    rate = entry_rate_or_nil(scope, cg, period)
    unassigned = scope |> Curriculum.unassigned_subjects_by_class([cg]) |> Map.get(cg.id, [])
    discipline = Discipline.class_discipline(scope, cg, period)
    entered = Enum.count(discipline, fn {_id, d} -> d.note_de_conduite != nil end)
    council = Councils.council(scope, cg, period)
    stored = if council.id, do: council
    status = Councils.status(stored, false)

    [
      %{
        key: :notes,
        ok?: rate == 100 and unassigned == [],
        data: %{rate: rate, unassigned: length(unassigned)}
      },
      %{
        key: :conduct,
        ok?: entered == map_size(discipline),
        data: %{entered: entered, effectif: map_size(discipline)}
      },
      %{key: :form_master, ok?: not is_nil(cg.form_master_user_id), data: %{}},
      %{
        key: :council,
        ok?: status == :held,
        data: %{status: status, date: council.held_on, time: council.starts_at}
      }
    ] ++ absence_check(scope, cg, period) ++ v2_checks(scope, cg, period, view)
  end

  @doc """
  The bulletins overview (UX refonte 2026-11-03): every class of the year with what is
  left before publishing `period`, in a fixed number of reads whatever the number of
  classes (instead of `publish_checklist/4` per class). Per class, in class order:

    * `class_group`, `students`;
    * `rate` (marks entered over the period, nil when nothing to measure) and
      `unassigned` (subjects without a teacher);
    * `conduct` — `%{entered:, effectif:}`; `form_master?`;
    * `council` / `annual_council` — a `Councils.status/2` (nil when the period has
      none; the year's council only for a last trimester carrying the year), and
      `council_on`, the council's date when one is set;
    * `competences_missing` — courses whose competence is not written (APC trimesters
      only, else nil);
    * `published?`, `steps` (the failing keys among `:notes`, `:conduct`,
      `:form_master`, `:council`, `:annual_council`, `:competences`) and `ready?`
      (publishable, not published, no step left).

  Absence and page-fit checks stay on the class's own page.
  """
  def readiness(%Scope{current_academic_year: %AcademicYear{} = year} = scope, period) do
    classes =
      scope
      |> Enrollment.list_class_groups(year, load: [:enrollment_count])
      |> Enum.sort_by(&SchoolTemplates.class_sort_key/1)

    {:ok, profile} = Accounts.fetch_school_profile(scope)
    head = head_name(scope, profile)
    templates = Map.new(classes, &{&1.id, template_with(scope, profile, head, &1)})
    sequences = readiness_sequences(scope, year, period)
    rates = EntryProgress.class_rates(scope, year, sequences)
    unassigned = Curriculum.unassigned_subjects_by_class(scope, classes)
    conduct = Discipline.conduct_entered_by_class(scope, year, period)
    {councils, annual, published} = readiness_councils(scope, year, period, classes, templates)
    competences = competences_missing_by_class(scope, classes, period, templates)

    Enum.map(classes, fn cg ->
      row = %{
        class_group: cg,
        students: cg.enrollment_count,
        rate: rates[cg.id],
        unassigned: length(Map.get(unassigned, cg.id, [])),
        conduct: Map.get(conduct, cg.id, %{entered: 0, effectif: 0}),
        form_master?: not is_nil(cg.form_master_user_id),
        council: councils && Councils.status(councils[cg.id], MapSet.member?(published, cg.id)),
        council_on: councils && councils[cg.id] && councils[cg.id].held_on,
        annual_council: annual[cg.id],
        competences_missing: competences[cg.id],
        published?: MapSet.member?(published, cg.id)
      }

      steps = readiness_steps(row)
      publishable? = elem(period, 0) in [:trimester, :annual]

      Map.merge(row, %{steps: steps, ready?: publishable? and steps == [] and not row.published?})
    end)
  end

  defp readiness_sequences(_scope, _year, {:sequence, seq}), do: [seq]

  defp readiness_sequences(_scope, _year, {:trimester, %Term{} = term}),
    do: period_sequences({:trimester, term})

  defp readiness_sequences(scope, year, {:annual, _}),
    do: Organization.list_sequences(scope, year)

  # The period's councils by class (nil for a séquence), the year's council status of the
  # classes that need it before this period, and the classes already published.
  defp readiness_councils(_scope, _year, {:sequence, _}, _classes, _templates),
    do: {nil, %{}, MapSet.new()}

  defp readiness_councils(scope, year, period, classes, templates) do
    councils = Councils.for_period(scope, period)
    published = published_class_ids(scope, period)

    annual =
      case Enum.filter(classes, &needs_annual_council?(scope, &1, period, templates[&1.id])) do
        [] ->
          %{}

        needing ->
          year_councils = Councils.for_period(scope, {:annual, year})
          Map.new(needing, &{&1.id, Councils.status(year_councils[&1.id], false)})
      end

    {councils, annual, published}
  end

  # Per class, how many of its courses lack a competence for one of the trimester's
  # séquences (APC report cards only); one read of the courses, one of the texts.
  defp competences_missing_by_class(scope, classes, {:trimester, _} = period, templates) do
    apc = for cg <- classes, BulletinTemplate.show?(templates[cg.id], :apc), do: cg.id

    case {apc, period_sequences(period)} do
      {[], _} ->
        %{}

      {_, []} ->
        %{}

      {class_ids, seqs} ->
        contexts =
          TeachingContext
          |> Ash.Query.filter(class_group_id in ^class_ids)
          |> Ash.Query.select([:id, :class_group_id])
          |> Ash.read!(scope: scope)

        seq_ids = Enum.map(seqs, & &1.id)
        texts = Assessment.sequence_competences(scope, Enum.map(contexts, & &1.id), seq_ids)

        missing =
          contexts
          |> Enum.filter(fn tc -> Enum.any?(seq_ids, &is_nil(texts[{tc.id, &1}])) end)
          |> Enum.frequencies_by(& &1.class_group_id)

        Map.new(class_ids, &{&1, Map.get(missing, &1, 0)})
    end
  end

  defp competences_missing_by_class(_scope, _classes, _period, _templates), do: %{}

  defp readiness_steps(row) do
    [
      {:notes, row.rate != 100 or row.unassigned > 0},
      {:conduct, row.conduct.entered < row.conduct.effectif},
      {:form_master, not row.form_master?},
      {:council, row.council != nil and row.council not in [:held, :closed]},
      {:annual_council, row.annual_council != nil and row.annual_council != :held},
      {:competences, (row.competences_missing || 0) > 0}
    ]
    |> Enum.filter(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
  end

  @doc """
  « Publier les classes prêtes »: publishes each class with `publish/3`, every guard
  kept. `%{published: count, failed: [{class_group, reason}]}`.
  """
  def publish_many(%Scope{} = scope, classes, period) do
    results = Enum.map(classes, &{&1, publish(scope, &1, period)})

    %{
      published: Enum.count(results, &match?({_, {:ok, _}}, &1)),
      failed:
        for {cg, {:error, reason}} <- results do
          {cg, if(is_atom(reason), do: reason, else: :error)}
        end
    }
  end

  # A typed class prints the typed figures (spec 2026-10-30 §6): warn while some are
  # missing; paper lessons no longer reach its card. A roll-call class checks paper.
  defp absence_check(scope, cg, period) do
    # Neither roll call nor the Discipline screens: no absences to print or type.
    absences? = Scope.module?(scope, :appel) or Scope.module?(scope, :discipline)

    case absences? && Attendance.effective_absence_source(scope, cg) do
      false ->
        []

      :roll_call ->
        paper_check(scope, cg, period)

      _typed ->
        missing = Attendance.typed_absences_missing(scope, cg, period)
        [%{key: :typed_absences, ok?: missing == 0, data: %{missing: missing}}]
    end
  end

  # A published bulletin freezes its absences: warn while the period's paper roll
  # calls (up to today) are neither typed in nor marked « non assuré ».
  defp paper_check(_scope, %ClassGroup{paper_roll_call: false}, _period), do: []

  defp paper_check(scope, cg, period) do
    count =
      case Organization.period_date_range(scope, period) do
        {first, last} ->
          last = Enum.min([last, Reference.today()], Date)

          if Date.compare(first, last) == :gt,
            do: 0,
            else:
              scope
              |> Attendance.class_lessons(cg, first, last, Reference.now())
              |> Enum.count(&(&1.status in [:on_paper, :missed]))

        nil ->
          0
      end

    [%{key: :paper_roll_calls, ok?: count == 0, data: %{count: count}}]
  end

  # Spec bulletin v2: the end-of-year council (blocking, enforced by `publish/3`), the
  # APC competences and the one-page fit (both informative).
  # `view`: the live draft when the caller has it, so nothing is computed twice.
  defp v2_checks(_scope, _cg, {:sequence, _}, _view), do: []

  defp v2_checks(scope, cg, period, view) do
    template = (view && Map.get(view, :template)) || template(scope, cg)

    results =
      if view, do: view.results, else: Assessment.class_results_for_period(scope, cg, period)

    Enum.reject(
      [
        annual_council_check(scope, cg, period, template),
        competences_check(scope, cg, period, template),
        page_fit_check(period, template, results, subtotals?(scope, view))
      ],
      &is_nil/1
    )
  end

  defp annual_council_check(scope, cg, period, template) do
    if needs_annual_council?(scope, cg, period, template) do
      annual = {:annual, Organization.class_year(scope, cg)}
      council = Councils.council(scope, cg, annual)
      status = Councils.status(if(council.id, do: council), false)

      %{
        key: :annual_council,
        ok?: status == :held,
        data: %{status: status, date: council.held_on, time: council.starts_at}
      }
    end
  end

  defp competences_check(scope, cg, {:trimester, _} = period, template) do
    if BulletinTemplate.show?(template, :apc) do
      subjects =
        scope |> Curriculum.list_assignments_for_class(cg) |> Map.new(&{&1.id, &1.subject})

      missing =
        for {ctx_id, lines} <- competences(scope, cg, period),
            Enum.any?(lines, &is_nil(&1.text)),
            do: subjects[ctx_id]

      %{key: :competences, ok?: missing == [], data: %{missing: Enum.sort(missing)}}
    end
  end

  defp competences_check(_scope, _cg, _period, _template), do: nil

  # The live view already carries the flag; a checklist without a view reads it.
  defp subtotals?(_scope, %{group_subtotals?: flag}), do: flag == true
  defp subtotals?(scope, _view), do: group_subtotals?(scope)

  defp page_fit_check(period, template, results, subtotals?) do
    groups =
      (results && results.per_student |> Map.values() |> List.first() |> then(&(&1 && &1.groups))) ||
        []

    lines =
      BulletinLayout.subject_lines(
        template,
        Organization.period_kind(period),
        groups,
        sequences_per_term(period),
        subtotals?
      )

    density = BulletinLayout.density(lines, BulletinLayout.identity_rows(template))
    subjects = groups |> Enum.map(&length(&1.rows)) |> Enum.sum()
    %{key: :page_fit, ok?: density != :overflow, data: %{subjects: subjects}}
  end

  @doc """
  Spec bulletin v2 §5.5: the year's last trimester carrying the annual summary is
  published only once the end-of-year council is held.
  """
  def needs_annual_council?(scope, cg, period, template \\ nil)

  def needs_annual_council?(scope, cg, {:trimester, %Term{} = term}, template) do
    BulletinTemplate.show?(template || template(scope, cg), :annual_summary) and
      last_term?(scope, term)
  end

  def needs_annual_council?(_scope, _cg, _period, _template), do: false

  @doc "Whether the class's end-of-year council is held."
  def annual_council_held?(scope, cg),
    do: Councils.held?(scope, cg, {:annual, Organization.class_year(scope, cg)})

  defp entry_rate_or_nil(_scope, _cg, {:sequence, _}), do: nil
  defp entry_rate_or_nil(scope, cg, period), do: entry_rate(scope, cg, period)

  @doc "The class's mark-entry rate over the period's séquences (rounded down; nil = nothing to measure)."
  def entry_rate(%Scope{} = scope, %ClassGroup{} = cg, {:trimester, %Term{} = term}),
    do: EntryProgress.class_rate(scope, year_of(scope, cg), cg, term.sequences)

  def entry_rate(%Scope{} = scope, %ClassGroup{} = cg, {:annual, %AcademicYear{} = year}),
    do: EntryProgress.class_rate(scope, year, cg, Organization.list_sequences(scope, year))

  defp year_of(%Scope{current_academic_year: %AcademicYear{id: id} = year}, %ClassGroup{
         academic_year_id: id
       }),
       do: year

  defp year_of(_scope, %ClassGroup{academic_year_id: id, workspace_id: ws}),
    do: %AcademicYear{id: id, workspace_id: ws}

  # Spec KLM9: checked against the class's own year, so a teacher keeps access to a past class.
  defp teaches_class?(
         %Scope{current_user: %{}} = scope,
         %ClassGroup{academic_year_id: year_id} = cg
       )
       when is_binary(year_id),
       do: MapSet.member?(taught_class_ids(scope, %AcademicYear{id: year_id}), cg.id)

  defp teaches_class?(_scope, _cg), do: false

  defp taught_class_ids(%Scope{current_user: %{} = user} = scope, year) do
    scope
    |> Curriculum.list_assignments_for_user(year, user)
    |> MapSet.new(& &1.class_group_id)
  end

  defp taught_class_ids(_scope, _year), do: MapSet.new()

  @doc "The council outcome of a student in a view, or nil (no council, version-1 snapshot)."
  def outcome(view, student_id) do
    case Map.get(view, :council) do
      %{outcomes: outcomes} -> Map.get(outcomes, student_id)
      _ -> nil
    end
  end

  @doc "The distinction to show: the council's outcome when there is one, else the computed one."
  def final_distinction(view, student_id, data) do
    case outcome(view, student_id) do
      %{distinction: distinction} -> distinction
      nil -> data && data.distinction
    end
  end

  @doc """
  Élèves redesign: the student's result on the latest published report card of
  the enrollment's class — the year's when published, else the last published
  trimester's — read from the frozen snapshot, never computed. `nil` when none.
  Returns `%{period: :annual | {:trimester, term}, average, rank, effectif}`.
  """
  def latest_published_result(%Scope{} = scope, %{class_group_id: cg_id, student_id: student_id}) do
    BulletinPublication
    |> Ash.Query.for_read(:read, %{}, scope: scope)
    |> Ash.Query.filter(class_group_id == ^cg_id and status == :published)
    |> Ash.Query.load(:term)
    |> Ash.read!()
    |> Enum.max_by(&publication_order/1, fn -> nil end)
    |> published_result(student_id)
  end

  # The year above every trimester, trimesters in their order.
  defp publication_order(%{period_kind: :annual}), do: {1, 0}
  defp publication_order(%{term: %{position: position}}), do: {0, position}

  defp published_result(nil, _student_id), do: nil

  defp published_result(pub, student_id) do
    case pub.snapshot do
      %{results: %{per_student: %{^student_id => data}} = results} ->
        %{
          period: if(pub.period_kind == :annual, do: :annual, else: {:trimester, pub.term}),
          average: data.moyenne_generale,
          rank: data.rank,
          effectif: results.effectif
        }

      _ ->
        nil
    end
  end

  @doc "Classes whose report cards for `period` are published, in one query."
  def published_class_ids(%Scope{} = scope, period) do
    key = Organization.period_param(period)

    BulletinPublication
    |> Ash.Query.for_read(:read, %{}, scope: scope)
    |> Ash.Query.filter(period_key == ^key and status == :published)
    |> Ash.Query.select([:class_group_id])
    |> Ash.read!()
    |> MapSet.new(& &1.class_group_id)
  end

  # Spec I3/I4: trimester and annual report cards carry their class council; the
  # annual one adds each student's passage decision.
  defp council_entry(scope, cg, {:trimester, %Term{}} = period, results, _profile),
    do: council_map(scope, cg, period, results, nil)

  defp council_entry(scope, cg, {:annual, %AcademicYear{}} = period, results, profile) do
    passage = %{
      rules: Assessment.passage_rules_of(profile),
      students: TeacherAssistant.Councils.passage_inputs(scope, cg, period)
    }

    council_map(scope, cg, period, results, passage)
  end

  defp council_entry(_scope, _cg, _period, _results, _profile), do: nil

  defp council_map(scope, cg, period, results, passage) do
    council = TeacherAssistant.Councils.council(scope, cg, period)

    %{
      held?: council.status == :held,
      held_on: council.held_on,
      outcomes: TeacherAssistant.Councils.outcomes(council, results, passage)
    }
  end

  defp council_ready?(scope, cg, period), do: TeacherAssistant.Councils.held?(scope, cg, period)

  defp term_id({:trimester, %Term{id: id}}), do: id
  defp term_id(_), do: nil

  defp plain_entry(%{student: s, enrollment: e}, guardians) do
    %{
      guardians: Map.get(guardians, s.id, []),
      student: %{
        id: s.id,
        full_name: s.full_name,
        matricule: s.matricule,
        national_id: s.national_id,
        sex: s.sex,
        birth_date: s.birth_date,
        birth_place: s.birth_place,
        photo_path: s.photo_path
      },
      # `left_on` (A7) prints « Parti(e) le … »; older snapshots lack it (`Map.get`).
      enrollment: %{id: e.id, repeater: e.repeater, left_on: e.left_on}
    }
  end

  defp plain_discipline(summary) do
    %{
      summary
      | sanctions:
          Enum.map(summary.sanctions, &Map.take(&1, [:id, :type, :date, :reason, :duration_days]))
    }
  end

  defp group_subtotals?(scope) do
    case Accounts.fetch_school_profile(scope) do
      {:ok, profile} -> profile.bulletin_group_subtotals?
      _ -> false
    end
  end

  # --- Bulletin v2 snapshot pieces --------------------------------------------

  @doc "Whether `term` is the year's last trimester (the end-of-year card)."
  def last_term?(%Scope{} = scope, %Term{} = term) do
    scope
    |> Organization.list_terms(%AcademicYear{id: term.academic_year_id})
    |> Enum.all?(&(&1.position <= term.position))
  end

  # Per teaching context, the period's séquences in order with their competence (or nil).
  defp competences(scope, cg, period) do
    case period_sequences(period) do
      [] ->
        %{}

      seqs ->
        ctx_ids = scope |> Curriculum.list_assignments_for_class(cg) |> Enum.map(& &1.id)
        texts = Assessment.sequence_competences(scope, ctx_ids, Enum.map(seqs, & &1.id))

        Map.new(ctx_ids, fn id ->
          {id,
           Enum.map(
             seqs,
             &%{position: &1.position_in_term, number: &1.number, text: texts[{id, &1.id}]}
           )}
        end)
    end
  end

  defp period_sequences({:trimester, %Term{sequences: seqs}}) when is_list(seqs),
    do: Enum.sort_by(seqs, & &1.position_in_term)

  defp period_sequences({:sequence, %Sequence{} = seq}), do: [seq]
  defp period_sequences(_period), do: []

  defp sequences_per_term({:trimester, %Term{sequences: seqs}}) when is_list(seqs),
    do: length(seqs)

  defp sequences_per_term(_period), do: 1

  # Earlier trimesters' average and rank per student: the published figures when the
  # term is published (what parents saw), else computed now.
  defp prior_terms(scope, cg, {:trimester, %Term{} = term}, template, {terms, inputs}) do
    if BulletinTemplate.show?(template, :previous_terms) do
      terms
      |> Enum.filter(&(&1.position < term.position))
      |> Enum.reduce(%{}, fn earlier, acc ->
        scope
        |> term_results(cg, earlier, inputs)
        |> Enum.reduce(acc, fn {student_id, d}, acc ->
          line = %{position: earlier.position, average: d.moyenne_generale, rank: d.rank}
          Map.update(acc, student_id, [line], &(&1 ++ [line]))
        end)
      end)
    else
      %{}
    end
  end

  defp prior_terms(_scope, _cg, _period, _template, _shared), do: %{}

  defp term_results(scope, cg, term, inputs) do
    results =
      case current_publication(scope, cg, {:trimester, term}, snapshot: true) do
        nil -> Assessment.class_results_for_period(scope, cg, {:trimester, term}, inputs: inputs)
        pub -> pub.snapshot.results
      end

    (results && results.per_student) || %{}
  end

  # The last trimester's card carries the year (spec bulletin v2 §5.5).
  defp annual_summary(scope, cg, {:trimester, %Term{} = term}, template, {terms, inputs, profile}) do
    if BulletinTemplate.show?(template, :annual_summary) and
         Enum.all?(terms, &(&1.position <= term.position)) do
      year = {:annual, Organization.class_year(scope, cg)}
      results = Assessment.class_results_for_period(scope, cg, year, inputs: inputs)

      %{
        per_student:
          Map.new((results && results.per_student) || %{}, fn {id, d} ->
            {id, %{average: d.moyenne_generale, rank: d.rank}}
          end),
        council: council_entry(scope, cg, year, results, profile)
      }
    end
  end

  defp annual_summary(_scope, _cg, _period, _template, _shared), do: nil
end
