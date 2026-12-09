defmodule TeacherAssistant.Accounts.ResultsGroup do
  @moduledoc """
  One group of the « Synthèse des taux de réussite » (2026-12-09): a name (« Génie
  électrique ») and the class keys it gathers — a class's série or filière, else its
  level (`ResultsSynthesis.class_key/1`). Embedded in `ResultsSection`.
  """
  use Ash.Resource, data_layer: :embedded

  attributes do
    attribute :name, :string, allow_nil?: false, public?: true, constraints: [max_length: 80]
    attribute :keys, {:array, :string}, allow_nil?: false, default: [], public?: true
  end
end
