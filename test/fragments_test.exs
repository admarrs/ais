defmodule ExAIS.Data.FragmentsTest do
  use ExUnit.Case, async: true

  alias ExAIS.Data.Fragments

  doctest ExAIS.Data.Fragments

  defp fragment(number, total, payload \\ nil, padding \\ "0") do
    %{number: number, total: total, payload: payload || "p#{number}", padding: padding}
  end

  describe "position/2" do
    test "accepts every valid total and number" do
      for total <- 2..9, number <- 1..total do
        assert Fragments.position("#{number}", "#{total}") == {:ok, number, total}
      end
    end

    test "tolerates leading zeros, as String.to_integer/1 did" do
      assert Fragments.position("01", "02") == {:ok, 1, 2}
      assert Fragments.position("002", "003") == {:ok, 2, 3}
    end

    test "rejects counters that are not unsigned digits or are out of range" do
      for {current, total} <- [
            {"1", "1"},
            {"0", "0"},
            {"1", "10"},
            {"0", "2"},
            {"3", "2"},
            {"4", "3"},
            {"10", "2"},
            {"1", "-2"},
            {"+1", "2"},
            {"1", " 2"},
            {"1 ", "2"},
            {"1", "x"},
            {"x", "2"},
            {"1", ""},
            {"", "2"},
            {"1", "2x"},
            {"-0", "2"}
          ] do
        assert Fragments.position(current, total) == :error,
               "expected #{inspect({current, total})} to be rejected"
      end
    end
  end

  describe "add/2" do
    test "fragment 1 opens a group" do
      assert {:started, %{total: 3, parts: %{1 => {"p1", "0"}}}} =
               Fragments.add(nil, fragment(1, 3))
    end

    test "a fragment without an open group is ignored" do
      assert Fragments.add(nil, fragment(2, 3)) == :ignore
      assert Fragments.add(nil, fragment(3, 3)) == :ignore
    end

    test "stores fragments by number in any order and joins them in order" do
      {:started, group} = Fragments.add(nil, fragment(1, 4))
      {:added, group} = Fragments.add(group, fragment(3, 4))
      {:added, group} = Fragments.add(group, fragment(2, 4))

      assert Fragments.add(group, fragment(4, 4, nil, "2")) == {:complete, "p1p2p3p4", "2"}
    end

    test "takes the fill bits from the final fragment, not the last to arrive" do
      {:started, group} = Fragments.add(nil, fragment(1, 3, nil, "0"))
      {:added, group} = Fragments.add(group, fragment(3, 3, nil, "4"))

      assert Fragments.add(group, fragment(2, 3, nil, "0")) == {:complete, "p1p2p3", "4"}
    end

    test "an identical fragment is a duplicate" do
      {:started, group} = Fragments.add(nil, fragment(1, 3))
      {:added, group} = Fragments.add(group, fragment(2, 3))

      assert Fragments.add(group, fragment(1, 3)) == :duplicate
      assert Fragments.add(group, fragment(2, 3)) == :duplicate
    end

    test "a different fragment 1 restarts the group" do
      {:started, group} = Fragments.add(nil, fragment(1, 3))
      {:added, group} = Fragments.add(group, fragment(2, 3))

      assert {:started, %{total: 3, parts: parts}} =
               Fragments.add(group, fragment(1, 3, "other"))

      assert parts == %{1 => {"other", "0"}}
    end

    test "a fragment 1 with a different total restarts the group" do
      {:started, group} = Fragments.add(nil, fragment(1, 3))

      assert {:started, %{total: 2, parts: %{1 => {"p1", "0"}}}} =
               Fragments.add(group, fragment(1, 2))
    end

    test "a different copy of a later fragment discards the group" do
      {:started, group} = Fragments.add(nil, fragment(1, 3))
      {:added, group} = Fragments.add(group, fragment(2, 3))

      assert Fragments.add(group, fragment(2, 3, "other")) == :discard
      assert Fragments.add(group, fragment(2, 3, "p2", "1")) == :discard
    end

    test "a later fragment with a different total discards the group" do
      {:started, group} = Fragments.add(nil, fragment(1, 3))

      assert Fragments.add(group, fragment(2, 2)) == :discard
    end

    test "completes a two fragment message" do
      {:started, group} = Fragments.add(nil, fragment(1, 2))

      assert Fragments.add(group, fragment(2, 2, nil, "2")) == {:complete, "p1p2", "2"}
    end
  end
end
