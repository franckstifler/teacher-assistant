defmodule TeacherAssistant.Academics.StaffMarkOperation do
  @moduledoc "What a staff grading change does (« Gestion des notes »)."
  use Ash.Type.Enum, values: [:create, :marks, :move, :archive, :restore]
end
