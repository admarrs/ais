defmodule ExAIS.AisStrictTest do
  @moduledoc """
  `Ais.parse/4` robustness and its opt-in `strict: true` mode.

  By default the decoder is lenient and nothing about a payload that decodes today changes,
  except that `parse` no longer raises: the docs promise `{:ok, map}` or `{:invalid, %{}}`.

  `strict: true` additionally rejects (1) payload characters outside the six-bit armour
  alphabet, which pyais accepts and decodes to garbage, and (2) payloads for which no message
  layout matched, which are otherwise returned as an empty `{:ok, %{msg_type: n}}`. pyais
  zero-fills truncated payloads, so only the specification can say they are invalid.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Test.AisBits

  # Real payloads with the fill bits their sentences carry.
  @valid [
    {"type 1", "13IbQQ000100lq`LD7J6Vi<n88AM", 0},
    {"type 3", "39NSDjP02201T0HLBJDBv2GD02s1", 0},
    {"type 4", "402;bFQv@kkLc00Dl4LE52100@J6", 0},
    {"type 5", "538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kkSQ@m3l`8880", 2},
    {"type 9", "91b544h70LwpTKnM0ghE0:P245pd", 0}
  ]

  # `Ais.parse/4` for a message of `type` truncated to `bits` bits.
  # Type 6 with an application identifier that has no sub-decoder (DAC 1, FI 1): all-zero bits
  # would be FI 0, which is routed to the Zeni decoder and needs data of its own.
  defp truncated(6, bits) when bits >= 88,
    do: AisBits.build([{6, 6}, {66, 0}, {10, 1}, {6, 1}, {bits - 88, 0}])

  defp truncated(type, bits), do: AisBits.build([{6, type}, {bits - 6, 0}])

  defp parse(message, opts \\ [])
  defp parse({payload, fill}, []), do: Ais.parse(payload, fill, Ais.all_msg_types())
  defp parse({payload, fill}, opts), do: Ais.parse(payload, fill, Ais.all_msg_types(), opts)

  describe "default mode never raises" do
    test "an empty payload is invalid" do
      assert Ais.parse("", 0) == {:invalid, %{}}
      assert Ais.parse("", "0") == {:invalid, %{}}
    end

    test "a type 6 whose sub-decoder cannot handle its data is invalid" do
      # All-zero bits are DAC 0, FI 0: routed to the Zeni decoder, which raises
      # FunctionClauseError for the missing data.
      assert parse(AisBits.build([{6, 6}, {94, 0}])) == {:invalid, %{}}
    end

    test "a type 6 payload too short for its header is invalid" do
      assert parse(AisBits.build([{6, 6}, {34, 0}])) == {:invalid, %{}}
    end

    test "a payload of a single character is handled" do
      assert Ais.parse("1", 0) == {:invalid, %{}}
    end

    test "a charlist payload is handled, valid or too short" do
      assert {:ok, %{msg_type: 1}} = Ais.parse(~c"13IbQQ000100lq`LD7J6Vi<n88AM", 0)
      assert Ais.parse(~c"6", 0) == {:invalid, %{}}
      assert Ais.parse(~c"", 0) == {:invalid, %{}}
    end

    test "strict: is only true for the boolean true" do
      assert {:ok, %{msg_type: 9}} =
               Ais.parse("91b544h70Lwp~KnM0ghE0:P245pd", 0, Ais.all_msg_types(), strict: :yes)
    end
  end

  describe "default mode is unchanged for everything that did not raise" do
    for {name, payload, fill} <- @valid do
      test "#{name} decodes" do
        assert {:ok, %{msg_type: type}} = Ais.parse(unquote(payload), unquote(fill))
        assert type in [1, 3, 4, 5, 9]
      end
    end

    test "a payload with characters outside the armour alphabet still decodes" do
      assert {:ok, %{msg_type: 9}} = Ais.parse("91b544h70Lwp~KnM0ghE0:P245pd", 0)
    end

    test "a payload that matches no layout is still an empty success" do
      for {type, bits} <- [{5, 100}, {7, 38}, {9, 100}, {13, 38}, {17, 38}, {19, 200}, {24, 38}] do
        assert {:ok, attributes} = parse(truncated(type, bits))
        assert attributes == %{msg_type: type}, "type #{type} at #{bits} bits"
      end
    end

    test "short payloads that already return invalid still do" do
      for {type, bits} <- [{1, 100}, {4, 100}, {18, 100}, {21, 100}] do
        assert parse(truncated(type, bits)) == {:invalid, %{}}
      end
    end
  end

  # Minimum message length in bits per ITU-R M.1371-6 Annex 8 (the "Number of bits" row and the
  # fixed fields of each table). Written out here independently of the implementation.
  #   1-3, 4, 9, 11, 18: 168   5: 424   19: 312   21: 272-360   7/13: 72-168   15: 88-160
  #   16: 96 or 144   17: 80-816   20: 72-160   22: 168   23: 160   27: 96   10: 72
  #   24: 160 (part A) or 168 (part B)
  #   6: 72 header + 16 application identifier   8: 40 header + 16 application identifier
  #   12: 72 header   14: 40 header   25: 40 header   26: 40 header + 20 communication state
  @minimum_bits [
    {1, 168},
    {2, 168},
    {3, 168},
    {4, 168},
    {5, 424},
    {6, 88},
    {7, 72},
    {8, 56},
    {9, 168},
    {10, 72},
    {11, 168},
    {12, 72},
    {13, 72},
    {14, 40},
    {15, 88},
    {16, 96},
    {17, 80},
    {18, 168},
    {19, 312},
    {20, 72},
    {21, 272},
    {22, 168},
    {23, 160},
    {24, 160},
    {25, 40},
    {26, 60},
    {27, 96}
  ]

  describe "strict mode minimum lengths" do
    for {type, bits} <- @minimum_bits do
      test "type #{type} is invalid below #{bits} bits and decodes at #{bits} bits" do
        type = unquote(type)
        bits = unquote(bits)

        assert parse(truncated(type, bits - 1), strict: true) == {:invalid, %{}}
        assert parse(truncated(type, bits - 6), strict: true) == {:invalid, %{}}
        assert {:ok, %{msg_type: ^type} = decoded} = parse(truncated(type, bits), strict: true)
        assert map_size(decoded) > 1, "type #{type} decoded no fields"
      end
    end

    test "types 20, 21 and 23 decode one bit short of the minimum by default but not in strict" do
      for {type, bits} <- [{20, 71}, {21, 271}, {23, 159}] do
        assert {:ok, %{msg_type: ^type}} = parse(truncated(type, bits))
        assert parse(truncated(type, bits), strict: true) == {:invalid, %{}}
      end
    end

    test "a message longer than the minimum is not rejected" do
      for {type, bits} <- [{1, 174}, {4, 174}, {5, 430}, {18, 174}, {21, 360}, {24, 168}] do
        assert {:ok, %{msg_type: ^type}} = parse(truncated(type, bits), strict: true)
      end
    end
  end

  describe "strict mode" do
    for {name, payload, fill} <- @valid do
      test "decodes #{name} exactly as the default mode does" do
        payload = unquote(payload)
        fill = unquote(fill)

        assert Ais.parse(payload, fill, Ais.all_msg_types(), strict: true) ==
                 Ais.parse(payload, fill)
      end
    end

    test "rejects characters outside the six-bit armour alphabet" do
      valid = "13IbQQ000100lq`LD7J6Vi<n88AM"

      for char <- [0, 31, 47, 88, 89, 95, 120, 126, 127, 200] do
        assert Ais.parse(valid <> <<char>>, 0, Ais.all_msg_types(), strict: true) ==
                 {:invalid, %{}},
               "character #{char}"
      end
    end

    test "accepts every character of the armour alphabet" do
      valid = "13IbQQ000100lq`LD7J6Vi<n88AM"

      for char <- Enum.concat(48..87, 96..119) do
        assert {:ok, %{msg_type: 1}} =
                 Ais.parse(valid <> <<char>>, 0, Ais.all_msg_types(), strict: true),
               "character #{char}"
      end
    end

    test "checks a charlist payload the same way" do
      valid = ~c"13IbQQ000100lq`LD7J6Vi<n88AM"

      assert {:ok, %{msg_type: 1}} = Ais.parse(valid, 0, Ais.all_msg_types(), strict: true)
      assert Ais.parse(valid ++ [88], 0, Ais.all_msg_types(), strict: true) == {:invalid, %{}}
      assert Ais.parse(valid ++ [47], 0, Ais.all_msg_types(), strict: true) == {:invalid, %{}}
    end

    test "rejects a payload that is not a string" do
      for payload <- [nil, 42, :payload, %{}] do
        assert Ais.parse(payload, 0, Ais.all_msg_types(), strict: true) == {:invalid, %{}}
      end
    end

    test "rejects a non-ASCII payload" do
      assert Ais.parse("13IbQQ000100lq`LD7J6Vi<n88é", 0, Ais.all_msg_types(), strict: true) ==
               {:invalid, %{}}
    end

    test "rejects a payload that matches no message layout" do
      for {type, bits} <- [{5, 100}, {7, 38}, {9, 100}, {13, 38}, {17, 38}, {19, 200}, {24, 38}] do
        assert parse(truncated(type, bits), strict: true) == {:invalid, %{}},
               "type #{type} at #{bits} bits"
      end
    end

    test "rejects an empty payload and an unsupported type" do
      assert Ais.parse("", 0, Ais.all_msg_types(), strict: true) == {:invalid, %{}}
      assert parse(truncated(30, 168), strict: true) == {:invalid, %{}}
    end

    test "keeps the msg_types filter" do
      assert Ais.parse("13IbQQ000100lq`LD7J6Vi<n88AM", 0, [4], strict: true) == {:invalid, %{}}
    end
  end
end
