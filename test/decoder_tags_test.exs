defmodule ExAIS.DecoderTagsTest do
  @moduledoc """
  What the decoder does with the tag block in front of a sentence: every tag it understands is
  surfaced on the decoded message, a block with no `c:` timestamp still decodes and leaves the
  decoder's `latest` time alone, and `process_group/4` ignores a group tag it cannot read.
  """
  use ExUnit.Case, async: true

  import Bitwise

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @payload "13aIkM@P00PJ@qPNL=e@0?wJ28JO"
  @epoch ~U[1970-01-01 00:00:00Z]

  defp checksum(body), do: body |> :binary.bin_to_list() |> Enum.reduce(0, &bxor/2)

  defp hex(n), do: n |> Integer.to_string(16) |> String.pad_leading(2, "0")

  defp sentence do
    body = "AIVDM,1,1,,A,#{@payload},0"
    "!#{body}*#{hex(checksum(body))}"
  end

  defp line(tags), do: "\\#{tags}*#{hex(checksum(tags))}\\#{sentence()}"

  defp decode(lines) do
    state = %{groups: %{}, latest: @epoch}
    Decoder.decode_messages(lines, state, Ais.all_msg_types())
  end

  describe "tags surfaced on the decoded message" do
    test "source, timestamp, quality and text tags" do
      {[message], _groups, latest} = decode([line("s:station1,c:1782400298,q:7,t:hello")])

      assert %{msg_type: 1, s: "station1", c: "1782400298", q: "7", t: "hello"} = message
      assert message.timestamp == ~U[2026-06-25 15:11:38Z]
      assert latest == message.timestamp
    end
  end

  describe "a tag block with no c: timestamp" do
    test "decodes, has no timestamp, and leaves latest alone" do
      {[message], _groups, latest} = decode([line("s:station1")])

      assert %{msg_type: 1, s: "station1"} = message
      refute Map.has_key?(message, :timestamp)
      assert latest == @epoch
    end
  end

  describe "process_group/4 with a group tag it cannot use" do
    test "a missing g: tag is ignored" do
      groups = %{"p" => %{}}

      assert {nil, ^groups} =
               Decoder.process_group(["s:x", sentence()], groups, Ais.all_msg_types())
    end

    test "a g: tag that is not number-size-id is ignored" do
      groups = %{}

      for bad <- ["g:abc", "g:1-2", "g:0-2-5", "g:3-2-5", "g:1-2-"] do
        assert {nil, ^groups} =
                 Decoder.process_group(["s:x," <> bad, sentence()], groups, Ais.all_msg_types())
      end
    end
  end
end
