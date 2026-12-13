defmodule ExAIS.EdgeCasesTest do
  @moduledoc """
  Paths the other tests do not reach: sentences the NMEA parser rejects, the reserved message
  types (28 to 63), and the decoder's last-resort handling of an unexpected failure.
  """
  # capture_log inspects the global log, so this module cannot run concurrently with others.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias ExAIS.Data.Ais
  alias ExAIS.Data.NMEA
  alias ExAIS.Decoder
  alias ExAIS.Test.AisBits

  @valid "!AIVDM,1,1,,A,13aIkM@P00PJ@qPNL=e@0?wJ28JO,0*66"

  describe "NMEA.parse/1 rejects what it cannot read" do
    test "a valid sentence parses" do
      assert {:ok, %{checksum: "66", padding: "0", formatter: "VDM"}} = NMEA.parse(@valid)
    end

    for {name, line} <- [
          {"an unsupported formatter", "!AIVDX,1,1,,A,13aIkM@P00PJ@qPNL=e@0?wJ28JO,0*73"},
          {"an unsupported talker", "!XXVDM,1,1,,A,13aIkM@P00PJ@qPNL=e@0?wJ28JO,0*6E"},
          {"an unrelated sentence",
           "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47"},
          {"text that is not NMEA", "garbage"},
          {"an empty line", ""}
        ] do
      test "#{name}" do
        assert {:error, {:error, %{}}} = NMEA.parse(unquote(line))
      end
    end

    test "a sentence with no checksum is invalid" do
      assert {:error, {:invalid_checksum, %{checksum: nil}}} =
               NMEA.parse("!AIVDM,1,1,,A,13aIkM@P00PJ@qPNL=e@0?wJ28JO,0")
    end

    test "a sentence with a second asterisk is invalid" do
      assert {:error, {:invalid_checksum, %{checksum: nil}}} = NMEA.parse(@valid <> "*77")
    end

    test "a sentence with the wrong checksum is invalid" do
      assert {:error, {:invalid_checksum, %{checksum: "00"}}} =
               NMEA.parse("!AIVDM,1,1,,A,13aIkM@P00PJ@qPNL=e@0?wJ28JO,0*00")
    end
  end

  describe "reserved message types 28 to 63" do
    for type <- [28, 40, 45, 63] do
      test "type #{type} has no fields beyond the type when it is requested" do
        {payload, fill} = AisBits.build([{6, unquote(type)}, {162, 0}])

        assert {:ok, %{msg_type: unquote(type)} = decoded} =
                 Ais.parse(payload, fill, Enum.to_list(1..63))

        assert map_size(decoded) == 1
      end

      test "type #{type} is not decoded by default" do
        {payload, fill} = AisBits.build([{6, unquote(type)}, {162, 0}])

        assert Ais.parse(payload, fill) == {:invalid, %{}}
      end
    end
  end

  describe "ExAIS.Decoder.decode_nmea/3 on an unexpected failure" do
    test "logs the failure and returns the parsed sentence as an error" do
      log =
        capture_log(fn ->
          # A message type list that is not enumerable makes Ais.parse raise.
          assert {:error, %{checksum: "66", payload: "13aIkM@P00PJ@qPNL=e@0?wJ28JO"}} =
                   Decoder.decode_nmea(@valid, :not_a_list)
        end)

      assert log =~ "error decoding NMEA"
    end

    test "a sentence the NMEA parser rejects is returned as an error without logging a failure" do
      log =
        capture_log(fn ->
          assert {:error, {:error, %{}}} = Decoder.decode_nmea("garbage", Ais.all_msg_types())
        end)

      refute log =~ "error decoding NMEA"
    end
  end

  describe "a single fragment of a multi-sentence message" do
    test "a multi-sentence message is reported as incomplete" do
      assert {:error, {:incomplete, %{total: "2", current: "1"}}} =
               Decoder.decode_nmea(
                 "!AIVDM,2,1,1,A,538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kk,0*2A",
                 Ais.all_msg_types()
               )
    end
  end
end
