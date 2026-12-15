defmodule ExAIS.SixBitTextTest do
  @moduledoc """
  In six-bit text `@` is the padding character, and ITU-R M.1371-6 (Annex 8) says unused
  characters "should be placed at the end of the string". With `text_padding: :end` an `@` after
  the text ends it: what follows is not part of the string, and the pieces on either side are not
  joined. Some senders pad on the left (`@@K780A`), and that padding is skipped so the text
  survives. The default, `:join`, is the existing behaviour and is pinned here as well.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Data.NMEA
  alias ExAIS.Data.SixBit
  alias ExAIS.Test.AisBits

  @all Enum.to_list(1..63)

  # The six-bit value of an ASCII character: 0..31 are `@`, `A`..`Z`, `[`..`_`, 32..63 as is.
  defp six(char) when char >= 64, do: char - 64
  defp six(char), do: char

  defp text_fields(text, length) do
    chars = String.to_charlist(text)
    padded = chars ++ List.duplicate(?@, length - length(chars))
    for c <- padded, do: {6, six(c)}
  end

  defp text_value(text, length) do
    for c <- String.to_charlist(text) ++ List.duplicate(?@, length - String.length(text)),
        into: <<>> do
      <<six(c)::6>>
    end
    |> then(fn bits ->
      size = bit_size(bits)
      <<value::size(size)>> = bits
      value
    end)
  end

  describe "SixBit.get_string/3 with :end" do
    test "trailing padding is removed" do
      assert SixBit.get_string(text_value("GLOUTON", 20), 120, :end) == "GLOUTON"
    end

    test "text with no padding is returned whole" do
      assert SixBit.get_string(text_value("ABCDEFGHIJKLMNOPQRST", 20), 120, :end) ==
               "ABCDEFGHIJKLMNOPQRST"
    end

    test "all padding is the empty string" do
      assert SixBit.get_string(text_value("", 7), 42, :end) == ""
    end

    test "text ends at the first @ and what follows is dropped" do
      assert SixBit.get_string(text_value("AB@CD", 7), 42, :end) == "AB"

      assert SixBit.get_string(text_value("HAN KANG NO3@@@@@@B-", 20), 120, :end) ==
               "HAN KANG NO3"
    end

    test "leading padding is skipped" do
      assert SixBit.get_string(text_value("@@K780A", 7), 42, :end) == "K780A"
      assert SixBit.get_string(text_value("@AB", 7), 42, :end) == "AB"
    end

    test "leading padding is skipped before the string ends at the next @" do
      assert SixBit.get_string(text_value("@AB@CD", 7), 42, :end) == "AB"
    end

    test "spaces are kept; trimming is the caller's choice" do
      assert SixBit.get_string(text_value("AB  @", 7), 42, :end) == "AB  "
    end
  end

  describe "the default (:join) is unchanged" do
    test "every @ is removed and the pieces are joined" do
      assert SixBit.get_string(text_value("AB@CD", 7), 42) == "ABCD"
      assert SixBit.get_string(text_value("HAN KANG NO3@@@@@@B-", 20), 120) == "HAN KANG NO3B-"
      assert SixBit.get_string(text_value("@@K780A", 7), 42) == "K780A"
      assert SixBit.get_string(text_value("AB@CD", 7), 42, :join) == "ABCD"
    end

    test "with_text_padding/2 changes get_string/2 only inside the function and restores it" do
      value = text_value("AB@CD", 7)
      assert SixBit.with_text_padding(:end, fn -> SixBit.get_string(value, 42) end) == "AB"
      assert SixBit.get_string(value, 42) == "ABCD"

      # Nested and on failure the previous mode comes back.
      SixBit.with_text_padding(:end, fn ->
        assert SixBit.with_text_padding(:join, fn -> SixBit.get_string(value, 42) end) == "ABCD"
        assert SixBit.get_string(value, 42) == "AB"
      end)

      assert_raise FunctionClauseError, fn -> SixBit.with_text_padding(:bogus, fn -> 1 end) end
      assert_raise RuntimeError, fn -> SixBit.with_text_padding(:end, fn -> raise "boom" end) end
      assert SixBit.get_string(value, 42) == "ABCD"
    end

    test "with_text_padding(:join) leaves the process alone when nothing is set" do
      value = text_value("AB@CD", 7)
      refute Process.get(:ex_ais_text_padding)

      assert SixBit.with_text_padding(:join, fn ->
               refute Process.get(:ex_ais_text_padding)
               SixBit.get_string(value, 42)
             end) == "ABCD"

      refute Process.get(:ex_ais_text_padding)
      assert_raise RuntimeError, fn -> SixBit.with_text_padding(:join, fn -> raise "boom" end) end
      refute Process.get(:ex_ais_text_padding)
    end

    test "with_text_padding(:join) inside an :end scope still forces :join, and restores :end" do
      value = text_value("AB@CD", 7)

      SixBit.with_text_padding(:end, fn ->
        assert SixBit.with_text_padding(:join, fn ->
                 assert Process.get(:ex_ais_text_padding) == :join
                 SixBit.get_string(value, 42)
               end) == "ABCD"

        assert Process.get(:ex_ais_text_padding) == :end
      end)
    end
  end

  describe "decoded messages" do
    test "type 24 part A name ends at the first @" do
      {payload, fill} =
        AisBits.build([{6, 24}, {2, 0}, {30, 227_006_920}, {2, 0}] ++ text_fields("SEA@STAR", 20))

      assert {:ok, %{name: "SEA"}} = Ais.parse(payload, fill, @all, text_padding: :end)
    end

    test "type 24 part B call sign keeps its text when it is padded on the left" do
      {payload, fill} =
        AisBits.build(
          [{6, 24}, {2, 0}, {30, 227_006_920}, {2, 1}, {8, 52}] ++
            text_fields("ABC", 7) ++
            text_fields("@@K780A", 7) ++ [{9, 0}, {9, 0}, {6, 0}, {6, 0}, {4, 0}, {2, 0}]
        )

      assert {:ok, %{call_sign: "K780A"}} = Ais.parse(payload, fill, @all, text_padding: :end)
    end

    test "type 24 part B call sign ends at the first @ after its text" do
      {payload, fill} =
        AisBits.build(
          [{6, 24}, {2, 0}, {30, 227_006_920}, {2, 1}, {8, 52}] ++
            text_fields("ABC", 7) ++
            text_fields("XY@Z", 7) ++ [{9, 0}, {9, 0}, {6, 0}, {6, 0}, {4, 0}, {2, 0}]
        )

      assert {:ok, %{call_sign: "XY", ship_type: 52}} =
               Ais.parse(payload, fill, @all, text_padding: :end)
    end

    test "real type 19 messages whose names are junk after a terminator (pyais corpus)" do
      for {sentence, joined, ended} <- [
            {"!AIVDM,1,1,,B,C<3<s<D40J1lp2SCILAWQBwwdQ`EUC006KSh9KawECSnlE@IqIPP,0*18",
             "6P4J2) CM18D-4?*)1;", "6P4J2)"},
            {"!AIVDM,1,1,,B,C9T74J00021l2;SCG75tSwbV7qbb11icLs44M29cQMM0V0<GSS2P,0*6D",
             "C<5U 85.]\"BN!D50..", "C<5U"}
          ] do
        {:ok, s} = NMEA.parse(sentence)
        assert {:ok, %{msg_type: 19, name: ^joined}} = Ais.parse(s.payload, s.padding)

        assert {:ok, %{msg_type: 19, name: ^ended}} =
                 Ais.parse(s.payload, s.padding, @all, text_padding: :end)
      end
    end
  end

  describe "without the option" do
    test "the same messages decode as before" do
      {payload, fill} =
        AisBits.build([{6, 24}, {2, 0}, {30, 227_006_920}, {2, 0}] ++ text_fields("SEA@STAR", 20))

      assert {:ok, %{name: "SEASTAR"}} = Ais.parse(payload, fill)
      assert {:ok, %{name: "SEASTAR"}} = Ais.parse(payload, fill, @all, text_padding: :join)
    end
  end

  describe "an unknown text_padding" do
    test "raises instead of falling back to :join" do
      {payload, fill} =
        AisBits.build([{6, 24}, {2, 0}, {30, 227_006_920}, {2, 0}] ++ text_fields("SEA@STAR", 20))

      for mode <- [:bogus, :ends, "end", nil] do
        assert_raise ArgumentError, ~r/text_padding/, fn ->
          Ais.parse(payload, fill, @all, text_padding: mode)
        end
      end
    end

    test "raises even when the payload would not decode" do
      assert_raise ArgumentError, ~r/text_padding/, fn ->
        Ais.parse("", 0, @all, text_padding: :bogus)
      end
    end
  end

  describe "every call site" do
    test "type 5 name, call sign and destination end at the first @ after their text" do
      {payload, fill} =
        AisBits.build(
          [{6, 5}, {2, 0}, {30, 227_006_920}, {2, 0}, {30, 9_074_729}] ++
            text_fields("AB@CD", 7) ++
            text_fields("SEA@STAR", 20) ++
            [{8, 70}, {9, 10}, {9, 10}, {6, 3}, {6, 3}, {4, 1}, {4, 12}, {5, 25}, {5, 12}] ++
            [{6, 30}, {8, 50}] ++
            text_fields("PORT@X", 20) ++ [{1, 0}, {1, 0}]
        )

      assert {:ok, attr} = Ais.parse(payload, fill, @all, text_padding: :end)
      assert attr.call_sign == "AB"
      assert attr.name == "SEA"
      assert attr.destination == "PORT"
    end

    test "type 21 name ends at the first @ after its text" do
      {payload, fill} =
        AisBits.build(
          [{6, 21}, {2, 0}, {30, 992_351_056}, {5, 1}] ++
            text_fields("BUOY@JUNK", 20) ++
            [{1, 1}, {28, 0}, {27, 0}, {9, 0}, {9, 0}, {6, 0}, {6, 0}, {4, 7}, {6, 30}] ++
            [{1, 0}, {8, 0}, {1, 0}, {1, 0}, {1, 0}, {1, 0}]
        )

      assert {:ok, %{name_extension: "", assembled_name: "BUOY"}} =
               Ais.parse(payload, fill, @all, text_padding: :end)
    end

    test "type 24 part B vendor id is not padded text and is not affected" do
      # A zero sextet inside the 20 bit serial number must not end the vendor id.
      {payload, fill} =
        AisBits.build(
          [{6, 24}, {2, 0}, {30, 227_006_920}, {2, 1}, {8, 52}] ++
            text_fields("D50", 3) ++
            [{4, 1}, {20, 0b000001_000000_000010_000011}] ++
            text_fields("ABC", 7) ++ [{9, 0}, {9, 0}, {6, 0}, {6, 0}, {4, 0}, {2, 0}]
        )

      assert {:ok, %{vendor_id: joined}} = Ais.parse(payload, fill)
      assert {:ok, %{vendor_id: ended}} = Ais.parse(payload, fill, @all, text_padding: :end)
      assert ended == joined
      assert String.length(ended) > 3
    end

    test "type 21 name extension ends at the first @ too" do
      {payload, fill} =
        AisBits.build(
          [{6, 21}, {2, 0}, {30, 992_351_056}, {5, 1}] ++
            text_fields("BUOY", 20) ++
            [{1, 1}, {28, 0}, {27, 0}, {9, 0}, {9, 0}, {6, 0}, {6, 0}, {4, 7}, {6, 30}] ++
            [{1, 0}, {8, 0}, {1, 0}, {1, 0}, {1, 0}, {1, 0}] ++ text_fields("AB@CD", 5)
        )

      assert {:ok, %{name_extension: "ABCD"}} = Ais.parse(payload, fill)

      assert {:ok, %{name_extension: "AB"}} =
               Ais.parse(payload, fill, @all, text_padding: :end)
    end

    # Safety messages are free text of variable length, not padded fields, so they are never
    # affected by the option: every `@` is removed.
    test "type 14 safety text is not affected" do
      {payload, fill} =
        AisBits.build([{6, 14}, {2, 0}, {30, 227_006_920}, {2, 0}] ++ text_fields("ETA@1200", 8))

      assert {:ok, %{text: "ETA1200"}} = Ais.parse(payload, fill, @all, text_padding: :end)
    end

    test "type 12 safety text is not affected" do
      {payload, fill} =
        AisBits.build(
          [{6, 12}, {2, 0}, {30, 227_006_920}, {2, 0}, {30, 227_000_000}, {1, 0}, {1, 0}] ++
            text_fields("ETA@1200", 8)
        )

      assert {:ok, %{safety_related_text: "ETA1200"}} =
               Ais.parse(payload, fill, @all, text_padding: :end)
    end
  end

  describe "ExAIS.Decoder" do
    defp tagged_line(payload, fill) do
      body = "AIVDM,1,1,,A,#{payload},#{fill}"
      sum = body |> String.to_charlist() |> Enum.reduce(0, &Bitwise.bxor/2)
      "\\c:1700000000*00\\!#{body}*#{sum |> Integer.to_string(16) |> String.pad_leading(2, "0")}"
    end

    test "passes text_padding to the decoding" do
      {payload, fill} =
        AisBits.build([{6, 24}, {2, 0}, {30, 227_006_920}, {2, 0}] ++ text_fields("SEA@STAR", 20))

      line = tagged_line(payload, fill)
      state = %{groups: %{}, latest: DateTime.from_unix!(0)}

      name = fn state ->
        {[%{name: name}], _, _} = ExAIS.Decoder.decode_messages([line], state, @all)
        name
      end

      assert name.(state) == "SEASTAR"
      assert name.(Map.put(state, :text_padding, :join)) == "SEASTAR"
      assert name.(Map.put(state, :text_padding, :end)) == "SEA"
    end

    test "raises for an unknown text_padding rather than dropping every line" do
      {payload, fill} =
        AisBits.build([{6, 24}, {2, 0}, {30, 227_006_920}, {2, 0}] ++ text_fields("SEA@STAR", 20))

      state = %{groups: %{}, latest: DateTime.from_unix!(0), text_padding: :bogus}

      assert_raise ArgumentError, ~r/text_padding/, fn ->
        ExAIS.Decoder.decode_messages([tagged_line(payload, fill)], state, @all)
      end
    end
  end
end
