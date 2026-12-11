defmodule TeacherAssistant.Academics.MarkEntryTest do
  use ExUnit.Case, async: true

  alias TeacherAssistant.Academics.MarkEntry

  test "numbers (French comma), absences and blank" do
    assert {:ok, {:graded, d}} = MarkEntry.parse(" 12,50 ")
    assert Decimal.equal?(d, Decimal.new("12.5"))
    assert MarkEntry.parse("ABS") == {:ok, :absent}
    assert MarkEntry.parse("abj") == {:ok, :excused}
    assert MarkEntry.parse("  ") == {:ok, :blank}
    assert MarkEntry.parse("12x") == :error
  end

  test "« nan » and infinities are not marks" do
    for raw <- ["nan", "NaN", "inf", "-inf", "Infinity"],
        do: assert(MarkEntry.parse(raw) == :error)
  end
end
