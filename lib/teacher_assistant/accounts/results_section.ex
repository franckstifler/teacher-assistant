defmodule TeacherAssistant.Accounts.ResultsSection do
  @moduledoc """
  One sheet of the « Synthèse des taux de réussite » (2026-12-09): a section name
  (« Section Industrielle ») and its groups, in print order. Embedded in
  `SchoolProfile.results_layout` (nil there = `ResultsSynthesis.default_layout/1`).
  """
  use Ash.Resource, data_layer: :embedded

  attributes do
    attribute :name, :string, allow_nil?: false, public?: true, constraints: [max_length: 80]

    attribute :groups, {:array, TeacherAssistant.Accounts.ResultsGroup},
      allow_nil?: false,
      default: [],
      public?: true
  end
end
