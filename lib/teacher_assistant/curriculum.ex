defmodule TeacherAssistant.Curriculum do
  use Ash.Domain, otp_app: :teacher_assistant

  require Ash.Query

  alias TeacherAssistant.Academics.{
    AcademicYear,
    Assessment,
    AssignmentGrid,
    ClassGroup,
    BulletinGroup,
    CoefficientRules,
    CombinedCourse,
    LessonPlan,
    LessonStep,
    ProgressionEntry,
    ProgressionModule,
    ProgressionPlan,
    SchoolTemplates,
    Sequence,
    Subject,
    SubjectCoefficient,
    SubjectExemption,
    TeachingContext,
    TeachingLogEntry
  }

  alias TeacherAssistant.Accounts
  alias TeacherAssistant.Accounts.User
  alias TeacherAssistant.Enrollment
  alias TeacherAssistant.Scope

  resources do
    resource Subject do
      define :deactivate_subject, action: :deactivate
      define :delete_subject, action: :destroy
    end

    resource SubjectCoefficient
    resource SubjectExemption

    resource TeachingContext do
      define :contexts_of_course, action: :for_combined_course, args: [:combined_course_id]
    end

    resource CombinedCourse

    resource ProgressionPlan do
      define :unit_plans, action: :unit_plans
      define :create_course_plan, action: :for_course, args: [:course]
      define :list_progression_plans, action: :for_workspace
    end

    resource ProgressionEntry do
      define :list_progression_entries, action: :for_plan, args: [:progression_plan_id]
    end

    resource ProgressionModule do
      define :list_progression_modules, action: :for_plan, args: [:progression_plan_id]
    end

    resource TeachingLogEntry do
      define :list_logs_for_plan, action: :for_plan, args: [:progression_plan_id]
      define :list_recent_logs, action: :recent, args: [:limit]
    end

    resource LessonPlan do
      define :update_lesson_plan, action: :update
    end

    resource LessonStep do
      define :list_lesson_steps, action: :for_lesson_plan, args: [:lesson_plan_id]
      define :update_lesson_step, action: :update
      define :delete_lesson_step, action: :destroy
      define :move_lesson_step, action: :move, args: [:direction]
    end
  end

  authorization do
    authorize :by_default
  end

  # Every one of `get_teaching_context/2`, `get_course/2`,
  # `get_progression_plan/2` and `get_progression_entry/2` takes the scope
  # first and the id second, so a caller holding the scope never needs to
  # fetch the workspace separately.

  # --- Subject catalog -------------------------------------------------------

  @doc "The per-school subject catalog (see the 2026-09-17 spec, §1)."
  def list_subjects(%Scope{} = scope) do
    Subject
    |> Ash.Query.for_read(:for_workspace, %{}, scope: scope)
    |> Ash.read!()
  end

  def create_subject(%Scope{} = scope, attrs) do
    Subject
    |> Ash.Changeset.for_create(:create, attrs, scope: scope)
    |> Ash.create()
    |> case do
      {:ok, s} ->
        {:ok, s}

      {:error, error} ->
        if duplicate_subject_name?(error), do: {:error, :duplicate_name}, else: {:error, error}
    end
  end

  def update_subject(%Scope{} = scope, %Subject{} = s, attrs) do
    s
    |> Ash.Changeset.for_update(:update, attrs, scope: scope)
    |> Ash.update()
    |> case do
      {:ok, s} ->
        {:ok, s}

      {:error, error} ->
        if duplicate_subject_name?(error), do: {:error, :duplicate_name}, else: {:error, error}
    end
  end

  defp duplicate_subject_name?(%Ash.Error.Invalid{errors: errors}) do
    Enum.any?(errors, fn
      %Ash.Error.Changes.InvalidAttribute{private_vars: pvars} ->
        constraint = Keyword.get(pvars, :constraint)
        is_binary(constraint) and String.contains?(constraint, "unique_subject_name")

      _ ->
        false
    end)
  end

  defp duplicate_subject_name?(_), do: false

  @doc "Whether the scope may manage the subject catalog (admin axis)."
  def can_manage_subjects?(scope), do: Ash.can?({Subject, :create}, scope)

  # --- Coefficient grid ------------------------------------------------------

  @doc "The school's coefficient grid cells, keyed `{subject_id, subsystem, level, serie}`."
  def coefficient_cells(%Scope{} = scope) do
    SubjectCoefficient
    |> Ash.read!(scope: scope)
    |> Map.new(&{{&1.subject_id, &1.subsystem, &1.level, &1.serie}, &1})
  end

  @doc """
  What the grid shows: per subsystem, the school's levels (streamed 2nd-cycle levels
  flagged) and the séries its active-year classes use at streamed levels.
  """
  def coefficient_grid_layout(%Scope{} = scope) do
    {:ok, profile} = Accounts.fetch_school_profile(scope)
    classes = active_classes(scope)

    for subsystem <- SchoolTemplates.grid_subsystems(profile.subsystem) do
      streamed = SchoolTemplates.streams_for(profile.school_type, subsystem).levels

      %{
        subsystem: subsystem,
        levels:
          for(
            level <- SchoolTemplates.levels_for(profile.school_type, subsystem),
            do: %{level: level, streamed?: level in streamed}
          ),
        series:
          classes
          |> Enum.filter(&(&1.subsystem == subsystem and &1.level in streamed and &1.serie))
          |> Enum.map(& &1.serie)
          |> Enum.uniq()
          |> Enum.sort()
      }
    end
  end

  @doc "The active year's assignments, shaped for `CoefficientRules`."
  def grid_assignments(%Scope{} = scope) do
    case TeacherAssistant.Organization.current_academic_year(scope) do
      nil ->
        []

      year ->
        TeachingContext
        |> Ash.Query.filter(academic_year_id == ^year.id)
        |> Ash.Query.load(:class_group)
        |> Ash.read!(scope: scope)
        |> Enum.map(fn tc ->
          %{
            subject_id: tc.subject_id,
            subsystem: tc.subsystem,
            level: tc.level,
            serie: tc.serie,
            class_label: tc.class_group.label,
            override?: tc.coefficient != nil
          }
        end)
    end
  end

  defp active_classes(%Scope{} = scope) do
    case TeacherAssistant.Organization.current_academic_year(scope) do
      nil -> []
      year -> Enrollment.list_class_groups(scope, year)
    end
  end

  @doc "Form token of a grid column: `\"francophone|2nde|C\"`, blank série as `\"\"`."
  def cell_token({subsystem, level, serie}), do: "#{subsystem}|#{level}|#{serie}"

  @grid_subsystems %{"francophone" => :francophone, "anglophone" => :anglophone}
  @groups Map.new(BulletinGroup.values(), &{Atom.to_string(&1), &1})

  @doc """
  Saves the coefficient grid and bulletin groups in one transaction, after
  `CoefficientRules` accepts the whole edit. `params` is form-shaped:
  `%{"cells" => %{subject_id => %{cell_token => "4" | ""}}, "groups" => %{subject_id => "g1_lettres"}}`.
  A missing key keeps the stored value; `""` clears a cell. Tokens with an unknown
  subsystem and subject ids outside the school are ignored. Authorization is the
  per-row admin policy: a forbidden row rolls back every write.
  """
  def update_coefficient_grid(%Scope{} = scope, %{} = params) do
    subjects = Map.new(list_subjects(scope), &{&1.id, &1})
    stored = coefficient_cells(scope)
    cell_changes = parse_cell_changes(Map.get(params, "cells", %{}), subjects)
    group_changes = parse_group_changes(Map.get(params, "groups", %{}), subjects)
    current = Map.new(stored, fn {key, cell} -> {key, cell.coefficient} end)

    optional_changes = parse_optional_changes(Map.get(params, "optional", %{}), subjects)

    with :ok <- check_optional_changes(optional_changes, subjects, scope),
         :ok <-
           CoefficientRules.validate(
             current,
             cell_changes,
             group_changes,
             grid_assignments(scope)
           ),
         {:ok, :ok} <-
           Ash.transact([SubjectCoefficient, Subject], fn ->
             with :ok <- write_cells(cell_changes, stored, scope),
                  :ok <- write_groups(group_changes, subjects, scope) do
               write_optional(optional_changes, subjects, scope)
             end
           end) do
      :ok
    end
  end

  defp parse_cell_changes(cells_params, subjects) do
    for {subject_id, tokens} <- cells_params,
        Map.has_key?(subjects, subject_id),
        {token, value} <- tokens,
        [sub, level, serie] <- [String.split(token, "|")],
        Map.has_key?(@grid_subsystems, sub),
        into: %{} do
      key = {subject_id, @grid_subsystems[sub], level, if(serie == "", do: nil, else: serie)}

      parsed =
        case String.trim(value) do
          "" ->
            nil

          text ->
            case parse_coefficient(text) do
              {:ok, dec} -> dec
              :error -> :invalid
            end
        end

      {key, parsed}
    end
  end

  defp parse_group_changes(groups_params, subjects) do
    for {subject_id, value} <- groups_params, Map.has_key?(subjects, subject_id), into: %{} do
      {subject_id, Map.get(@groups, value, :invalid)}
    end
  end

  defp parse_optional_changes(params, subjects) do
    for {subject_id, value} <- params,
        Map.has_key?(subjects, subject_id),
        value in ["true", "false"],
        into: %{},
        do: {subject_id, value == "true"}
  end

  defp check_optional_changes(changes, subjects, scope) do
    errors =
      for {subject_id, false} <- changes,
          subjects[subject_id].optional?,
          labels = exempted_class_labels(subject_id, scope),
          labels != [],
          into: %{},
          do: {{:optional, subject_id}, [{:has_exemptions, labels}]}

    if errors == %{}, do: :ok, else: {:error, {:invalid, errors}}
  end

  defp exempted_class_labels(subject_id, scope) do
    SubjectExemption
    |> Ash.Query.filter(teaching_context.subject_id == ^subject_id)
    |> Ash.Query.load(teaching_context: :class_group)
    |> Ash.read!(scope: scope)
    |> Enum.map(& &1.teaching_context.class_group.label)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp write_optional(changes, subjects, scope) do
    Enum.reduce_while(changes, :ok, fn {subject_id, optional?}, :ok ->
      subject = subjects[subject_id]

      if subject.optional? == optional? do
        {:cont, :ok}
      else
        case update_subject(scope, subject, %{optional?: optional?}) do
          {:ok, _} -> {:cont, :ok}
          {:error, error} -> {:halt, {:error, error}}
        end
      end
    end)
  end

  defp write_cells(changes, stored, scope) do
    Enum.reduce_while(changes, :ok, fn {key, value}, :ok ->
      case write_cell(key, value, stored[key], scope) do
        :ok -> {:cont, :ok}
        {:ok, _} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp write_cell(_key, nil, nil, _scope), do: :ok
  defp write_cell(_key, nil, cell, scope), do: Ash.destroy(cell, scope: scope)

  defp write_cell({subject_id, subsystem, level, serie}, value, nil, scope) do
    SubjectCoefficient
    |> Ash.Changeset.for_create(
      :create,
      %{
        subject_id: subject_id,
        subsystem: subsystem,
        level: level,
        serie: serie,
        coefficient: value
      },
      scope: scope
    )
    |> Ash.create()
  end

  defp write_cell(_key, value, cell, scope) do
    if Decimal.equal?(value, cell.coefficient),
      do: :ok,
      else:
        cell
        |> Ash.Changeset.for_update(:update, %{coefficient: value}, scope: scope)
        |> Ash.update()
  end

  @doc """
  Allows or forbids class-specific coefficient overrides. Switching them off is
  refused while active-year classes carry one: overrides are never silently ignored
  or deleted (spec D2a §7).
  """
  def set_class_coefficients_allowed(%Scope{} = scope, allowed?) when is_boolean(allowed?) do
    overridden =
      if allowed?,
        do: [],
        else:
          scope
          |> grid_assignments()
          |> Enum.filter(& &1.override?)
          |> Enum.map(& &1.class_label)
          |> Enum.uniq()
          |> Enum.sort()

    if overridden == [],
      do: update_profile(scope, %{class_coefficients_allowed?: allowed?}),
      else: {:error, {:overrides_exist, overridden}}
  end

  @doc "Shows or hides the per-group subtotal rows on bulletins."
  def set_bulletin_group_subtotals(%Scope{} = scope, on?) when is_boolean(on?),
    do: update_profile(scope, %{bulletin_group_subtotals?: on?})

  defp update_profile(scope, attrs) do
    with {:ok, profile} <- Accounts.fetch_school_profile(scope) do
      Accounts.update_school_profile(profile, attrs, scope: scope)
    end
  end

  defp write_groups(changes, subjects, scope) do
    Enum.reduce_while(changes, :ok, fn {subject_id, group}, :ok ->
      subject = subjects[subject_id]

      if subject.bulletin_group == group do
        {:cont, :ok}
      else
        case update_subject(scope, subject, %{bulletin_group: group}) do
          {:ok, _} -> {:cont, :ok}
          {:error, error} -> {:halt, {:error, error}}
        end
      end
    end)
  end

  @doc "Whether the scope may assign teachers and combine courses (admin axis)."
  def can_manage_assignments?(scope), do: Ash.can?({TeachingContext, :create}, scope)

  # --- Teaching-context assignments ------------------------------------------

  @doc """
  Teaching assignments (P2.2): a school-owned TeachingContext with a teacher.
  One teacher per subject per class (partial unique index); assignment requires
  an active school membership.
  """
  def assign_teacher(%Scope{} = scope, %ClassGroup{} = cg, %User{} = teacher, attrs) do
    with :ok <- assignable(scope, teacher),
         {:ok, subject} <- resolve_subject(scope, Map.fetch!(attrs, :subject)) do
      TeachingContext
      |> Ash.Changeset.for_create(
        :create,
        %{
          subject: subject.name,
          subject_id: subject.id,
          weekly_hours: Map.get(attrs, :weekly_hours, 4),
          coefficient: Map.get(attrs, :coefficient),
          level: cg.level,
          serie: cg.serie,
          subsystem: cg.subsystem,
          class_group_id: cg.id,
          teacher_user_id: teacher.id,
          academic_year_id: cg.academic_year_id
        },
        scope: scope
      )
      |> Ash.create()
      |> case do
        {:ok, tc} ->
          {:ok, tc}

        {:error, error} ->
          if already_assigned?(error), do: {:error, :already_assigned}, else: {:error, error}
      end
    end
  end

  # A `%Subject{}`, or a name: the school's subject of that name, created if absent.
  defp resolve_subject(_scope, %Subject{} = subject), do: {:ok, subject}

  defp resolve_subject(%Scope{} = scope, name) when is_binary(name) do
    name = String.trim(name)

    case Enum.find(list_subjects(scope), &(&1.name == name)) do
      %Subject{} = subject -> {:ok, subject}
      nil -> create_subject(scope, %{name: name})
    end
  end

  @doc """
  Gives `tc` to `teacher`. A class of a combined course is never taught apart from
  its course: every member class still on another teacher changes too, in one
  transaction (this also mends a course whose classes ended up with different
  teachers). Returns `{:ok, tc}` updated.
  """
  def reassign_teacher(
        %Scope{} = scope,
        %TeachingContext{combined_course_id: nil} = tc,
        %User{} = teacher
      ) do
    with :ok <- assignable(scope, teacher), do: set_teacher(scope, tc, teacher)
  end

  def reassign_teacher(%Scope{} = scope, %TeachingContext{} = tc, %User{} = teacher) do
    with :ok <- assignable(scope, teacher) do
      Ash.transact([TeachingContext], fn ->
        tc.combined_course_id
        |> contexts_of_course!(scope: scope)
        |> Enum.reject(&(&1.teacher_user_id == teacher.id))
        |> Enum.reduce_while(:ok, fn member, :ok ->
          case set_teacher(scope, member, teacher) do
            {:ok, _} -> {:cont, :ok}
            {:error, _} = error -> {:halt, error}
          end
        end)
        |> case do
          :ok -> get_teaching_context(scope, tc.id)
          error -> error
        end
      end)
      |> case do
        {:ok, {:ok, tc}} -> {:ok, tc}
        {:ok, {:error, _} = error} -> error
        {:error, _} = error -> error
      end
    end
  end

  defp set_teacher(scope, tc, teacher),
    do:
      tc
      |> Ash.Changeset.for_update(:update, %{teacher_user_id: teacher.id}, scope: scope)
      |> Ash.update()

  def set_assignment_coefficient(%Scope{} = scope, %TeachingContext{} = tc, value) do
    with {:ok, %{class_coefficients_allowed?: true}} <- Accounts.fetch_school_profile(scope),
         {:ok, dec} <- parse_coefficient(value) do
      tc
      |> Ash.Changeset.for_update(:update, %{coefficient: dec}, scope: scope)
      |> Ash.update()
    else
      {:ok, %{class_coefficients_allowed?: false}} -> {:error, :class_coefficients_disabled}
      :error -> {:error, :invalid_coefficient}
      {:error, error} -> {:error, error}
    end
  end

  @doc "Removes a class's coefficient override: the grid applies again."
  def clear_assignment_coefficient(%Scope{} = scope, %TeachingContext{} = tc) do
    tc
    |> Ash.Changeset.for_update(:update, %{coefficient: nil}, scope: scope)
    |> Ash.update()
  end

  @doc """
  Active subjects with a grid cell for the class's level and série (the assignable
  ones). A class whose subsystem and level are not a column of the grid (a level typed
  freely, e.g. "6e") is offered every active subject: the grid cannot describe it, so
  it must not leave the class with nothing to assign.
  """
  def subjects_taught_in(%Scope{} = scope, %ClassGroup{} = cg) do
    if class_on_grid?(scope, cg),
      do: subjects_on_grid(scope, cg),
      else: scope |> list_subjects() |> Enum.filter(& &1.active?)
  end

  @doc "Whether the class's subsystem and level are a column of the coefficient grid."
  def class_on_grid?(%Scope{} = scope, %ClassGroup{} = cg) do
    scope
    |> coefficient_grid_layout()
    |> Enum.any?(fn view ->
      view.subsystem == cg.subsystem and Enum.any?(view.levels, &(&1.level == cg.level))
    end)
  end

  defp subjects_on_grid(scope, cg) do
    cells = coefficient_cells(scope)

    scope
    |> list_subjects()
    |> Enum.filter(fn s ->
      s.active? and
        CoefficientRules.resolve(cells, %{
          subject_id: s.id,
          subsystem: cg.subsystem,
          level: cg.level,
          serie: cg.serie
        }) != nil
    end)
  end

  @doc """
  Canonical coefficient parser: accepts a positive `%Decimal{}` or a string that
  parses cleanly to a positive decimal, returning `{:ok, decimal}` or `:error`.
  Shared with the school settings LiveView so the two never drift.
  """
  def parse_coefficient(%Decimal{} = d), do: if(Decimal.positive?(d), do: {:ok, d}, else: :error)

  def parse_coefficient(value) when is_binary(value) do
    case value |> String.trim() |> String.replace(",", ".") |> Decimal.parse() do
      {dec, ""} -> if Decimal.positive?(dec), do: {:ok, dec}, else: :error
      _ -> :error
    end
  end

  def parse_coefficient(_), do: :error

  def remove_assignment(%Scope{} = scope, %TeachingContext{id: id} = tc) do
    has_plans =
      ProgressionPlan
      |> Ash.Query.filter(teaching_context_id == ^id)
      |> Ash.read!(scope: scope) != []

    has_assessments =
      Assessment
      |> Ash.Query.filter(teaching_context_id == ^id)
      |> Ash.read!(scope: scope) != []

    if has_plans or has_assessments do
      {:error, :has_data}
    else
      case Ash.destroy(tc, scope: scope) do
        :ok -> :ok
        {:error, error} -> {:error, error}
      end
    end
  end

  @doc "Students of `tc`'s class who do not take its (optional) subject."
  def exempt_student_ids(%Scope{} = scope, %TeachingContext{id: tc_id}) do
    SubjectExemption
    |> Ash.Query.filter(teaching_context_id == ^tc_id)
    |> Ash.read!(scope: scope)
    |> MapSet.new(& &1.student_id)
  end

  @doc "`exempt_student_ids/2` for several courses in one read: `%{tc_id => MapSet}` (every id present)."
  def exempt_student_ids_by_context(%Scope{}, []), do: %{}

  def exempt_student_ids_by_context(%Scope{} = scope, tc_ids) when is_list(tc_ids) do
    exempt =
      SubjectExemption
      |> Ash.Query.filter(teaching_context_id in ^tc_ids)
      |> Ash.read!(scope: scope)
      |> Enum.group_by(& &1.teaching_context_id, & &1.student_id)

    Map.new(tc_ids, &{&1, MapSet.new(Map.get(exempt, &1, []))})
  end

  @doc """
  Sets who takes an optional subject in a class: among `shown_ids` (the students the
  checklist displayed; default: the whole class), those not in `taking_ids` are
  exempted and the others are not. Students outside `shown_ids` are left as they are. Refused for a compulsory subject
  (`:not_optional`) or an id outside the class (`:unknown_student`); one transaction.
  """
  def set_exemptions(%Scope{} = scope, %TeachingContext{} = tc, taking_ids, shown_ids \\ nil)
      when is_list(taking_ids) do
    tc = Ash.load!(tc, [:catalog_subject, :class_group], scope: scope)
    class_ids = scope |> Enrollment.list_students(tc.class_group) |> MapSet.new(& &1.id)
    # Only the students the checklist showed are changed: one enrolled since it was
    # rendered keeps taking the subject (the default for a later-enrolled student).
    shown = if shown_ids, do: MapSet.new(shown_ids), else: class_ids
    taking = MapSet.new(taking_ids)

    cond do
      not tc.catalog_subject.optional? ->
        {:error, :not_optional}

      not (MapSet.subset?(shown, class_ids) and MapSet.subset?(taking, shown)) ->
        {:error, :unknown_student}

      true ->
        wanted = MapSet.difference(shown, taking)

        existing =
          SubjectExemption
          |> Ash.Query.filter(teaching_context_id == ^tc.id)
          |> Ash.read!(scope: scope)

        stale =
          Enum.filter(
            existing,
            &(MapSet.member?(shown, &1.student_id) and not MapSet.member?(wanted, &1.student_id))
          )

        Ash.transact([SubjectExemption], fn ->
          with :ok <- destroy_exemptions(stale, scope) do
            have = MapSet.new(existing, & &1.student_id)
            create_exemptions(tc, MapSet.difference(wanted, have), scope)
          end
        end)
        |> case do
          {:ok, :ok} -> :ok
          {:error, error} -> {:error, error}
        end
    end
  end

  defp destroy_exemptions(exemptions, scope) do
    Enum.reduce_while(exemptions, :ok, fn e, :ok ->
      case Ash.destroy(e, scope: scope) do
        :ok -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp create_exemptions(tc, student_ids, scope) do
    Enum.reduce_while(student_ids, :ok, fn sid, :ok ->
      SubjectExemption
      |> Ash.Changeset.for_create(:create, %{teaching_context_id: tc.id, student_id: sid},
        scope: scope
      )
      |> Ash.create()
      |> case do
        {:ok, _} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  def list_assignments_for_class(%Scope{} = scope, %ClassGroup{id: cg_id}) do
    TeachingContext
    |> Ash.Query.for_read(:for_class_group, %{class_group_id: cg_id}, scope: scope)
    |> Ash.read!()
  end

  @doc "`list_assignments_for_class/2` for several classes in one read, in the same order."
  def list_assignments_for_classes(%Scope{}, []), do: []

  def list_assignments_for_classes(%Scope{} = scope, class_group_ids) do
    TeachingContext
    |> Ash.Query.for_read(:for_class_groups, %{class_group_ids: class_group_ids}, scope: scope)
    |> Ash.read!()
  end

  @doc """
  Sibling `TeachingContext`s eligible to be combined with `ctx` via
  `combine_course/2`: same workspace, academic year, subject and teacher,
  attached to a (different) class, and not already part of a combined
  course. Used to populate the "teach together" picker.
  """
  def combinable_siblings(%Scope{} = scope, %TeachingContext{} = ctx) do
    TeachingContext
    |> Ash.Query.for_read(
      :combinable_siblings,
      %{
        academic_year_id: ctx.academic_year_id,
        subject: ctx.subject,
        teacher_user_id: ctx.teacher_user_id,
        exclude_id: ctx.id
      },
      scope: scope
    )
    # `TeachingContext` is multitenant, and this read's `prepare` also loads
    # the (multitenant) `:class_group` relationship — Ash propagates the
    # query's scope to the load.
    |> Ash.read!()
  end

  def list_assignments_for_user(
        %Scope{} = scope,
        %AcademicYear{id: year_id},
        %User{id: user_id}
      ) do
    TeachingContext
    |> Ash.Query.for_read(
      :for_workspace_year_teacher,
      %{
        academic_year_id: year_id,
        teacher_user_id: user_id
      },
      scope: scope
    )
    # See the comment in `combinable_siblings/2`: this read loads `:class_group`.
    |> Ash.read!()
  end

  defp assignable(%Scope{} = scope, %User{} = teacher) do
    case Accounts.fetch_school_membership(scope, teacher) do
      {:ok, _membership} -> :ok
      {:error, :not_a_member} -> {:error, :not_assignable}
    end
  end

  defp already_assigned?(%Ash.Error.Invalid{errors: errors}) do
    Enum.any?(errors, &already_assigned?/1)
  end

  defp already_assigned?(%Ash.Error.Changes.InvalidAttribute{private_vars: private_vars}) do
    constraint = private_vars[:constraint]
    is_binary(constraint) and String.contains?(constraint, "unique_school_assignment")
  end

  defp already_assigned?(_error), do: false

  # --- Combined courses & teaching units -------------------------------------

  @doc """
  Combines two or more `TeachingContext`s into a fresh `CombinedCourse`.

  All contexts must share the same `teacher_user_id` and `subject`, and none
  may already belong to a course. The transactional create/stamp/plan work runs
  in `CombinedCourse`'s `:combine` action; the validations here return the bare
  error atoms (`:need_two`, `:teacher_mismatch`, `:subject_mismatch`,
  `:already_combined`) that call sites match on.
  """
  def combine_course(%Scope{} = scope, contexts) when is_list(contexts) do
    with :ok <- validate_count(contexts),
         :ok <- validate_same_teacher(contexts),
         :ok <- validate_same_subject(contexts),
         :ok <- validate_not_already_combined(contexts) do
      CombinedCourse
      |> Ash.ActionInput.for_action(:combine, %{contexts: contexts}, scope: scope)
      |> Ash.run_action()
    end
  end

  defp validate_count(contexts) when length(contexts) >= 2, do: :ok
  defp validate_count(_contexts), do: {:error, :need_two}

  defp validate_same_teacher(contexts) do
    contexts
    |> Enum.map(& &1.teacher_user_id)
    |> Enum.uniq()
    |> case do
      [_single] -> :ok
      _ -> {:error, :teacher_mismatch}
    end
  end

  defp validate_same_subject(contexts) do
    contexts
    |> Enum.map(& &1.subject)
    |> Enum.uniq()
    |> case do
      [_single] -> :ok
      _ -> {:error, :subject_mismatch}
    end
  end

  defp validate_not_already_combined(contexts) do
    if Enum.any?(contexts, & &1.combined_course_id) do
      {:error, :already_combined}
    else
      :ok
    end
  end

  @doc """
  Splits a `CombinedCourse` apart via its `:split` action: unlinks every member
  context, destroys the course's shared `ProgressionPlan`, then destroys the
  course. Returns `:ok`, or `{:error, error}` (e.g. `Ash.Error.Forbidden`).
  """
  def split_course(%Scope{} = scope, %CombinedCourse{} = course) do
    CombinedCourse
    |> Ash.ActionInput.for_action(:split, %{course: course}, scope: scope)
    |> Ash.run_action()
    |> case do
      {:error, error} -> {:error, error}
      _ -> :ok
    end
  end

  @doc """
  Fetches a `CombinedCourse` by id, scoped to the scope's school.
  Replaces the old unscoped `get_by: [:id]` code interface.
  """
  def get_course(%Scope{} = scope, id), do: Ash.get(CombinedCourse, id, scope: scope)

  @doc """
  Lists the teaching units assigned to `user` in the scope's school/`year`:
  each is either `{:solo, %TeachingContext{}}` or `{:course, %CombinedCourse{}}` —
  contexts sharing a `combined_course_id` collapse into a single course entry
  (once per course), everything else stays solo.
  """
  def list_units_for_user(%Scope{} = scope, %AcademicYear{} = year, %User{} = user) do
    contexts = list_assignments_for_user(scope, year, user)

    {units, _seen} =
      Enum.reduce(contexts, {[], MapSet.new()}, fn ctx, {units, seen} ->
        case ctx.combined_course_id do
          nil ->
            {[{:solo, ctx} | units], seen}

          course_id ->
            if MapSet.member?(seen, course_id) do
              {units, seen}
            else
              {:ok, course} = get_course(scope, course_id)
              {[{:course, course} | units], MapSet.put(seen, course_id)}
            end
        end
      end)

    Enum.reverse(units)
  end

  @doc """
  Scope-aware teaching-*unit* listing for the class switcher: contexts
  belonging to the same combined course collapse into a single
  `{:course, %CombinedCourse{}}` entry (via `list_units_for_user/3`);
  everything else stays `{:solo, %TeachingContext{}}`. Returns `[]` when there
  is no current academic year.
  """
  def list_units_for_scope(
        %TeacherAssistant.Scope{
          current_workspace: ws,
          current_academic_year: year,
          current_user: user
        } = scope
      ) do
    cond do
      is_nil(ws) or is_nil(year) -> []
      true -> list_units_for_user(scope, year, user)
    end
  end

  @doc """
  The course a teaching context belongs to, as its teacher sees it: `{label, contexts}`
  — a combined course's label and every member context, or « Matière · Classe » and the
  context alone. Each context has its `class_group` loaded; members come in class order
  and a member with no class yet is skipped.
  """
  def course_of_context(%Scope{} = scope, %TeachingContext{combined_course_id: nil} = ctx) do
    ctx = Ash.load!(ctx, :class_group, scope: scope)
    {"#{ctx.subject} · #{ctx.class_group.label}", [ctx]}
  end

  def course_of_context(%Scope{} = scope, %TeachingContext{combined_course_id: id}) do
    {:ok, course} = get_course(scope, id)

    contexts =
      id
      |> contexts_of_course!(scope: scope)
      # `:class_group` is multitenant: the load needs the scope.
      |> Ash.load!(:class_group, scope: scope)
      |> Enum.reject(&is_nil(&1.class_group))
      |> Enum.sort_by(&SchoolTemplates.class_sort_key(&1.class_group))

    {course.label, contexts}
  end

  @doc """
  The union roster of a `CombinedCourse`: every student of every member class,
  grouped by class (each group carries its own `class_group` and
  `teaching_context`, so a mark can always be routed back to the right context).
  Marks stay per-student, per-context — this is purely a read shape for the
  combined marks page; it never merges rosters across classes into one flat
  list. Skips a member context with no `class_group` yet.
  """
  def list_union_students(%Scope{} = scope, %CombinedCourse{id: id}) do
    id
    |> contexts_of_course!(scope: scope)
    # `:class_group` is also multitenant — Ash needs a scope to resolve the load.
    |> Ash.load!(:class_group, scope: scope)
    |> Enum.reject(&is_nil(&1.class_group))
    |> Enum.map(fn ctx ->
      %{
        teaching_context: ctx,
        class_group: ctx.class_group,
        students: Enrollment.list_students(scope, ctx.class_group)
      }
    end)
    |> Enum.sort_by(&String.downcase(&1.class_group.label))
  end

  # --- Progression plans -------------------------------------------------

  @doc """
  Owner-scoped single-plan lookup (IDOR guard): `id` must name a plan of
  the scope's school. Returns `{:error, :not_found}` (not an Ash error struct)
  so call sites can pattern-match the bare atom as before.
  """
  def fetch_owned_plan(%Scope{} = scope, id) do
    ProgressionPlan
    |> Ash.Query.for_read(:owned, %{id: id}, scope: scope)
    |> Ash.read_one()
    |> case do
      {:ok, nil} -> {:error, :not_found}
      result -> result
    end
  end

  @doc """
  Fetches a `ProgressionPlan` by id, scoped to the scope's school.
  Replaces the old unscoped `get_by: [:id]` code interface.
  """
  def get_progression_plan(%Scope{} = scope, id),
    do: Ash.get(ProgressionPlan, id, scope: scope)

  # --- Progression entries ------------------------------------------------

  @doc """
  Owner-scoped single-entry lookup (IDOR guard): `id` must name an entry
  whose plan belongs to the scope's school.
  """
  def fetch_owned_entry(%Scope{} = scope, id) do
    ProgressionEntry
    |> Ash.Query.for_read(:owned, %{id: id}, scope: scope)
    |> Ash.read_one()
    |> case do
      {:ok, nil} -> {:error, :not_found}
      result -> result
    end
  end

  @doc """
  Fetches a `ProgressionEntry` by id, scoped to the scope's school.
  Replaces the old unscoped `get_by: [:id]` code interface.
  """
  def get_progression_entry(%Scope{} = scope, id),
    do: Ash.get(ProgressionEntry, id, scope: scope)

  @doc """
  The "prepare a lesson" cartouche bundle for a progression entry: the
  entry (with its module loaded), its plan, its teaching context, the
  linked class group (if any), the active academic year, and the class's
  headcount. Owner-scoped end to end — every lookup is workspace-filtered,
  so a foreign entry id resolves to `{:error, :not_found}` (IDOR guard).
  """
  def fetch_owned_entry_with_context(%Scope{} = scope, entry_id) do
    with {:ok, entry} <- fetch_owned_entry(scope, entry_id),
         {:ok, plan} <- fetch_owned_plan(scope, entry.progression_plan_id),
         {:ok, ctx} <- fetch_owned_teaching_context(scope, plan.teaching_context_id) do
      # `:progression_module` is also multitenant — pass the scope to the load.
      entry = Ash.load!(entry, :progression_module, scope: scope)
      class_group = load_owned_class_group(ctx.class_group_id, scope)
      effectif = if class_group, do: length(Enrollment.list_students(scope, class_group)), else: 0

      {:ok,
       %{
         entry: entry,
         plan: plan,
         ctx: ctx,
         class_group: class_group,
         year: TeacherAssistant.Organization.current_academic_year(scope),
         effectif: effectif
       }}
    end
  end

  defp load_owned_class_group(nil, _scope), do: nil

  defp load_owned_class_group(id, %Scope{} = scope) do
    case Enrollment.fetch_owned_class_group(scope, id) do
      {:ok, cg} -> cg
      _ -> nil
    end
  end

  # --- Progression modules -------------------------------------------------

  @doc """
  Owner-scoped single-module lookup (IDOR guard): `id` must name a module
  whose plan belongs to the scope's school.
  """
  def fetch_owned_module(%Scope{} = scope, id) do
    ProgressionModule
    |> Ash.Query.for_read(:owned, %{id: id}, scope: scope)
    |> Ash.read_one()
    |> case do
      {:ok, nil} -> {:error, :not_found}
      result -> result
    end
  end

  # --- Lesson plans & steps -------------------------------------------------

  @doc """
  The (at most one) `LessonPlan` for a progression entry, or `nil`.
  """
  def get_lesson_plan_for_entry(%Scope{} = scope, entry_id) do
    LessonPlan
    |> Ash.Query.for_read(:for_entry, %{progression_entry_id: entry_id}, scope: scope)
    |> Ash.read_one!()
  end

  @doc """
  Gets or creates the `LessonPlan` for a progression entry ("préparer" /
  fiche de préparation). Race-safe: if two requests lose to each other on
  the first open, the `unique_entry` identity rejects the second insert and
  this re-fetches the winner rather than erroring or duplicating.
  """
  def ensure_lesson_plan(%Scope{} = scope, %ProgressionEntry{} = entry, %TeachingContext{}) do
    case get_lesson_plan_for_entry(scope, entry.id) do
      %LessonPlan{} = lp ->
        {:ok, lp}

      nil ->
        case create_lesson_plan_from_entry(scope, entry) do
          {:ok, lp} ->
            {:ok, lp}

          {:error, error} ->
            case get_lesson_plan_for_entry(scope, entry.id) do
              %LessonPlan{} = lp -> {:ok, lp}
              nil -> {:error, error}
            end
        end
    end
  end

  defp create_lesson_plan_from_entry(%Scope{} = scope, %ProgressionEntry{} = entry) do
    duration =
      entry.planned_hours
      |> Decimal.mult(60)
      |> Decimal.round(0)
      |> Decimal.to_integer()

    attrs = %{
      progression_entry_id: entry.id,
      titre: entry.lesson_title,
      competence_attendue: entry.competence_visee,
      duration_minutes: duration
    }

    LessonPlan
    |> Ash.Changeset.for_create(:create, attrs, scope: scope)
    |> Ash.create()
  end

  @doc """
  Appends a new step to a lesson plan at the next free position
  (`max(position) + 1`, or `1` for the first step).
  """
  def add_lesson_step(%Scope{} = scope, %LessonPlan{} = lp, attrs \\ %{}) do
    next =
      lp.id
      |> list_lesson_steps!(scope: scope)
      |> Enum.map(& &1.position)
      |> Enum.max(fn -> 0 end)
      |> Kernel.+(1)

    attrs =
      attrs
      |> Map.put(:lesson_plan_id, lp.id)
      |> Map.put_new(:position, next)

    LessonStep
    |> Ash.Changeset.for_create(:create, attrs, scope: scope)
    |> Ash.create()
  end

  @doc """
  Owner-scoped single-step lookup (IDOR guard): `id` must name a step of
  `lp`.
  """
  def fetch_owned_lesson_step(%Scope{} = scope, id, %LessonPlan{id: lp_id}) do
    LessonStep
    |> Ash.Query.for_read(:owned, %{id: id, lesson_plan_id: lp_id}, scope: scope)
    |> Ash.read_one()
    |> case do
      {:ok, nil} -> {:error, :not_found}
      result -> result
    end
  end

  # --- Teaching contexts ----------------------------------------------------

  def fetch_owned_teaching_context(%Scope{} = scope, id) do
    TeachingContext
    |> Ash.Query.for_read(:owned, %{id: id}, scope: scope)
    |> Ash.read_one()
    |> case do
      {:ok, nil} -> {:error, :not_found}
      result -> result
    end
  end

  @doc """
  Fetches a teaching context the scope's user may open in the teacher workspace.

  The workspace is shared by all staff, so the user must be the *assigned*
  teacher of the context (`teacher_user_id`); otherwise a colleague could open
  another teacher's roster and marks by id.
  """
  def fetch_assigned_teaching_context(
        %Scope{
          current_user: %User{id: user_id}
        } = scope,
        id
      ) do
    TeachingContext
    |> Ash.Query.for_read(
      :assigned_in_school,
      %{
        id: id,
        teacher_user_id: user_id
      },
      scope: scope
    )
    |> Ash.read_one()
    |> case do
      {:ok, nil} -> {:error, :not_found}
      result -> result
    end
  end

  def fetch_assigned_teaching_context(%Scope{}, _id), do: {:error, :not_found}

  @doc """
  Fetches a `TeachingContext` by id, scoped to the scope's school.
  Replaces the old unscoped `get_by: [:id]` code interface: every lookup must
  now run under a scope.
  """
  def get_teaching_context(%Scope{} = scope, id),
    do: Ash.get(TeachingContext, id, scope: scope)

  @doc """
  Display label for a teaching unit as shown in the class switcher: the
  course label for `{:course, _}`, or the usual context label for
  `{:solo, _}`.
  """
  def unit_label({:course, %CombinedCourse{label: label}}), do: label
  def unit_label({:solo, %TeachingContext{} = ctx}), do: teaching_context_label(ctx)

  @doc """
  The context id to select when a teaching unit's switcher row is picked —
  a representative member context for `{:course, _}` (so the existing
  `/teacher/select-context/:id` route still resolves it), or the context's
  own id for `{:solo, _}`.
  """
  def unit_select_id(%Scope{} = scope, {:course, %CombinedCourse{} = course}) do
    course.id
    |> contexts_of_course!(scope: scope)
    |> List.first()
    |> Map.fetch!(:id)
  end

  def unit_select_id(%Scope{} = _scope, {:solo, %TeachingContext{id: id}}), do: id

  defp teaching_context_label(%{subject: subject, class_group: %{label: label}})
       when is_binary(label),
       do: "#{subject} — #{label}"

  defp teaching_context_label(%{level: level, subject: subject}), do: "#{level} · #{subject}"

  # --- Progression plans (writes) -------------------------------------------

  def create_progression_plan(%Scope{} = scope, %TeachingContext{} = ctx, attrs) do
    attrs =
      attrs
      |> Map.put(:teaching_context_id, ctx.id)
      |> Map.put(:academic_year_id, ctx.academic_year_id)

    ProgressionPlan
    |> Ash.Changeset.for_create(:create, attrs, scope: scope)
    |> Ash.create()
  end

  @doc """
  Creates a draft `ProgressionPlan` and its entries from imported rows in a
  single transaction (via the `ProgressionPlan.:import` generic action). Rolls
  back entirely on any failure (no orphan plan) and defers notifications until
  after commit. Owner-scoped: the teaching context must belong to the scope's
  school, else `{:error, :not_found}`.
  """
  def import_progression_plan(
        %Scope{} = scope,
        %{teaching_context_id: ctx_id} = attrs,
        rows
      ) do
    with {:ok, ctx} <- fetch_owned_teaching_context(scope, ctx_id) do
      ProgressionPlan
      |> Ash.ActionInput.for_action(
        :import,
        %{
          teaching_context: ctx,
          title: attrs.title,
          rows: rows
        },
        scope: scope
      )
      |> Ash.run_action()
    end
  end

  def duplicate_progression_plan(%Scope{} = scope, %ProgressionPlan{} = plan, overrides) do
    attrs = %{
      title: Map.get(overrides, :title, plan.title <> " (copy)"),
      status: :draft,
      template: Map.get(overrides, :template, false),
      teaching_context_id: plan.teaching_context_id,
      academic_year_id: plan.academic_year_id
    }

    with {:ok, copy} <-
           ProgressionPlan
           |> Ash.Changeset.for_create(:create, attrs, scope: scope)
           |> Ash.create() do
      for m <- list_progression_modules!(plan.id, scope: scope) do
        {:ok, new_m} =
          ProgressionModule
          |> Ash.Changeset.for_create(
            if(m.default?, do: :create_default_bucket, else: :create),
            %{
              title: m.title,
              position: m.position,
              progression_plan_id: copy.id
            },
            scope: scope
          )
          |> Ash.create()

        new_m =
          if m.sequence_id do
            {:ok, nm} =
              new_m
              |> Ash.Changeset.for_update(:update, %{sequence_id: m.sequence_id}, scope: scope)
              |> Ash.update()

            nm
          else
            new_m
          end

        for e <- m.entries do
          ProgressionEntry
          |> Ash.Changeset.for_create(
            :create,
            %{
              lesson_title: e.lesson_title,
              planned_hours: e.planned_hours,
              entry_type: e.entry_type,
              week_no: e.week_no,
              position: e.position,
              famille_de_situations: e.famille_de_situations,
              categories_action: e.categories_action,
              competence_visee: e.competence_visee,
              completed?: e.completed?,
              progression_plan_id: copy.id,
              progression_module_id: new_m.id,
              sequence_id: e.sequence_id
            },
            scope: scope
          )
          |> Ash.create!()
        end
      end

      {:ok, copy}
    end
  end

  def ensure_default_module(%Scope{} = scope, %ProgressionPlan{id: plan_id}) do
    ProgressionModule
    |> Ash.Query.filter(progression_plan_id == ^plan_id and default? == true)
    |> Ash.read_one(scope: scope)
    |> case do
      {:ok, %ProgressionModule{} = m} ->
        {:ok, m}

      {:ok, nil} ->
        pos = module_count(plan_id, scope) + 1

        ProgressionModule
        |> Ash.Changeset.for_create(
          :create_default_bucket,
          %{
            title: "Général",
            position: pos,
            progression_plan_id: plan_id
          },
          scope: scope
        )
        |> Ash.create()
    end
  end

  def create_module(%Scope{} = scope, %ProgressionPlan{id: plan_id}, attrs) do
    pos = module_count(plan_id, scope) + 1

    ProgressionModule
    |> Ash.Changeset.for_create(
      :create,
      Map.merge(attrs, %{
        position: pos,
        progression_plan_id: plan_id
      }),
      scope: scope
    )
    |> Ash.create()
  end

  def rename_module(%Scope{} = scope, %ProgressionModule{} = m, title),
    do:
      m
      |> Ash.Changeset.for_update(:update, %{title: title}, scope: scope)
      |> Ash.update()

  def set_entry_completed(%Scope{} = scope, %ProgressionEntry{} = e, completed?)
      when is_boolean(completed?),
      do:
        e
        |> Ash.Changeset.for_update(:update, %{completed?: completed?}, scope: scope)
        |> Ash.update()

  @doc """
  Sets `sequence_id` on `m` and cascades it to every entry currently in the
  module. `sequence_id` must name a `Sequence` in `m`'s own workspace — a
  foreign or non-existent id is rejected with `{:error, :invalid}` before
  anything is written (defence in depth next to the composite foreign key,
  which ties this reference to `m`'s tenant at the database).
  """
  def assign_module_sequence(%Scope{} = scope, %ProgressionModule{} = m, sequence_id) do
    with {:ok, %Sequence{}} <- fetch_owned_sequence(sequence_id, scope),
         {:ok, m} <-
           m
           |> Ash.Changeset.for_update(:update, %{sequence_id: sequence_id}, scope: scope)
           |> Ash.update() do
      entries_in_module(m.id, scope)
      |> Enum.each(fn e -> update_progression_entry(scope, e, %{sequence_id: sequence_id}) end)

      {:ok, m}
    end
  end

  # `sequence_id` must name a `Sequence` in the scope's school — a foreign or
  # non-existent id is normalized to `{:error, :invalid}` (never a bare
  # `Ash.get/2` miss) before any write is attempted.
  defp fetch_owned_sequence(sequence_id, %Scope{} = scope) do
    case Ash.get(Sequence, sequence_id, scope: scope) do
      {:ok, seq} -> {:ok, seq}
      _ -> {:error, :invalid}
    end
  end

  def update_module_credit(%Scope{} = scope, %ProgressionModule{} = m, credit),
    do:
      m
      |> Ash.Changeset.for_update(:update, %{credit_hours: credit}, scope: scope)
      |> Ash.update()

  def delete_module(%Scope{}, %ProgressionModule{default?: true}), do: {:error, :default_bucket}

  def delete_module(%Scope{} = scope, %ProgressionModule{} = m) do
    with {:ok, plan} <- get_progression_plan(scope, m.progression_plan_id),
         {:ok, bucket} <- ensure_default_module(scope, plan),
         :ok <- move_entries_to(scope, m, bucket) do
      Ash.destroy(m, scope: scope)
    end
  end

  defp move_entries_to(%Scope{} = scope, %ProgressionModule{} = m, bucket) do
    base = entry_count(bucket.id, scope)

    entries_in_module(m.id, scope)
    |> Enum.with_index(base + 1)
    |> Enum.reduce_while(:ok, fn {e, pos}, :ok ->
      case update_progression_entry(scope, e, %{progression_module_id: bucket.id, position: pos}) do
        {:ok, _} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  def add_progression_entry(
        %Scope{} = scope,
        %ProgressionModule{
          id: module_id,
          progression_plan_id: plan_id,
          sequence_id: module_seq
        },
        attrs
      ) do
    pos = entry_count(module_id, scope) + 1

    attrs =
      attrs
      |> Map.put(:progression_plan_id, plan_id)
      |> Map.put(:progression_module_id, module_id)
      |> Map.put(:position, pos)
      |> Map.put_new(:sequence_id, module_seq)

    ProgressionEntry
    |> Ash.Changeset.for_create(:create, attrs, scope: scope)
    |> Ash.create()
  end

  def update_progression_entry(%Scope{} = scope, %ProgressionEntry{} = e, attrs),
    do:
      e
      |> Ash.Changeset.for_update(:update, attrs, scope: scope)
      |> Ash.update()

  def delete_progression_entry(%Scope{} = scope, %ProgressionEntry{} = e),
    do: Ash.destroy(e, scope: scope)

  @doc """
  Applies a validated drag-and-drop layout to a plan (module reorder + entry
  moves), transactionally via the `ProgressionPlan.:apply_layout` action.
  Returns `{:error, :invalid_layout}` when the layout's module/entry id-sets
  do not match the plan's exactly (checked here so the bare atom never crosses
  the action boundary).
  """
  def apply_layout(%Scope{} = scope, %ProgressionPlan{id: plan_id} = plan, layout)
      when is_list(layout) do
    current_modules =
      ProgressionModule
      |> Ash.Query.filter(progression_plan_id == ^plan_id)
      |> Ash.read!(scope: scope)

    current_entries =
      ProgressionEntry
      |> Ash.Query.filter(progression_plan_id == ^plan_id)
      |> Ash.read!(scope: scope)

    layout_module_ids = Enum.map(layout, & &1["module_id"])
    layout_entry_ids = Enum.flat_map(layout, & &1["entry_ids"])

    cond do
      not id_set_matches?(layout_module_ids, Enum.map(current_modules, & &1.id)) ->
        {:error, :invalid_layout}

      not id_set_matches?(layout_entry_ids, Enum.map(current_entries, & &1.id)) ->
        {:error, :invalid_layout}

      true ->
        ProgressionPlan
        |> Ash.ActionInput.for_action(:apply_layout, %{plan: plan, layout: layout}, scope: scope)
        |> Ash.run_action()
    end
  end

  defp id_set_matches?(a, b), do: MapSet.new(a) == MapSet.new(b) and length(a) == length(b)

  def coverage_for_plan(%Scope{} = scope, %ProgressionPlan{id: plan_id}) do
    entries = list_progression_entries!(plan_id, scope: scope)
    logs = list_logs_for_plan!(plan_id, scope: scope)
    TeacherAssistant.Academics.Coverage.summarize(entries, logs)
  end

  # --- Teaching log ---------------------------------------------------------

  @doc """
  Logs teaching under the scope's school. `attrs[:progression_entry_id]` must
  name a `ProgressionEntry` in that school — a foreign or non-existent id is
  rejected with `{:error, :invalid}` before anything is written (same rationale
  as `assign_module_sequence/3`: defence in depth next to the composite foreign
  key, which ties this reference to the tenant at the database).
  """
  def log_teaching(%Scope{} = scope, attrs) do
    entry_id = attrs[:progression_entry_id] || attrs["progression_entry_id"]

    with {:ok, %ProgressionEntry{}} <- fetch_owned_progression_entry(entry_id, scope) do
      TeachingLogEntry
      |> Ash.Changeset.for_create(:create, attrs, scope: scope)
      |> Ash.create()
    end
  end

  defp fetch_owned_progression_entry(entry_id, %Scope{} = scope) do
    case Ash.get(ProgressionEntry, entry_id, scope: scope) do
      {:ok, entry} -> {:ok, entry}
      _ -> {:error, :invalid}
    end
  end

  # --- Progression module/entry counts (private) ----------------------------

  defp module_count(plan_id, %Scope{} = scope) do
    ProgressionModule
    |> Ash.Query.filter(progression_plan_id == ^plan_id)
    |> Ash.count!(scope: scope)
  end

  defp entry_count(module_id, %Scope{} = scope) do
    ProgressionEntry
    |> Ash.Query.filter(progression_module_id == ^module_id)
    |> Ash.count!(scope: scope)
  end

  defp entries_in_module(module_id, %Scope{} = scope) do
    ProgressionEntry
    |> Ash.Query.filter(progression_module_id == ^module_id)
    |> Ash.Query.sort(position: :asc)
    |> Ash.read!(scope: scope)
  end

  # --- Assignments overview (spec J2) ----------------------------------------------

  @doc "The school's classes × subjects grid, teacher loads and members (active year)."
  def assignment_overview(%Scope{} = scope) do
    {:ok, profile} = Accounts.fetch_school_profile(scope)
    members = Accounts.list_members(scope)

    {classes, contexts} =
      case TeacherAssistant.Organization.current_academic_year(scope) do
        nil ->
          {[], []}

        year ->
          {scope
           |> Enrollment.list_class_groups(year)
           |> Enum.sort_by(&SchoolTemplates.class_sort_key/1),
           TeachingContext
           |> Ash.Query.filter(academic_year_id == ^year.id)
           |> Ash.read!(scope: scope)}
      end

    %{
      classes: classes,
      subjects: list_subjects(scope),
      contexts: contexts,
      cells: coefficient_cells(scope),
      school_hours: profile.statutory_hours,
      services: Map.new(members, &{&1.user_id, &1.statutory_hours})
    }
    |> AssignmentGrid.build()
    |> Map.put(:members, members)
  end

  @doc """
  Per class id, the subjects the coefficient grid expects in that class that
  have no assignment yet, sorted by name (spec 2026-10-08 §1). Three reads,
  whatever the number of classes.
  """
  def unassigned_subjects_by_class(%Scope{} = scope, classes),
    do:
      scope
      |> assignment_status_by_class(classes)
      |> Map.new(fn {id, s} -> {id, s.unassigned} end)

  @doc """
  Per class id, `%{assigned: count, unassigned: subjects}`: how many assignments the
  class has and the expected subjects still without one (see
  `unassigned_subjects_by_class/2`), from the same three reads.
  """
  def assignment_status_by_class(%Scope{} = scope, classes) do
    cells = coefficient_cells(scope)
    subjects = list_subjects(scope)
    pairs = assigned_pairs(scope, classes)
    assigned = MapSet.new(pairs)
    counts = Enum.frequencies_by(pairs, &elem(&1, 0))

    Map.new(classes, fn c ->
      {c.id,
       %{
         assigned: Map.get(counts, c.id, 0),
         unassigned:
           subjects
           |> Enum.filter(
             &(not MapSet.member?(assigned, {c.id, &1.id}) and
                 AssignmentGrid.expected?(cells, c, &1))
           )
           |> Enum.sort_by(&String.downcase(&1.name))
       }}
    end)
  end

  defp assigned_pairs(scope, classes) do
    class_ids = Enum.map(classes, & &1.id)

    TeachingContext
    |> Ash.Query.filter(class_group_id in ^class_ids)
    |> Ash.Query.select([:class_group_id, :subject_id])
    |> Ash.read!(scope: scope)
    |> Enum.map(&{&1.class_group_id, &1.subject_id})
  end

  @doc "The class's assignment for a subject, or nil."
  def assignment_at(%Scope{} = scope, %ClassGroup{} = cg, subject_id) do
    scope |> list_assignments_for_class(cg) |> Enum.find(&(&1.subject_id == subject_id))
  end

  @doc """
  Puts `user_id` on the class × subject cell with `hours` a week: assigns when the
  cell is empty, else reassigns and updates the hours. A combined course is refused
  here (it is changed on the class page).
  """
  def place_assignment(%Scope{} = scope, %ClassGroup{} = cg, %Subject{} = subject, user_id, hours) do
    with {:ok, %ClassGroup{} = cg} <- Enrollment.fetch_owned_class_group(scope, cg.id),
         {:ok, hours} <- parse_weekly_hours(hours),
         {:ok, teacher} <- member_user(scope, user_id) do
      case assignment_at(scope, cg, subject.id) do
        nil ->
          assign_teacher(scope, cg, teacher, %{subject: subject, weekly_hours: hours})

        %TeachingContext{combined_course_id: cc} when not is_nil(cc) ->
          {:error, :combined}

        tc ->
          with {:ok, tc} <- reassign_teacher(scope, tc, teacher) do
            tc
            |> Ash.Changeset.for_update(:update, %{weekly_hours: hours}, scope: scope)
            |> Ash.update()
          end
      end
    end
  end

  defp member_user(scope, user_id) when is_binary(user_id) do
    case Accounts.fetch_school_membership(scope, %User{id: user_id}) do
      {:ok, m} -> {:ok, m |> Ash.load!(:user, scope: scope) |> Map.fetch!(:user)}
      _ -> {:error, :not_assignable}
    end
  end

  defp member_user(_scope, _), do: {:error, :not_assignable}

  defp parse_weekly_hours(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {n, ""} when n in 1..40 -> {:ok, n}
      _ -> {:error, :invalid_hours}
    end
  end

  defp parse_weekly_hours(_), do: {:error, :invalid_hours}
end
