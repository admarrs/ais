defmodule ExAIS.FillBitsTest do
  @moduledoc """
  The fill-bit field of a sentence says how many padding bits end the last payload character.
  They are removed before decoding, except that the count is ignored for a payload that is
  exactly the minimum length of its type (ITU-R M.1371-6 "Number of bits"): a whole-character
  message of that size has no room for padding. Some receivers report a non-zero count on a
  full-length message, and every such message used to be dropped.

  The sentences are real ones from the pyais test corpus. pyais 3.3.1 honours the count, so it
  reads fewer bits and gets a different `communication_state` (1076 against 34463 for the first
  sentence); every other field is identical, and it does decode them.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Data.NMEA
  alias ExAIS.Test.AisBits

  # Type 1, 28 characters = exactly 168 bits, so any fill count is wrong.
  @wrong_fill [
    "!AIVDM,1,1,,A,13aIkM@P00PJ@qPNL=e@0?wJ28JO,5*63",
    "!AIVDM,1,1,,A,176wWo002J0MpFPNlFqr6p620D7u,5*2C",
    "!AIVDM,1,1,,A,13bV6F7P1>0IDt`NUQk;f?vJ05J0,5*24",
    "!AIVDM,1,1,,A,13c:Bh000oPLEHTNUniafWlT0@;l,5*1B",
    "!AIVDM,1,1,,A,13aI9awP00PLJ0@NSp8J0Ow<28Es,5*47",
    "!AIVDM,1,1,,A,101A9kPP03PLIN0NV45aH?vP25J4,5*78"
  ]

  describe "a wrong fill count on a full-length message" do
    for sentence <- @wrong_fill do
      test "decodes #{sentence}" do
        {:ok, s} = NMEA.parse(unquote(sentence))

        assert s.padding == "5"
        assert {:ok, %{msg_type: 1} = decoded} = Ais.parse(s.payload, s.padding)

        # The same payload with the correct count (0).
        assert {:ok, decoded} == Ais.parse(s.payload, "0")
      end
    end

    test "the decoded values match pyais" do
      {:ok, s} = NMEA.parse("!AIVDM,1,1,,A,13aIkM@P00PJ@qPNL=e@0?wJ28JO,5*63")
      {:ok, attr} = Ais.parse(s.payload, s.padding)

      # pyais 3.3.1 for the same payload with fill 0: mmsi 244740981, lon 5.737467,
      # lat 53.199235, second 45, radio 34463. (With fill 5 it also gives all of these except
      # radio, which is 1076 because it reads five bits fewer.)
      assert attr.mmsi == "244740981"
      assert_in_delta attr.longitude, 5.737467, 1.0e-6
      assert_in_delta attr.latitude, 53.199235, 1.0e-6
      assert attr.time_stamp == 45
      assert attr.communication_state == 34_463
    end

    test "the count may be an integer as well as a string" do
      {:ok, s} = NMEA.parse("!AIVDM,1,1,,A,13aIkM@P00PJ@qPNL=e@0?wJ28JO,5*63")

      assert {:ok, %{msg_type: 1}} = Ais.parse(s.payload, 5)
      assert Ais.parse(s.payload, 5) == Ais.parse(s.payload, 0)
    end

    test "a whole-character message of the minimum length cannot carry padding" do
      # 168 raw bits is a whole type 1 message, so a reported fill of 1 cannot be right and is
      # ignored. If the sender really meant a 167 bit message, that message was malformed.
      {payload, 0} = AisBits.build([{6, 1}, {162, 0}])

      assert {:ok, %{msg_type: 1}} = Ais.parse(payload, 1)
    end
  end

  describe "strict mode" do
    test "honours the count, so a message one bit short of its minimum is rejected" do
      {payload, 0} = AisBits.build([{6, 1}, {162, 0}])

      assert {:ok, %{msg_type: 1}} = Ais.parse(payload, 1)

      assert Ais.parse(payload, 1, Ais.all_msg_types(), strict: true) == {:invalid, %{}}
    end

    test "still decodes a correct full-length message" do
      {payload, 0} = AisBits.build([{6, 1}, {162, 0}])

      assert {:ok, %{msg_type: 1}} = Ais.parse(payload, 0, Ais.all_msg_types(), strict: true)
    end
  end

  describe "a correct fill count is still removed" do
    test "type 6 application data keeps exactly its own bits" do
      # DAC 1, FI 1 has no sub-decoder, so application_data is the raw bits after the header.
      {payload, fill} =
        AisBits.build([{6, 6}, {66, 0}, {10, 1}, {6, 1}, {10, 0b1010101010}])

      assert fill > 0
      assert {:ok, attr} = Ais.parse(payload, fill)
      assert bit_size(attr.application_data) == 10
      assert attr.application_data == <<0b1010101010::10>>
    end

    test "a message exactly at its minimum length keeps its correct fill removed" do
      # Type 6 is 88 bits at the least; 15 characters carry it with a fill of 2, which must be
      # removed even though the result equals the minimum.
      {payload, fill} = AisBits.build([{6, 6}, {66, 0}, {10, 1}, {6, 1}])

      assert fill == 2
      assert {:ok, attr} = Ais.parse(payload, fill)
      assert attr.application_data == <<>>
    end

    test "a type 5 and a type 24 part A with their real fill decode as before" do
      {:ok, a} = NMEA.parse("!AIVDM,1,1,,A,H3HOIj0LhuE@tp0000000000000,2*2B")

      assert {:ok, %{msg_type: 24, name: "GLOUTON"}} = Ais.parse(a.payload, a.padding)

      five = "538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kkSQ@m3l`8880"
      assert {:ok, %{msg_type: 5, ship_type: 33}} = Ais.parse(five, 2)
    end
  end

  describe "results that did not depend on the count do not change" do
    test "a type 21 of 271 bits with its correct fill of 5 still has no spare bit" do
      # Types whose minimum is not a whole number of characters (type 21: 272 bits) can never
      # be exactly at it once padded, so the rule does not apply and the count is honoured.
      {payload, fill} = AisBits.build([{6, 21}, {265, 0}])

      assert fill == 5
      assert {:ok, %{msg_type: 21, spare: nil}} = Ais.parse(payload, fill)
    end

    test "a type 21 of the full 272 bits has its spare bit" do
      {payload, 4} = AisBits.build([{6, 21}, {266, 0}])

      assert {:ok, %{msg_type: 21, spare: 0}} = Ais.parse(payload, 4)
    end
  end

  describe "a message that really is too short is still invalid" do
    test "type 1 of 150 bits with no fill" do
      {payload, fill} = AisBits.build([{6, 1}, {144, 0}])

      assert fill == 0
      assert Ais.parse(payload, fill) == {:invalid, %{}}
    end

    test "type 1 of 160 bits with its correct fill of 2" do
      {payload, fill} = AisBits.build([{6, 1}, {154, 0}])

      assert fill == 2
      assert Ais.parse(payload, fill) == {:invalid, %{}}
    end
  end
end
