defmodule TeacherAssistantWeb.Teacher.MarksComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias TeacherAssistant.Academics.GradingRules
  alias TeacherAssistantWeb.Teacher.MarksComponents

  defp absent(rule) do
    render_component(&MarksComponents.appreciation/1,
      entry: {:ok, :absent},
      max: Decimal.new(20),
      grading_rules: %GradingRules{absence: rule}
    )
  end

  test "an absence says what the school's rule makes of it" do
    assert absent(:zero) =~ "Absent — compte zéro"
    assert absent(:excluded) =~ "Absent — hors moyenne"
    assert absent(:makeup) =~ "Absent — rattrapage attendu"
  end
end
