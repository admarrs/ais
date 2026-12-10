defmodule ExAIS.TagGroupTest do
  @moduledoc """
  The `g:` tag-block group (`sentence-in-group - group size - group id`).

  The group value is supplied by the feed. A malformed value must never raise, because the
  tags are handled inside the decode task and a raise there loses every message in the batch.
  As in pyais, a malformed `g:` is ignored and the sentence is handled as if it had no group.
  """
  use ExUnit.Case, async: true

  import Bitwise

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  # A type 5 message split over two sentences.
  @first "!AIVDM,2,1,2,B,53M@a:H00000l5acV20T<DpV0hDLDpB22222220`0`B4467@S5S58;H1ikmi,0*52"
  @second "!AIVDM,2,2,2,B,`;H35888880,2*08"
  @single "!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65"

  defp decode(lines, groups \\ %{}) do
    Decoder.decode_messages(
      lines,
      %{groups: groups, latest: DateTime.from_unix!(0)},
      Ais.all_msg_types()
    )
  end

  defp tagged(tags, sentence), do: "\\#{tags}*00\\#{sentence}"
  defp checksum(body), do: body |> :binary.bin_to_list() |> Enum.reduce(0, &bxor/2)

  defp single_line(group), do: tagged("p:x,g:#{group}", @single)

  describe "valid groups (unchanged)" do
    test "a two sentence group decodes and leaves no state" do
      {decoded, groups, _latest} =
        decode([
          tagged("p:spire,g:1-2-40348012,s:terrestrial,c:1692880962", @first),
          tagged("p:spire,g:2-2-40348012", @second)
        ])

      assert [%{msg_type: 5, s: "terrestrial", g: "1-2-40348012"}] = decoded
      assert groups == %{"spire" => %{}}
    end

    test "a group id with a leading zero is an opaque string" do
      {_decoded, groups, _latest} = decode([tagged("p:spire,g:1-2-0782", @first)])

      assert Map.keys(groups["spire"]) == ["0782"]
    end

    test "the first sentence is held until the last arrives" do
      {[], groups, _} = decode([tagged("p:spire,g:1-2-7", @first)])
      {[decoded], groups, _} = decode([tagged("p:spire,g:2-2-7", @second)], groups)

      assert decoded.msg_type == 5
      assert groups == %{"spire" => %{}}
    end

    test "a three sentence group is merged in order and decoded in full" do
      full = (@first |> String.split(",") |> Enum.at(5)) <> "`;H35888880"
      {:ok, expected} = Ais.parse(full, "2")
      {head, rest} = String.split_at(full, 30)
      {middle, last} = String.split_at(rest, 20)
      line = fn n, text, fill -> sentence("AIVDM,3,#{n},2,B,#{text},#{fill}") end

      {decoded, groups, _} =
        decode([
          tagged("p:x,g:1-3-9", line.(1, head, "0")),
          tagged("p:x,g:2-3-9", line.(2, middle, "0")),
          tagged("p:x,g:3-3-9", line.(3, last, "2"))
        ])

      assert [message] = decoded
      assert Map.take(message, Map.keys(expected)) == expected
      assert groups == %{"x" => %{}}
    end

    test "g: as the first tag is not a group; the sentence fields are used (unchanged)" do
      {[], groups, _} = decode([tagged("g:1-2-9,s:y", @first)])

      assert Map.keys(groups) == ["y"]
      refute Map.has_key?(groups["y"], "9")
    end
  end

  describe "malformed group values" do
    for {name, value} <- [
          {"too few parts", "1-2"},
          {"too many parts", "1-2-9-9"},
          {"non-numeric", "a-b-c"},
          {"trailing characters on the number", "1x-2-9"},
          {"trailing characters on the size", "1-2x-9"},
          {"zero sentence number", "0-2-9"},
          {"zero group size", "1-0-9"},
          {"negative sentence number", "-1-2-9"},
          {"sentence number above size", "3-2-9"},
          {"empty id", "1-2-"},
          {"colons", "1:2:3"}
        ] do
      test "#{name} does not raise and does not lose the batch" do
        {decoded, groups, _} = decode([single_line(unquote(value)), single_line("1-1-5")])

        assert [%{msg_type: 9}, %{msg_type: 9}] = decoded
        assert groups == %{}
      end

      test "#{name} is handled as if there were no group" do
        {decoded, _groups, _} =
          decode([
            tagged("p:x,s:y,g:#{unquote(value)}", @first),
            tagged("p:x,s:y,g:#{unquote(value)}", @second)
          ])

        assert [%{msg_type: 5}] = decoded
      end
    end
  end

  test "an empty g: value fails the line pattern and drops the line without raising" do
    {decoded, groups, _} = decode([single_line(""), single_line("1-1-5")])

    assert [%{msg_type: 9}] = decoded
    assert groups == %{}
  end

  describe "repeated g: tags" do
    # decode_tags/1 keeps the last g:, and the group path must read the same one.
    test "a valid last g: is the group, whatever came before" do
      {decoded, groups, _} =
        decode([
          tagged("p:x,g:bad,g:1-2-A", @first),
          tagged("p:x,g:bad,g:2-2-A", @second)
        ])

      assert [%{msg_type: 5}] = decoded
      assert groups == %{"x" => %{}}
    end

    test "a malformed last g: means no group, so the NMEA fields are used" do
      {decoded, _groups, _} =
        decode([
          tagged("p:x,s:y,g:1-2-A,g:bad", @first),
          tagged("p:x,s:y,g:2-2-A,g:bad", @second)
        ])

      assert [%{msg_type: 5}] = decoded
    end
  end

  describe "a group of one sentence" do
    test "g:1-1 is decoded as a single sentence message" do
      {decoded, groups, _} = decode([single_line("1-1-9")])

      assert [%{msg_type: 9, g: "1-1-9"}] = decoded
      assert groups == %{}
    end
  end

  defp sentence(body), do: "!#{body}*#{hex(checksum(body))}"
  defp hex(n), do: n |> Integer.to_string(16) |> String.pad_leading(2, "0")
end
