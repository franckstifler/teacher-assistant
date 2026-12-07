defmodule TeacherAssistant.Academics.AssessmentWriteLock do
  @moduledoc false

  require Ash.Query

  alias TeacherAssistant.Academics.Assessment
  alias TeacherAssistant.Repo

  # Serialize structural changes and report publications for each class. Normal
  # mark entry takes a narrower lock on its assessment row.
  def classes(class_ids) do
    class_ids
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.each(fn id ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", ["grades:" <> id])
    end)
  end

  def assessment(id, scope) do
    Assessment
    |> Ash.Query.filter(id == ^id)
    |> Ash.Query.lock(:for_update)
    |> Ash.read_one(scope: scope)
  end
end
