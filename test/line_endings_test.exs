defmodule ExAIS.LineEndingsTest do
  @moduledoc """
  NMEA 0183 sentences are terminated `<CR><LF>` (IEC 61162-1), so a line handed to the decoder
  may still carry its terminator. pyais strips each line before decoding.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @single "\\s:x,c:1782400298*00\\!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65"
  @first "\\s:x,c:1782400298*00\\!AIVDM,2,1,5,B,538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kk,0*2D"
  @second "\\s:x,c:1782400298*00\\!AIVDM,2,2,5,B,SQ@m3l`8880,2*0A"
  @group_first "\\p:spire,g:1-2-7,s:t,c:1692880962*22\\!AIVDM,2,1,2,B,53M@a:H00000l5acV20T<DpV0hDLDpB22222220`0`B4467@S5S58;H1ikmi,0*52"
  @group_second "\\p:spire,g:2-2-7*55\\!AIVDM,2,2,2,B,`;H35888880,2*08"

  defp decode(lines, groups \\ %{}) do
    Decoder.decode_messages(
      lines,
      %{groups: groups, latest: DateTime.from_unix!(0)},
      Ais.all_msg_types()
    )
  end

  describe "terminators" do
    for {name, terminator} <- [
          {"none", ""},
          {"LF", "\n"},
          {"CRLF", "\r\n"},
          {"CR", "\r"},
          {"repeated CRLF", "\r\n\r\n"},
          {"repeated LF", "\n\n"}
        ] do
      test "#{name} is accepted and not carried into the result" do
        {[decoded], _groups, _latest} = decode([@single <> unquote(terminator)])

        assert decoded.msg_type == 9
        assert decoded.checksum == "65"
        assert decoded.padding == "0"
      end
    end

    test "a line that is only a terminator is dropped" do
      assert {[], %{}, _} = decode(["\r\n", "\n", "\r", ""])
    end
  end

  describe "multi-sentence messages" do
    test "fragments with CRLF terminators are reassembled" do
      {[decoded], groups, _} = decode([@first <> "\r\n", @second <> "\r\n"])

      assert decoded.msg_type == 5
      assert groups == %{"x" => %{}}
    end

    test "g: group fragments with CRLF terminators are reassembled" do
      {[decoded], groups, _} = decode([@group_first <> "\r\n", @group_second <> "\r\n"])

      assert decoded.msg_type == 5
      assert groups == %{"spire" => %{}}
    end

    test "a mix of terminators across fragments is reassembled" do
      {[decoded], _groups, _} = decode([@first, @second <> "\r\n"])

      assert decoded.msg_type == 5
    end
  end

  describe "everything else about a line is unchanged" do
    test "a carriage return inside the line is still rejected" do
      broken = String.replace(@single, ",0*65", "\r,0*65")

      assert {[], _, _} = decode([broken <> "\r\n"])
    end

    test "trailing spaces and tabs are still rejected" do
      assert {[], _, _} = decode([@single <> " "])
      assert {[], _, _} = decode([@single <> "\t\r\n"])
    end

    test "a bad checksum is still rejected with a terminator" do
      bad = String.replace(@single, "*65", "*66")

      assert {[], _, _} = decode([bad <> "\r\n"])
    end

    test "valid lines without terminators decode exactly as before" do
      {with_terminator, _, _} = decode([@single <> "\r\n"])
      {without, _, _} = decode([@single])

      assert with_terminator == without
    end
  end
end
