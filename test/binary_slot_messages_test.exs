defmodule ExAIS.BinarySlotMessagesTest do
  @moduledoc """
  Type 25 (single slot binary message) and type 26 (multiple slot binary message with
  communication state) share a header of a 1 bit destination indicator and a 1 bit binary data
  flag. When the destination indicator is 1 a 30 bit destination ID and 2 spare bits follow.
  Type 25 then has the binary data, which starts with a 16 bit application identifier when the
  binary data flag is 1; type 26 has binary data followed by a 20 bit radio status.

  The expected values are the fields each message is built from. pyais 3.3.1 is not used as the
  oracle here: it returns the wrong data for an addressed type 25 and includes the radio bits in
  the data of a type 26.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Test.AisBits

  @sender 366_123_456
  @destination 227_123_456
  @data [{16, 0xABCD}, {8, 0x5A}]

  defp parse(fields) do
    {payload, fill} = AisBits.build(fields)
    {:ok, attr} = Ais.parse(payload, fill)
    attr
  end

  defp header(type, destination_indicator, binary_data_flag) do
    [{6, type}, {2, 0}, {30, @sender}, {1, destination_indicator}, {1, binary_data_flag}]
  end

  describe "type 25" do
    test "broadcast, unstructured binary data" do
      attr = parse(header(25, 0, 0) ++ @data)

      assert attr.msg_type == 25
      assert attr.mmsi == "366123456"
      assert attr.destination_indicator == 0
      assert attr.binary_data_flag == 0
      assert attr.binary_data == <<0xAB, 0xCD, 0x5A>>
      refute Map.has_key?(attr, :destination_id)
      refute Map.has_key?(attr, :application_identifier)
    end

    test "broadcast, structured binary data starts with the application identifier" do
      attr = parse(header(25, 0, 1) ++ [{16, 0x1234}] ++ @data)

      assert attr.binary_data_flag == 1
      assert attr.application_identifier == 0x1234
      assert attr.binary_data == <<0xAB, 0xCD, 0x5A>>
      refute Map.has_key?(attr, :destination_id)
    end

    test "addressed, unstructured binary data" do
      attr = parse(header(25, 1, 0) ++ [{30, @destination}, {2, 0b10}] ++ @data)

      assert attr.destination_indicator == 1
      assert attr.destination_id == @destination
      assert attr.spare == 0b10
      assert attr.binary_data == <<0xAB, 0xCD, 0x5A>>
      refute Map.has_key?(attr, :application_identifier)
    end

    test "addressed, structured binary data" do
      attr = parse(header(25, 1, 1) ++ [{30, @destination}, {2, 0}, {16, 0x1234}] ++ @data)

      assert attr.destination_id == @destination
      assert attr.application_identifier == 0x1234
      assert attr.binary_data == <<0xAB, 0xCD, 0x5A>>
    end
  end

  describe "type 26" do
    test "broadcast: binary data then the radio status" do
      attr = parse(header(26, 0, 0) ++ @data ++ [{20, 0x12345}])

      assert attr.msg_type == 26
      assert attr.mmsi == "366123456"
      assert attr.destination_indicator == 0
      assert attr.radio_status == 0x12345
      assert attr.binary_data == 0xABCD5A
      refute Map.has_key?(attr, :destination_id)
    end

    test "addressed: destination and spare come before the binary data" do
      attr =
        parse(header(26, 1, 0) ++ [{30, @destination}, {2, 0b10}] ++ @data ++ [{20, 0x12345}])

      assert attr.destination_id == @destination
      assert attr.spare == 0b10
      assert attr.radio_status == 0x12345
      assert attr.binary_data == 0xABCD5A
    end

    test "with no binary data the radio status is all that remains" do
      attr = parse(header(26, 0, 0) ++ [{20, 0xFFFFF}])

      assert attr.radio_status == 0xFFFFF
      assert attr.binary_data == 0
    end
  end
end
