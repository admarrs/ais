defmodule ExAIS.RateOfTurnTest do
  @moduledoc """
  Types 1, 2 and 3 carry the rate of turn as a signed byte `ROT_AIS = 4.733 * sqrt(ROT_sensor)`
  (ITU-R M.1371-6 Table 46). `rot` is that raw byte and stays unchanged; `rate_of_turn` is the
  rate in degrees per minute, positive to starboard, `nil` where the spec gives no rate.

  The expected rates are `sign * (raw / 4.733)^2` worked out by hand and agree with pyais 3.3.1
  after its rounding to whole degrees per minute.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Test.AisBits

  defp parse(type, rot) do
    {payload, fill} =
      AisBits.build([
        {6, type},
        {2, 0},
        {30, 366_123_456},
        {4, 0},
        {8, rot},
        {10, 0},
        {1, 0},
        {28, 0},
        {27, 0},
        {12, 0},
        {9, 0},
        {6, 0},
        {2, 0},
        {3, 0},
        {1, 0},
        {19, 0}
      ])

    {:ok, attr} = Ais.parse(payload, fill)
    attr
  end

  describe "rate_of_turn in degrees per minute" do
    test "0 is not turning" do
      # === so that -0.0 would fail.
      assert parse(1, 0).rate_of_turn === +0.0
    end

    for {raw, expected} <- [
          {1, 0.04464},
          {2, 0.17856},
          {8, 2.85698},
          {50, 111.60072},
          {100, 446.40288},
          {126, 708.70922}
        ] do
      test "raw #{raw} turns right at about #{expected} degrees per minute" do
        assert_in_delta parse(1, unquote(raw)).rate_of_turn, unquote(expected), 1.0e-4
      end

      test "raw -#{raw} turns left at about #{expected} degrees per minute" do
        assert_in_delta parse(1, -unquote(raw)).rate_of_turn, -unquote(expected), 1.0e-4
      end
    end

    test "agrees with pyais after rounding for raw 8 and -5" do
      # pyais 3.3.1 on real sentences: raw 8 -> 3.0 and raw -5 -> -1.0 degrees per minute.
      assert Float.round(parse(1, 8).rate_of_turn) == 3.0
      assert Float.round(parse(1, -5).rate_of_turn) == -1.0
    end

    test "types 2 and 3 carry it too" do
      assert_in_delta parse(2, 8).rate_of_turn, 2.857, 1.0e-3
      assert_in_delta parse(3, -8).rate_of_turn, -2.857, 1.0e-3
    end
  end

  describe "values with no rate" do
    test "-128 is no turn information available" do
      assert parse(1, -128).rate_of_turn == nil
    end

    test "+127 and -127 are turning faster than 5 degrees per 30 s with no rate" do
      assert parse(1, 127).rate_of_turn == nil
      assert parse(1, -127).rate_of_turn == nil
    end
  end

  describe "rot is unchanged" do
    test "it is still the raw signed byte" do
      for raw <- [-128, -127, -126, -5, 0, 8, 126, 127] do
        assert parse(1, raw).rot == raw
      end
    end
  end
end
