defmodule TeacherAssistant.Academics.Assessment.StaffRelocate do
  @moduledoc false
  use Ash.Resource.Validation

  alias TeacherAssistant.Academics.StaffMarkChange

  @impl true
  def validate(changeset, _opts, context) do
    assessment = changeset.data
    sequence_id = Ash.Changeset.get_attribute(changeset, :sequence_id)
    archive_id = Ash.Changeset.get_attribute(changeset, :archive_batch_id)

    {operation, target} =
      cond do
        sequence_id != assessment.sequence_id and is_nil(archive_id) and
            is_nil(assessment.archive_batch_id) ->
          {"move", {assessment.id, sequence_id}}

        sequence_id == assessment.sequence_id and is_nil(archive_id) and
            not is_nil(assessment.archive_batch_id) ->
          {"restore", assessment.id}

        sequence_id == assessment.sequence_id and is_nil(assessment.archive_batch_id) and
          not is_nil(archive_id) and archive_id == changeset.context[:staff_mark_change_id] ->
          {"archive", assessment.id}

        true ->
          {nil, nil}
      end

    if operation && StaffMarkChange.permits?(changeset, context.actor, operation, target),
      do: :ok,
      else: {:error, field: :sequence_id, message: "staff change was not approved"}
  end
end
