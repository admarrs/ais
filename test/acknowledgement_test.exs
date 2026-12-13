defmodule ExAIS.AcknowledgementTest do
  @moduledoc """
  Types 7 (binary acknowledge) and 13 (safety related acknowledge) share one layout: a 40 bit
  header followed by one to four acknowledged stations, 32 bits each (a 30 bit MMSI and a 2 bit
  sequence number). The decoder has one clause per station count, so each count needs its own
  test (ITU-R M.1371-6, "72 to 168 bits").

  The sentences carry a sender (MMSI 366123456) and stations 227123456, 227654321, 366000001
  and 205000002 with sequence numbers 1, 2, 3 and 0. The values are what pyais 3.3.1 decodes.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Data.NMEA
  alias ExAIS.Test.AisBits

  @sentences %{
    7 => [
      "!AIVDM,1,1,,A,75M:Ih0n9`@1,0*04",
      "!AIVDM,1,1,,A,75M:Ih0n9`@1=TKbiP,4*79",
      "!AIVDM,1,1,,A,75M:Ih0n9`@1=TKbiUM2oPL,2*76",
      "!AIVDM,1,1,,A,75M:Ih0n9`@1=TKbiUM2oPLhp3D8,0*23"
    ],
    13 => [
      "!AIVDM,1,1,,A,=5M:Ih0n9`@1,0*0E",
      "!AIVDM,1,1,,A,=5M:Ih0n9`@1=TKbiP,4*73",
      "!AIVDM,1,1,,A,=5M:Ih0n9`@1=TKbiUM2oPL,2*7C",
      "!AIVDM,1,1,,A,=5M:Ih0n9`@1=TKbiUM2oPLhp3D8,0*29"
    ]
  }

  @stations [{227_123_456, 1}, {227_654_321, 2}, {366_000_001, 3}, {205_000_002, 0}]

  defp decode(sentence) do
    {:ok, s} = NMEA.parse(sentence)
    {:ok, attr} = Ais.parse(s.payload, s.padding)
    attr
  end

  for type <- [7, 13], count <- 1..4 do
    test "type #{type} acknowledging #{count} station(s)" do
      sentence = Enum.at(Map.fetch!(@sentences, unquote(type)), unquote(count) - 1)
      attr = decode(sentence)

      assert attr.msg_type == unquote(type)
      assert attr.mmsi == "366123456"
      assert attr.repeat_indicator == 0
      assert attr.spare == 0

      for {{id, seq}, n} <- Enum.with_index(Enum.take(@stations, unquote(count)), 1) do
        assert Map.fetch!(attr, :"id_#{n}") == id
        assert Map.fetch!(attr, :"seq_#{n}") == seq
      end

      # Only the stations the message carries are present.
      for n <- (unquote(count) + 1)..5//1 do
        refute Map.has_key?(attr, :"id_#{n}")
        refute Map.has_key?(attr, :"seq_#{n}")
      end
    end
  end

  test "bits past the last whole station are ignored, and repeat and spare are read" do
    # Header (repeat 2, spare 3), two whole stations and 20 more bits: the partial third is not
    # decoded.
    {payload, fill} =
      AisBits.build([
        {6, 7},
        {2, 2},
        {30, 366_123_456},
        {2, 3},
        {30, 227_123_456},
        {2, 1},
        {30, 227_654_321},
        {2, 2},
        {20, 0}
      ])

    assert {:ok, attr} = Ais.parse(payload, fill)
    assert attr.repeat_indicator == 2
    assert attr.spare == 3
    assert attr.id_1 == 227_123_456
    assert attr.id_2 == 227_654_321
    refute Map.has_key?(attr, :id_3)
  end

  test "every sequence number of a 4 station message is read at full width" do
    {payload, fill} =
      AisBits.build([
        {6, 13},
        {2, 0},
        {30, 366_123_456},
        {2, 0},
        {30, 1},
        {2, 3},
        {30, 2},
        {2, 3},
        {30, 3},
        {2, 3},
        {30, 4},
        {2, 3}
      ])

    assert {:ok, attr} = Ais.parse(payload, fill)
    assert [attr.seq_1, attr.seq_2, attr.seq_3, attr.seq_4] == [3, 3, 3, 3]
    assert [attr.id_1, attr.id_2, attr.id_3, attr.id_4] == [1, 2, 3, 4]
  end
end
