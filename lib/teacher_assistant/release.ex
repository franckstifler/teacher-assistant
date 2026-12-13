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

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
