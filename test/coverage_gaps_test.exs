defmodule ExAIS.CoverageGapsTest do
  @moduledoc """
  Behaviour the suite did not exercise, found by a coverage pass (`mix coveralls.detail`, Refs #47).
  Each test pins what the code does today for an input that is rare in real feeds, so a change to
  it is deliberate.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder
  alias ExAIS.Test.AisBits

  @all Ais.all_msg_types()
  @state %{groups: %{}, latest: DateTime.from_unix!(0)}
  @sentence "!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B"

  # Type 5 in two sentences (from the type 5 example in `ExAIS.Data.Ais`).
  @first "!AIVDM,2,1,9,B,53qH`N0286j=<p8b220ti`62222222222222221?9p;554oF0;B3k51CPEH8,0*58"
  @second "!AIVDM,2,2,9,B,88888888880,2*2E"

  defp xor_hex(text) do
    sum = text |> :binary.bin_to_list() |> Enum.reduce(0, &Bitwise.bxor/2)
    sum |> Integer.to_string(16) |> String.pad_leading(2, "0")
  end

  defp tagged(tag, sentence), do: "\\" <> tag <> "*00\\" <> sentence

  describe "a tag value that looks like the start of a sentence" do
    test "drops the line, because the tag is taken for the sentence" do
      assert {%{msg_type: 10}, _} =
               Decoder.decode_message(tagged("s:rx1,c:1700000000", @sentence), @state, @all)

      for tag <- ["s:!AIVDM,c:1700000000", "s:x!BSVDO,c:1700000000", "s:!ANVDM"] do
        assert {nil, @state} == Decoder.decode_message(tagged(tag, @sentence), @state, @all),
               tag
      end
    end
  end

  describe "a backslash inside a payload" do
    test "drops the line without leaving a pending group" do
      # A backslash is not a six-bit character, but the line pattern lets it through; the line
      # then splits in three at the backslashes and is neither a single sentence nor a pair.
      body = "AIVDM,2,1,9,B,53qH\\N0286j,0"
      line = tagged("c:1700000000", "!" <> body <> "*" <> xor_hex(body))

      assert {nil, state} = Decoder.decode_message(line, @state, @all)
      assert state.groups == %{}
      assert state.latest == @state.latest
    end
  end

  describe "the first part of a message grouped with a g: tag" do
    @tag_g "g:1-2-9,c:1700000000"

    test "is kept, and the message comes out with the second part" do
      assert {nil, state} = Decoder.decode_message(tagged(@tag_g, @first), @state, @all)
      assert map_size(state.groups) == 1

      second_tag = "g:2-2-9,c:1700000000"

      assert {%{msg_type: 5, name: name}, state} =
               Decoder.decode_message(tagged(second_tag, @second), state, @all)

      assert name != ""
      assert state.groups |> Map.values() |> Enum.all?(&(&1 == %{}))
    end

    test "is dropped and nothing is held when its checksum is wrong" do
      bad = String.replace(@first, "0*58", "0*59")

      # Through `decode_message/4` ...
      assert {nil, state} = Decoder.decode_message(tagged(@tag_g, bad), @state, @all)
      assert state.groups == %{}

      # ... and through `process_group/4`, which the line is routed to when its checksum is good.
      assert {nil, %{}} == Decoder.process_group([@tag_g <> "*00", bad], %{}, @all)

      assert {nil, %{}} ==
               Decoder.process_group([@tag_g <> "*00", "!AIVDM,2,1,9,B,AB*58*59"], %{}, @all)
    end
  end

  describe "a fill-bit count that is not 0 to 5" do
    # Type 12 (addressed safety text) has a 72 bit header, a whole number of characters, so its text
    # has one character fewer for a fill-bit count of 1 to 6, and two fewer for 7 to 12. A count that
    # is wrongly accepted, or wrongly refused, therefore shows in the text. (On a fixed-length type
    # the extra bits are ignored whatever the count, and nothing could tell.)
    @text "HELLO WORLD"

    defp safety_payload do
      chars = for c <- String.to_charlist(@text), do: {6, if(c >= 64, do: c - 64, else: c)}

      {payload, 0} =
        AisBits.build(
          [{6, 12}, {2, 0}, {30, 227_006_920}, {2, 0}, {30, 227_000_000}, {1, 0}, {1, 0}] ++ chars
        )

      payload
    end

    defp text_with(padding) do
      assert {:ok, %{safety_related_text: text}} = Ais.parse(safety_payload(), padding)
      text
    end

    test "is taken as 0 when it is not a number, out of range, or not a string or integer" do
      assert text_with(0) == @text

      for padding <- ["x", "9", "-1", "", "5x", nil, :five, 9, 7, 6, 6.0, -1, 1.5] do
        assert text_with(padding) == @text, inspect(padding)
      end
    end

    test "a count of 1 to 5 removes that many bits from the end, as a digit string or an integer" do
      for count <- 1..5 do
        assert text_with(count) == "HELLO WORL", inspect(count)
        assert text_with(Integer.to_string(count)) == "HELLO WORL", inspect(count)
      end
    end

    @payload "15RTgt0PAso;90TKcjM8h6g208CQ0"

    test "a count of 5, the most there can be, still decodes a payload that has room for it" do
      # A type 1 is 168 bits; this payload is 174, and 174 - 5 = 169 still holds a whole message.
      assert {:ok, %{msg_type: 1}} = Ais.parse(@payload, 5)
    end
  end
end
