defmodule TeacherAssistant.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :teacher_assistant

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  One-time repair (2026-12-13): moves the marks left on a pupil's old class by a class
  change made before `Enrollment.transfer/3` took them along. Prints, per school, how
  many moved, how many old copies equal to the new class's mark were removed, and how
  many stay (no matching evaluation in the new class). Safe to run
  again: it then moves nothing.

      bin/teacher_assistant eval 'TeacherAssistant.Release.move_stranded_marks()'
  """
  def move_stranded_marks do
    load_app()

    {:ok, _, _} =
      Ecto.Migrator.with_repo(TeacherAssistant.Repo, fn repo ->
        %{rows: rows} = repo.query!("SELECT DISTINCT workspace_id FROM marks")

        for [id] <- rows do
          workspace_id = Ecto.UUID.load!(id)
          result = TeacherAssistant.Academics.StrandedMarks.move(workspace_id)

          IO.puts(
            "#{workspace_id}: #{result.moved} moved, #{result.duplicates} duplicates removed, #{result.left} left"
          )
        end
      end)

    :ok
  end

  @doc """
  One-time tidying of misfiled evaluations in one school (2026-12-13, see
  `TeacherAssistant.Academics.SequenceCleanup`), as the member `actor_id`: each change
  is in that school's « Gestion des notes » history, can be undone there, and tells the
  teacher. Runs in the live app (rpc), so the teachers' bells update:

      bin/teacher_assistant rpc 'TeacherAssistant.Release.tidy_sequences("<school id>", "<member id>", archive: 3, move_named: true, move: [{"<evaluation id>", 1}])'

  Without `apply: true` it changes nothing and prints what it would do on today's data
  (a listed move out of the archived séquence then shows in both lists).

  In that order: `move_named: true` moves the evaluations named « Séquence N » to
  séquence N when it has none of their course; `move: [{id, n}]` moves those
  evaluations to séquence n; `archive: n` then archives every evaluation left in
  séquence n; `best_of: [teacher id]` then, in those teachers' courses with several
  evaluations in a séquence, gives each pupil their best mark in one of them and
  archives the others. Prints one line per change. Safe to run again: what is done is
  not found again.
  """
  def tidy_sequences(workspace_id, actor_id, opts) do
    alias TeacherAssistant.Academics.SequenceCleanup

    reason = fn text -> if opts[:apply] == true, do: text, else: :preview end

    with {:ok, actor} <- Ash.get(TeacherAssistant.Accounts.User, actor_id, authorize?: false),
         {:ok, scope} <- TeacherAssistant.Accounts.Workspaces.scope_for(actor, workspace_id) do
      named =
        if opts[:move_named],
          do:
            SequenceCleanup.move_named(
              scope,
              reason.("Évaluation nommée d'après une autre séquence : remise dans sa séquence.")
            ),
          else: []

      moved =
        for {id, n} <- opts[:move] || [],
            result <-
              SequenceCleanup.move(
                scope,
                id,
                n,
                reason.("Évaluation saisie dans la mauvaise séquence.")
              ),
            do: result

      archived =
        if n = opts[:archive],
          do:
            SequenceCleanup.archive_sequence(
              scope,
              n,
              reason.(
                "Séquence #{n} saisie par erreur avant son ouverture : évaluation archivée (récupérable ici)."
              )
            ),
          else: []

      best =
        if teachers = opts[:best_of],
          do:
            SequenceCleanup.keep_best(
              scope,
              teachers,
              reason.(
                "Plusieurs évaluations pour une séquence : chaque élève garde sa meilleure note."
              ),
              List.wrap(opts[:archive])
            ),
          else: []

      results = named ++ moved ++ archived ++ best

      for {outcome, description} <- results, do: IO.puts("#{inspect(outcome)}  #{description}")

      IO.puts(
        "#{Enum.count(results, &(elem(&1, 0) == :would_apply))} would apply (preview), " <>
          "#{Enum.count(results, &(elem(&1, 0) == :applied))} applied, " <>
          "#{Enum.count(results, &(elem(&1, 0) == :pending))} awaiting approval, " <>
          "#{Enum.count(results, &match?({{:error, _}, _}, &1))} refused"
      )

      :ok
    end
  end

  @doc """
  One-time repair (2026-12-13, see `TeacherAssistant.Academics.MistakenDepartures`):
  in one school, as the member `actor_id` (Proviseur or Censeur), moves every
  departure dated `left_on` (ISO date) to the school year's first day, so those
  pupils count in no séquence. Without `apply: true` it only prints, per class, how
  many it would move:

      bin/teacher_assistant rpc 'TeacherAssistant.Release.backdate_departures("<school id>", "<member id>", "2026-11-24", apply: true)'
  """
  def backdate_departures(workspace_id, actor_id, left_on, opts \\ []) do
    alias TeacherAssistant.Academics.MistakenDepartures

    mode = if opts[:apply] == true, do: :apply, else: :preview

    with {:ok, actor} <- Ash.get(TeacherAssistant.Accounts.User, actor_id, authorize?: false),
         {:ok, scope} <- TeacherAssistant.Accounts.Workspaces.scope_for(actor, workspace_id),
         {:ok, date} <- Date.from_iso8601(left_on) do
      results = MistakenDepartures.backdate(scope, date, mode)

      for {{outcome, class}, n} <-
            Enum.frequencies(results) |> Enum.sort_by(&elem(elem(&1, 0), 1)),
          do: IO.puts("#{inspect(outcome)}  #{class}: #{n}")

      IO.puts(
        "#{Enum.count(results, &(elem(&1, 0) == :would_apply))} would move (preview), " <>
          "#{Enum.count(results, &(elem(&1, 0) == :applied))} moved, " <>
          "#{Enum.count(results, &match?({{:error, _}, _}, &1))} refused"
      )

      :ok
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
