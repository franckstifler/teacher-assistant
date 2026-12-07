defmodule TeacherAssistant.Academics.StaffMarkStatus do
  @moduledoc """
  Where a staff grading change stands. `:pending` awaits a second censeur or head;
  `:applying` only lives inside the applying transaction; `:closed` is a pending
  request whose data changed before anyone decided it.
  """
  use Ash.Type.Enum, values: [:pending, :applying, :applied, :refused, :cancelled, :closed]
end
