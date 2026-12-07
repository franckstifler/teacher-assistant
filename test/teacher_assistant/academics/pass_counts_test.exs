defmodule TeacherAssistant.Academics.PassCountsTest do
  use ExUnit.Case, async: true

  alias TeacherAssistant.Academics.PassCounts

  test "rounds the success rate half up from the exact counts" do
    # 23/40 is 57.5 %: as a float, 23 / 40 * 100 is 57.49999999999999.
    assert PassCounts.percent(%{passed: 23, with_average: 40}) == 58
    assert PassCounts.percent(%{passed: 29, with_average: 200}) == 15
    assert PassCounts.percent(%{passed: 1, with_average: 3}) == 33
    assert PassCounts.percent(%{passed: 2, with_average: 3}) == 67
    assert PassCounts.percent(%{passed: 0, with_average: 4}) == 0
    assert PassCounts.percent(%{passed: 4, with_average: 4}) == 100
    assert PassCounts.percent(%{passed: 0, with_average: 0}) == nil
  end

  test "counts each pupil once, by sex, with 10/20 as a pass and no average out of the rate" do
    results = %{
      per_student: %{
        "a" => %{moyenne_generale: Decimal.new("10.00")},
        "b" => %{moyenne_generale: Decimal.new("9.99")},
        "c" => %{moyenne_generale: nil},
        "d" => %{moyenne_generale: Decimal.new(12)}
      }
    }

    roster =
      for {id, sex} <- [{"a", :f}, {"b", :m}, {"c", :f}, {"d", nil}, {"a", :f}],
          do: %{student: %{id: id, sex: sex}}

    counts = results |> PassCounts.pupils(roster) |> PassCounts.counts()

    assert counts.all == %{enrolled: 4, with_average: 3, passed: 2}
    assert counts.f == %{enrolled: 2, with_average: 1, passed: 1}
    assert counts.m == %{enrolled: 1, with_average: 1, passed: 0}
    assert counts.unspecified == %{enrolled: 1, with_average: 1, passed: 1}

    assert nil |> PassCounts.pupils(roster) |> PassCounts.counts() |> Map.get(:all) ==
             %{enrolled: 4, with_average: 0, passed: 0}
  end
end
