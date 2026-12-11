defmodule ExAIS.InterrogationAndLongRangeTest do
  @moduledoc """
  Layout-level tests for type 15 (interrogation) and the position latency bit of type 27.

  `ais_test.exs` already decodes one pyais sentence per type 15 layout. These tests build the
  payloads with `AisBits` at the exact lengths of ITU-R M.1371-6 Table 64 (88, 90, 110 and 160
  bits; pyais only produces the full 160 bit layout) and check the short-payload behaviour.
  Type 27 gets the two values of the position latency bit (Table 83), which no other test
  asserts, together with the spec mandated repeat indicator of 3.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Test.AisBits

  defp decode_bits(fields) do
    {payload, fill} = AisBits.build(fields)
    {:ok, attr} = Ais.parse(payload, Integer.to_string(fill))
    attr
  end

  describe "type 15 (interrogation), Table 64" do
    # Source 366123456, interrogating 227123456 (messages 3 at offset 10, 5 at offset 20) and
    # 227654321 (message 18 at offset 30). Each layout carries 2 spare bits after every group.
    @header [{6, 15}, {2, 0}, {30, 366_123_456}, {2, 0}]
    @first [{30, 227_123_456}, {6, 3}, {12, 10}, {2, 0}]
    @second_message [{6, 5}, {12, 20}, {2, 0}]
    @second_station [{30, 227_654_321}, {6, 18}, {12, 30}, {2, 0}]

    test "one station, one message (88 bits with the trailing spare omitted)" do
      attr = decode_bits(@header ++ [{30, 227_123_456}, {6, 3}, {12, 10}])

      assert attr == %{
               msg_type: 15,
               mmsi: "366123456",
               repeat_indicator: 0,
               spare1: 0,
               destination_id_1: 227_123_456,
               msg_type_1: 3,
               slot_offset_1: 10
             }
    end

    test "one station, one message (90 bits)" do
      attr = decode_bits(@header ++ @first)
      assert attr.destination_id_1 == 227_123_456
      assert attr.msg_type_1 == 3
      assert attr.slot_offset_1 == 10
      refute Map.has_key?(attr, :msg_type_1_2)
      refute Map.has_key?(attr, :destination_id_2)
    end

    test "one station, two messages (110 bits)" do
      attr = decode_bits(@header ++ @first ++ @second_message)

      assert attr.msg_type == 15
      assert attr.destination_id_1 == 227_123_456
      assert {attr.msg_type_1, attr.slot_offset_1} == {3, 10}
      assert {attr.msg_type_1_2, attr.slot_offset_1_2} == {5, 20}
      refute Map.has_key?(attr, :destination_id_2)
      refute Map.has_key?(attr, :msg_type_2)
    end

    test "two stations, full layout (160 bits)" do
      attr = decode_bits(@header ++ @first ++ @second_message ++ @second_station)

      assert attr.msg_type == 15
      assert attr.mmsi == "366123456"
      assert attr.repeat_indicator == 0
      assert attr.destination_id_1 == 227_123_456
      assert {attr.msg_type_1, attr.slot_offset_1} == {3, 10}
      assert {attr.msg_type_1_2, attr.slot_offset_1_2} == {5, 20}
      assert attr.destination_id_2 == 227_654_321
      assert {attr.msg_type_2, attr.slot_offset_2} == {18, 30}
    end

    test "two stations, one message each (second message of the first station zero)" do
      attr =
        decode_bits(
          @header ++
            @first ++ [{6, 0}, {12, 0}, {2, 0}] ++ @second_station
        )

      assert {attr.msg_type_1, attr.slot_offset_1} == {3, 10}
      assert {attr.msg_type_1_2, attr.slot_offset_1_2} == {0, 0}
      assert attr.destination_id_2 == 227_654_321
      assert {attr.msg_type_2, attr.slot_offset_2} == {18, 30}
    end

    test "a message shorter than the 88 bit minimum matches no layout" do
      {payload, fill} = AisBits.build(@header ++ [{30, 227_123_456}, {6, 3}])
      padding = Integer.to_string(fill)

      assert {:invalid, %{}} = Ais.parse(payload, padding, [15], strict: true)
      # By default an unmatched layout gives up and returns only the type.
      assert {:ok, %{msg_type: 15}} == Ais.parse(payload, padding)
    end
  end

  describe "type 27 position latency (Table 83)" do
    # id 27, repeat 3, mmsi, accuracy 1, raim 1, status 5, lon 18 bits, lat 17 bits (1/10 min),
    # sog 12, cog 90, latency, spare.
    defp type_27(latency) do
      decode_bits([
        {6, 27},
        {2, 3},
        {30, 366_123_456},
        {1, 1},
        {1, 1},
        {4, 5},
        {18, round(-122.4 * 600)},
        {17, round(37.8 * 600)},
        {6, 12},
        {9, 90},
        {1, latency},
        {1, 0}
      ])
    end

    test "latency below 5 seconds is 0" do
      attr = type_27(0)
      assert attr.position_latency == 0
      assert attr.repeat_indicator == 3
      assert attr.position_accuracy == 1 and attr.raim_flag == 1
      assert attr.navigational_status == 5
      assert {attr.sog, attr.cog} == {12, 90}
      assert_in_delta attr.longitude, -122.4, 1.0e-6
      assert_in_delta attr.latitude, 37.8, 1.0e-6
    end

    test "latency above 5 seconds is 1 and changes nothing else" do
      assert Map.delete(type_27(1), :position_latency) ==
               Map.delete(type_27(0), :position_latency)

      assert type_27(1).position_latency == 1
    end
  end
end
