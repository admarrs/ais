defmodule ExAIS.TagLettersTest do
  @moduledoc """
  The tag block parameters of NMEA 4.0 are c (time), d (destination), g (grouping), n (line
  count), r (relative time), s (source) and t (text); aggregators add others such as p and q.
  A tag the decoder does not use must never cost the line, so any single letter is accepted,
  the ones that are understood are surfaced, and the rest are ignored.
  """
  use ExUnit.Case, async: true

  import Bitwise

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @payload "13aIkM@P00PJ@qPNL=e@0?wJ28JO"
  @first_5 "538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kk"
  @second_5 "SQ@m3l`8880"

  defp checksum(body), do: body |> :binary.bin_to_list() |> Enum.reduce(0, &bxor/2)

  defp hex(n), do: n |> Integer.to_string(16) |> String.pad_leading(2, "0")

  defp sentence(payload, fill \\ 0, total \\ 1, current \\ 1, seq \\ "") do
    body = "AIVDM,#{total},#{current},#{seq},A,#{payload},#{fill}"
    "!#{body}*#{hex(checksum(body))}"
  end

  defp line(tags, sentence), do: "\\#{tags}*#{hex(checksum(tags))}\\#{sentence}"

  defp decode(lines) do
    state = %{groups: %{}, latest: ~U[1970-01-01 00:00:00Z]}
    {decoded, _groups, _latest} = Decoder.decode_messages(lines, state, Ais.all_msg_types())
    decoded
  end

  describe "a tag block with any of the standard tags" do
    for {tags, surfaced} <- [
          {"s:x,n:42,c:1782400298", %{s: "x", n: "42", c: "1782400298"}},
          {"r:1234,c:1782400298", %{r: "1234", c: "1782400298"}},
          {"d:myship,c:1782400298", %{d: "myship", c: "1782400298"}},
          {"c:1782400298,t:hello", %{t: "hello"}},
          {"s:x,p:prov,q:3,c:1782400298", %{s: "x", p: "prov", q: "3"}}
        ] do
      test "#{tags} decodes and surfaces its tags" do
        assert [message] = decode([line(unquote(tags), sentence(@payload))])

        assert %{msg_type: 1} = message

        assert unquote(Macro.escape(surfaced)) ==
                 Map.take(message, Map.keys(unquote(Macro.escape(surfaced))))
      end
    end
  end

  describe "a tag the decoder does not use" do
    test "does not drop the line and does not appear in the result" do
      assert [message] = decode([line("c:1782400298,i:foo,z:bar", sentence(@payload))])

      assert %{msg_type: 1, c: "1782400298"} = message
      refute Map.has_key?(message, :i)
      refute Map.has_key?(message, :z)
    end

    test "an upper case tag letter is accepted too" do
      assert [%{msg_type: 1}] = decode([line("S:x,c:1782400298", sentence(@payload))])
      assert [%{msg_type: 1}] = decode([line("c:1782400298,S:x", sentence(@payload))])
    end
  end

  describe "other tags next to a group or a multi-sentence message" do
    test "a g: group still reassembles when each line also has n:" do
      lines = [
        line("s:x,n:1,g:1-2-7,c:1782400298", sentence(@first_5, 0, 2, 1, "5")),
        line("n:2,g:2-2-7,s:x", sentence(@second_5, 2, 2, 2, "5"))
      ]

      assert [%{msg_type: 5, g: "1-2-7"}] = decode(lines)
    end

    test "sequential fragments reassemble when each line also has n:" do
      lines = [
        line("s:x,n:1,c:1782400298", sentence(@first_5, 0, 2, 1, "5")),
        line("s:x,n:2,c:1782400298", sentence(@second_5, 2, 2, 2, "5"))
      ]

      assert [%{msg_type: 5}] = decode(lines)
    end
  end

  describe "a value that contains a colon" do
    test "is kept whole" do
      assert [message] = decode([line("s:host:1,d:a:b,c:1782400298", sentence(@payload))])

      assert %{s: "host:1", d: "a:b"} = message
    end
  end

  describe "lines that are still rejected" do
    test "a tag block with no tag" do
      assert [] = decode([line("", sentence(@payload))])
    end

    test "a tag without a value" do
      assert [] = decode([line("s:,c:1782400298", sentence(@payload))])
    end

    test "a digit is not a tag letter" do
      assert [] = decode([line("1:x,c:1782400298", sentence(@payload))])
    end
  end
end
