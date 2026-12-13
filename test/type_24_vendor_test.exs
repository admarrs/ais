defmodule ExAIS.Type24VendorTest do
  @moduledoc """
  Type 24 part B carries a 42-bit manufacturer identification field. ITU-R M.1371-6 Table 78
  splits it into an 18-bit manufacturer ID (three six-bit characters), a 4-bit unit model code
  and a 20-bit unit serial number. Older equipment sends seven six-bit characters instead, so
  `vendor_id` keeps the seven-character decode and the Table 78 fields are added beside it.

  The sentences are real ones from the pyais test corpus. The expected manufacturer, model and
  serial values are what pyais 3.3.1 decodes (it implements Table 78).
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Data.NMEA

  defp decode(sentence) do
    {:ok, s} = NMEA.parse(sentence)
    {:ok, attr} = Ais.parse(s.payload, s.padding)
    attr
  end

  describe "Table 78 fields" do
    test "a manufacturer that follows Table 78" do
      attr = decode("!AIVDM,1,1,,B,H>DQ@04N6DeihhlPPPPPPP000000,0*0E")

      assert attr.manufacturer_id == "FT-"
      assert attr.unit_model_code == 12
      assert attr.serial_number == 461_876
    end

    test "a device that sends a seven character vendor ID" do
      attr = decode("!AIVDM,1,1,,B,H44?BB4lDB1>C1CEC130001@F270,0*04")

      # Read as Table 78 the last four characters are model and serial bits (pyais agrees).
      assert attr.manufacturer_id == "TRA"
      assert attr.unit_model_code == 3
      assert attr.serial_number == 602_195
    end

    test "the same legacy sender on another vessel" do
      attr = decode("!AIVDM,1,1,,B,H43MNI4mDB1>C1C00000001hJB10,0*21")

      assert attr.manufacturer_id == "TRA"
      assert attr.unit_model_code == 3
      assert attr.serial_number == 602_195
    end

    test "a manufacturer with no model code or serial number" do
      attr = decode("!AIVDM,1,1,,A,H7P<1>4UB1I0000F=Aqpoo2P2220,0*3A")

      assert attr.manufacturer_id == "RAY"
      assert attr.unit_model_code == 0
      assert attr.serial_number == 0
    end

    test "no vendor data at all" do
      attr = decode("!AIVDM,1,1,,A,H3HOIFTl00000006Gqjhm01p?650,0*4F")

      assert attr.manufacturer_id == ""
      assert attr.unit_model_code == 0
      assert attr.serial_number == 0
    end

    test "the largest model code and serial number" do
      # Manufacturer "ABC" (1, 2, 3), model 15, serial 1_048_575 (2^20 - 1).
      vendor = <<1::6, 2::6, 3::6, 15::4, 1_048_575::20>>

      payload =
        <<24::6, 0::2, 227_006_810::30, 1::2, 52::8, vendor::bitstring, 0::42, 0::9, 0::9, 0::6,
          0::6, 0::4, 0::2>>

      {:ok, attr} = Ais.parse(six_bit_encode(payload), 0)

      assert attr.manufacturer_id == "ABC"
      assert attr.unit_model_code == 15
      assert attr.serial_number == 1_048_575
    end
  end

  describe "vendor_id is unchanged" do
    test "it is still the seven character decode of the whole field" do
      assert decode("!AIVDM,1,1,,B,H>DQ@04N6DeihhlPPPPPPP000000,0*0E").vendor_id == "FT-1004"
      assert decode("!AIVDM,1,1,,B,H44?BB4lDB1>C1CEC130001@F270,0*04").vendor_id == "TRANSAS"
      assert decode("!AIVDM,1,1,,A,H7P<1>4UB1I0000F=Aqpoo2P2220,0*3A").vendor_id == "RAY"
      assert decode("!AIVDM,1,1,,A,H3HOIFTl00000006Gqjhm01p?650,0*4F").vendor_id == ""
    end

    test "the other part B fields are unchanged" do
      attr = decode("!AIVDM,1,1,,B,H44?BB4lDB1>C1CEC130001@F270,0*04")

      assert %{mmsi: "272880200", part_number: 1, ship_type: 52, call_sign: "USAC"} = attr
    end
  end

  # Armour a bitstring as an AIS payload (the inverse of ExAIS.Data.SixBit.decode/1).
  defp six_bit_encode(bits) do
    pad = rem(6 - rem(bit_size(bits), 6), 6)
    bits = <<bits::bitstring, 0::size(pad)>>

    for <<v::6 <- bits>>, into: "" do
      <<if(v < 40, do: v + 48, else: v + 56)>>
    end
  end
end
