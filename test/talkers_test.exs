defmodule ExAIS.TalkersTest do
  @moduledoc """
  IEC 61162-1 gives AIS ten talker IDs: AB, AD, AI, AN, AR, AS, AT, AX, BS and SA. Sentences from
  any of them are decoded; others are not. (pyais accepts every two-letter talker; its own tests
  use AD, AR, AS, AT, AX and SA.)
  """
  use ExUnit.Case, async: true

  import Bitwise

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @all Ais.all_msg_types()
  @talkers ~w(AB AD AI AN AR AS AT AX BS SA)
  @payload "15M67FC000G?ufbE`FepT@3n00Sa"

  defp sentence(talker, formatter, fields) do
    body = "#{talker}#{formatter},#{fields}"
    sum = body |> :binary.bin_to_list() |> Enum.reduce(0, &bxor/2)
    "!#{body}*#{sum |> Integer.to_string(16) |> String.pad_leading(2, "0")}"
  end

  defp single(talker, formatter), do: sentence(talker, formatter, "1,1,,B,#{@payload},0")
  defp tagged(line), do: "\\c:1700000000*00\\" <> line
  defp state, do: %{groups: %{}, latest: DateTime.from_unix!(0)}

  describe "every AIS talker, with VDM and VDO" do
    for talker <- @talkers, formatter <- ["VDM", "VDO"] do
      test "#{talker}#{formatter}, with a tag block" do
        line = single(unquote(talker), unquote(formatter)) |> tagged()

        assert {[message], _, _} = Decoder.decode_messages([line], state(), @all)
        assert message.msg_type == 1
        assert message.mmsi == "366053209"
        assert message.talker == "!" <> unquote(talker)
        assert message.formatter == unquote(formatter)
      end

      test "#{talker}#{formatter}, bare" do
        line = single(unquote(talker), unquote(formatter))

        assert {:ok, %{msg_type: 1, mmsi: "366053209", talker: talker}} =
                 Decoder.decode_nmea(line, @all)

        assert talker == "!" <> unquote(talker)
      end
    end
  end

  describe "a multi-part message from one of the new talkers" do
    # a type 5 split in two sentences, written for this test; the checksums are computed
    @first "5Fe=8B02>ia4=50<0020<5=@Dhv0t8T@u<0000001PV854Si0;mR@CPH1"
    @second "3p0hDm1C3h000000"

    for talker <- ~w(AD AR AS AT AX SA) do
      test "#{talker} reassembles" do
        lines =
          [
            sentence(unquote(talker), "VDM", "2,1,4,A,#{@first},0"),
            sentence(unquote(talker), "VDM", "2,2,4,A,#{@second},2")
          ]
          |> Enum.map(&tagged/1)

        assert {[%{msg_type: 5, talker: talker}], _, _} =
                 Decoder.decode_messages(lines, state(), @all)

        assert talker == "!" <> unquote(talker)
      end
    end

    test "parts from different talkers are not joined" do
      lines =
        [
          sentence("AD", "VDM", "2,1,4,A,#{@first},0"),
          sentence("AR", "VDM", "2,2,4,A,#{@second},2")
        ]
        |> Enum.map(&tagged/1)

      assert {[], _, _} = Decoder.decode_messages(lines, state(), @all)
    end
  end

  describe "talkers that are not AIS" do
    for talker <- ~w(XX GP SD AA AC AE ai Ai BA SB) do
      test "#{talker} is dropped" do
        line = single(unquote(talker), "VDM")
        assert {[], _, _} = Decoder.decode_messages([tagged(line)], state(), @all)
        assert {:error, _} = Decoder.decode_nmea(line, @all)
      end
    end

    test "a formatter that is not VDM or VDO is dropped for the new talkers too" do
      for talker <- ~w(AD AR SA), formatter <- ~w(VDX VDQ VSD) do
        line = single(talker, formatter)
        assert {[], _, _} = Decoder.decode_messages([tagged(line)], state(), @all)
      end
    end
  end
end
