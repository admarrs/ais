defmodule ExAIS.Data.LineTest do
  @moduledoc """
  The single-pass reader for a tag block and one complete sentence. It either returns exactly what
  the general path returns, or `:slow` and leaves the line to it; these tests pin which is which.
  The differential fuzz covers the "exactly what" part on mutated lines.
  """
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias ExAIS.Data.Ais
  alias ExAIS.Data.Line
  alias ExAIS.Decoder.Core
  alias ExAIS.Test.AisBits

  @all Ais.all_msg_types()
  @sentence "!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65"
  @first "!AIVDM,2,1,5,B,538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kk,0*2D"

  defp line(tags, sentence), do: "\\" <> tags <> "*00\\" <> sentence

  defp with_checksum(body) do
    sum = for(<<c <- body>>, reduce: 0, do: (acc -> Bitwise.bxor(acc, c)))
    "!#{body}*#{sum |> Integer.to_string(16) |> String.pad_leading(2, "0")}"
  end

  defp fast(line, cache \\ nil), do: Line.decode(line, @all, [strict: false], cache)

  test "decodes a tagged single sentence to what the general path returns" do
    line = line("s:rx1,c:1700000000", @sentence)
    assert {{:ok, decoded}, _cache} = fast(line)

    assert {general, _} =
             Core.decode_message_general(line, %{}, DateTime.from_unix!(0), @all, strict: false)

    assert decoded == general
    assert decoded.msg_type == 9
    assert decoded.s == "rx1"
  end

  test "the c: time is cached for the next line with the same value" do
    line = line("c:1700000000", @sentence)
    {{:ok, first}, cache} = fast(line)
    assert {"1700000000", %DateTime{}} = cache
    assert {{:ok, second}, ^cache} = fast(line, cache)
    assert first == second
  end

  test "an unusable c: value is the receive time and is not cached" do
    assert {{:ok, %{c: "abc", timestamp: %DateTime{}}}, nil} = fast(line("c:abc", @sentence))
  end

  test "a bad sentence checksum is left to the general path, which drops the line" do
    bad = line("c:1700000000", String.replace(@sentence, "*65", "*66"))
    assert {:slow, nil} = fast(bad)

    assert {nil, _} =
             Core.decode_message(bad, %{groups: %{}, latest: DateTime.from_unix!(0)}, @all)
  end

  test "a type that was not asked for is an error" do
    assert {:error, {"1700000000", %DateTime{}}} =
             Line.decode(line("c:1700000000", @sentence), [1], [strict: false], nil)
  end

  test "everything it is not sure about goes to the general path" do
    slow = [
      # a group tag
      line("g:1-2-3,c:1700000000", @sentence),
      # a part of a multi-sentence message
      line("c:1700000000", @first),
      # a colon inside a value, an empty value, an unknown or unhandled tag letter
      line("s:host:1,c:1700000000", @sentence),
      line("s:,c:1700000000", @sentence),
      line("x:1,c:1700000000", @sentence),
      line("d:a,c:1700000000", @sentence),
      # no tag block, or a sentence of another talker
      @sentence,
      line("c:1700000000", String.replace(@sentence, "AIVDM", "GPVDM")),
      # a sentence with a space in it (the general path's line pattern rejects it), checksum right
      line("c:1700000000", with_checksum("AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0 ")),
      line("c:1700000000", with_checksum("AIVDM,1, 1,,B,91b544h70LwpTKnM0ghE0:P245pd,0")),
      # a tag value that spells a sentence start: the general path takes the tags for the sentence
      line("s:!AIVDM,c:1700000000", @sentence),
      line("t:a!BSVDOb,c:1700000000", @sentence),
      # not a line at all
      "",
      "\\",
      <<255, 0>>,
      line("c:1700000000", "!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*6")
    ]

    for line <- slow, do: assert({:slow, nil} = fast(line), "expected :slow for #{inspect(line)}")
  end

  test "text_padding is passed through to the payload decoder" do
    six = fn c -> if c >= 64, do: c - 64, else: c end
    name = for c <- String.to_charlist("SEA@STAR") ++ List.duplicate(?@, 12), do: {6, six.(c)}
    {payload, fill} = AisBits.build([{6, 24}, {2, 0}, {30, 227_006_920}, {2, 0}] ++ name)
    body = "AIVDM,1,1,,B,#{payload},#{fill}"
    sum = for(<<c <- body>>, reduce: 0, do: (acc -> Bitwise.bxor(acc, c)))
    hex = sum |> Integer.to_string(16) |> String.pad_leading(2, "0")
    line = line("c:1700000000", "!#{body}*#{hex}")

    for {opts, name} <- [
          {[], "SEASTAR"},
          {[text_padding: :join], "SEASTAR"},
          {[text_padding: :end], "SEA"}
        ] do
      assert {{:ok, %{name: ^name}}, _} = Line.decode(line, @all, opts, nil)
    end
  end

  test "a latest that is not a DateTime is handled by the general path, as it always was" do
    line = line("c:1700000000", @sentence)
    state = %{groups: %{}, latest: nil}

    capture_log(fn ->
      assert {nil, %{latest: nil}} = Core.decode_message(line, state, @all)
      assert {[], %{}, nil} = Core.decode_messages([line], state, @all)
    end)
  end
end
