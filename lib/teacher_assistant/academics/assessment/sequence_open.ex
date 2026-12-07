defmodule TeacherAssistant.Academics.Assessment.SequenceOpen do
  @moduledoc """
  An assessment of a locked séquence cannot be created, edited or deleted (spec D3b);
  none is created before its séquence starts or its mark entry opens (one made earlier
  can still be edited or removed).
  """
  use Ash.Resource.Validation

  alias TeacherAssistant.Academics.{AssessmentWriteLock, Lock, StaffMarkChange, TeachingContext}

  @impl true
  def init(opts), do: {:ok, opts}

  @impl true
  def validate(changeset, _opts, context) do
    sequence_id =
      Ash.Changeset.get_attribute(changeset, :sequence_id) || changeset.data.sequence_id

    context_id =
      Ash.Changeset.get_attribute(changeset, :teaching_context_id) ||
        changeset.data.teaching_context_id

    with {:ok, course} when not is_nil(course) <-
           Ash.get(TeachingContext, context_id, scope: context, not_found_error?: false) do
      AssessmentWriteLock.classes([course.class_group_id])
    end

    case active_assessment(changeset, context) do
      :ok -> validate_sequence(changeset, context, sequence_id, context_id)
      error -> error
    end
  end

  defp active_assessment(%{action_type: :create}, _context), do: :ok

  defp active_assessment(changeset, context) do
    case AssessmentWriteLock.assessment(changeset.data.id, context) do
      {:ok, %{archive_batch_id: nil}} -> :ok
      _ -> {:error, field: :sequence_id, message: "assessment unavailable"}
    end
  end

  defp validate_sequence(changeset, context, sequence_id, context_id) do
    case Lock.sequence_state(sequence_id, context) do
      :locked ->
        if changeset.action_type == :create and
             StaffMarkChange.permits?(
               changeset,
               context.actor,
               :create,
               {context_id, sequence_id}
             ),
           do: :ok,
           else: {:error, field: :sequence_id, message: "locked"}

      # Entry opens later: no new evaluation yet, but one made before the opening date
      # was set stays editable, as before a séquence starts.
      :not_open when changeset.action_type == :create ->
        {:error, field: :sequence_id, message: "entry not open"}

      :not_open ->
        :ok

      :not_started when changeset.action_type == :create ->
        {:error, field: :sequence_id, message: "not started"}

      :not_started ->
        :ok

      # A missing séquence is the create's own required-field / FK error.
      state when state in [:open, :missing] ->
        :ok

      # Refuse rather than fail open when the lock cannot be read.
      {:error, _} ->
        {:error, field: :sequence_id, message: "lock could not be checked"}
    end
  end
end
