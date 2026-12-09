defmodule ExAIS.UnitsSentinelsTest do
  @moduledoc """
  Characterisation tests: pin today's units and "not available" handling per message type.

  Payloads are built from the bit layouts in ITU-R M.1371-6. These tests describe what
  ExAIS returns now, including special values that are returned unmapped (for example
  longitude `181.0` or SOG `102.3`). A later change to that contract should show up
  here as a deliberate diff.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Test.AisBits

  # 1/10 000 minute fields (28-bit longitude, 27-bit latitude): 600 000 units per degree
  @lon_unavailable 181 * 600_000
  @lat_unavailable 91 * 600_000
  @lon_max 180 * 600_000
  @lat_max 90 * 600_000

  # 1/10 minute fields (18-bit longitude, 17-bit latitude): 600 units per degree
  @short_lon_unavailable 181 * 600
  @short_lat_unavailable 91 * 600
  @short_lon_max 180 * 600
  @short_lat_max 90 * 600

  defp parse(fields) do
    {payload, fill} = AisBits.build(fields)
    {:ok, attr} = Ais.parse(payload, fill)
    attr
  end

  # Table 46 (types 1-3). Defaults are valid values; override per test.
  defp class_a(type, opts) do
    [
      {6, type},
      {2, 0},
      {30, 366_123_456},
      {4, 0},
      {8, Keyword.get(opts, :rot, 0)},
      {10, Keyword.get(opts, :sog, 0)},
      {1, 0},
      {28, Keyword.get(opts, :lon, 0)},
      {27, Keyword.get(opts, :lat, 0)},
      {12, Keyword.get(opts, :cog, 0)},
      {9, Keyword.get(opts, :heading, 0)},
      {6, Keyword.get(opts, :time_stamp, 0)},
      {2, 0},
      {3, 0},
      {1, 0},
      {19, 0}
    ]
  end

  # Message 18 (Class B position report), 168 bits.
  defp class_b(opts) do
    [
      {6, 18},
      {2, 0},
      {30, 366_123_456},
      {8, 0},
      {10, Keyword.get(opts, :sog, 0)},
      {1, 0},
      {28, Keyword.get(opts, :lon, 0)},
      {27, Keyword.get(opts, :lat, 0)},
      {12, Keyword.get(opts, :cog, 0)},
      {9, Keyword.get(opts, :heading, 0)},
      {6, Keyword.get(opts, :time_stamp, 0)},
      {2, 0},
      {1, 0},
      {1, 0},
      {1, 0},
      {1, 0},
      {1, 0},
      {1, 0},
      {1, 0},
      {1, 0},
      {19, 0}
    ]
  end

  # Message 19 (extended Class B position report), 312 bits.
  defp class_b_extended(opts) do
    [
      {6, 19},
      {2, 0},
      {30, 366_123_456},
      {8, 0},
      {10, Keyword.get(opts, :sog, 0)},
      {1, 0},
      {28, Keyword.get(opts, :lon, 0)},
      {27, Keyword.get(opts, :lat, 0)},
      {12, Keyword.get(opts, :cog, 0)},
      {9, Keyword.get(opts, :heading, 0)},
      {6, Keyword.get(opts, :time_stamp, 0)},
      {4, 0},
      {120, 0},
      {8, 0},
      {9, 0},
      {9, 0},
      {6, 0},
      {6, 0},
      {4, 0},
      {1, 0},
      {1, 0},
      {1, 0},
      {4, 0}
    ]
  end

  # Table 49 (types 4 and 11), 168 bits.
  defp utc_report(type, opts) do
    [
      {6, type},
      {2, 0},
      {30, 3_669_702},
      {14, Keyword.get(opts, :year, 2026)},
      {4, Keyword.get(opts, :month, 12)},
      {5, Keyword.get(opts, :day, 8)},
      {5, Keyword.get(opts, :hour, 10)},
      {6, Keyword.get(opts, :minute, 20)},
      {6, Keyword.get(opts, :second, 30)},
      {1, 0},
      {28, Keyword.get(opts, :lon, 0)},
      {27, Keyword.get(opts, :lat, 0)},
      {4, 1},
      {1, 0},
      {9, 0},
      {1, 0},
      {19, 0}
    ]
  end

  # Table 57 (type 9, SAR aircraft), 168 bits.
  defp sar_aircraft(opts) do
    [
      {6, 9},
      {2, 0},
      {30, 111_232_506},
      {12, Keyword.get(opts, :altitude, 0)},
      {10, Keyword.get(opts, :sog, 0)},
      {1, 0},
      {28, Keyword.get(opts, :lon, 0)},
      {27, Keyword.get(opts, :lat, 0)},
      {12, Keyword.get(opts, :cog, 0)},
      {6, Keyword.get(opts, :time_stamp, 0)},
      {1, 0},
      {7, 0},
      {1, 0},
      {3, 0},
      {1, 0},
      {1, 0},
      {1, 0},
      {19, 0}
    ]
  end

  # Table 72 (type 21, AtoN report), 272 bits.
  defp aton(opts) do
    [
      {6, 21},
      {2, 0},
      {30, 993_672_001},
      {5, 1},
      {120, 0},
      {1, 0},
      {28, Keyword.get(opts, :lon, 0)},
      {27, Keyword.get(opts, :lat, 0)},
      {9, 0},
      {9, 0},
      {6, 0},
      {6, 0},
      {4, 0},
      {6, Keyword.get(opts, :time_stamp, 0)},
      {1, 0},
      {8, 0},
      {1, 0},
      {1, 0},
      {1, 0},
      {1, 0}
    ]
  end

  # Table 83 (type 27, satellite broadcast), 96 bits.
  defp satellite(opts) do
    [
      {6, 27},
      {2, 3},
      {30, 366_123_456},
      {1, 0},
      {1, 0},
      {4, 0},
      {18, Keyword.get(opts, :lon, 0)},
      {17, Keyword.get(opts, :lat, 0)},
      {6, Keyword.get(opts, :sog, 0)},
      {9, Keyword.get(opts, :cog, 0)},
      {1, 0},
      {1, 0}
    ]
  end

  # Message 17 (DGNSS broadcast) with no correction data, 80 bits.
  defp dgnss(opts) do
    [
      {6, 17},
      {2, 0},
      {30, 3_669_702},
      {2, 0},
      {18, Keyword.get(opts, :lon, 0)},
      {17, Keyword.get(opts, :lat, 0)},
      {5, 0}
    ]
  end

  describe "types 1-3: 1/10 knot SOG, 1/10 degree COG" do
    for type <- [1, 2, 3] do
      test "type #{type} position, special values and boundaries" do
        type = unquote(type)

        unavailable = parse(class_a(type, lon: @lon_unavailable, lat: @lat_unavailable))
        # "not available" is returned unmapped as 181.0 / 91.0
        assert unavailable.longitude == 181.0
        assert unavailable.latitude == 91.0

        east_north = parse(class_a(type, lon: @lon_max, lat: @lat_max))
        assert {east_north.longitude, east_north.latitude} == {180.0, 90.0}

        west_south = parse(class_a(type, lon: -@lon_max, lat: -@lat_max))
        assert {west_south.longitude, west_south.latitude} == {-180.0, -90.0}
      end
    end

    test "SOG is divided by 10 and the special values are returned unmapped" do
      assert parse(class_a(1, sog: 123)).sog == 12.3
      assert parse(class_a(1, sog: 1022)).sog == 102.2
      # 1023 = not available
      assert parse(class_a(1, sog: 1023)).sog == 102.3
    end

    test "COG is divided by 10 and 3600 (not available) is returned unmapped" do
      assert parse(class_a(1, cog: 905)).cog == 90.5
      assert parse(class_a(1, cog: 3599)).cog == 359.9
      assert parse(class_a(1, cog: 3600)).cog == 360.0
    end

    test "true heading is raw degrees and 511 (not available) is returned unmapped" do
      assert parse(class_a(1, heading: 359)).true_heading == 359
      assert parse(class_a(1, heading: 511)).true_heading == 511
    end

    test "rate of turn is the raw signed value; -128 (no information) is returned unmapped" do
      assert parse(class_a(1, rot: 126)).rot == 126
      assert parse(class_a(1, rot: -126)).rot == -126
      assert parse(class_a(1, rot: -128)).rot == -128
    end

    test "time stamp is the raw second, 60-63 are returned unmapped" do
      assert parse(class_a(1, time_stamp: 59)).time_stamp == 59
      assert parse(class_a(1, time_stamp: 60)).time_stamp == 60
      assert parse(class_a(1, time_stamp: 63)).time_stamp == 63
    end
  end

  describe "types 4 and 11: UTC fields and position" do
    for type <- [4, 11] do
      test "type #{type} position, special values and boundaries" do
        type = unquote(type)

        unavailable = parse(utc_report(type, lon: @lon_unavailable, lat: @lat_unavailable))
        assert {unavailable.longitude, unavailable.latitude} == {181.0, 91.0}

        east_north = parse(utc_report(type, lon: @lon_max, lat: @lat_max))
        assert {east_north.longitude, east_north.latitude} == {180.0, 90.0}

        west_south = parse(utc_report(type, lon: -@lon_max, lat: -@lat_max))
        assert {west_south.longitude, west_south.latitude} == {-180.0, -90.0}
      end

      test "type #{type} UTC fields are raw and the 'not available' values are unmapped" do
        attr =
          parse(
            utc_report(unquote(type), year: 0, month: 0, day: 0, hour: 24, minute: 60, second: 60)
          )

        # Table 49: 0 / 0 / 0 / 24 / 60 / 60 = not available
        assert {attr.utc_year, attr.utc_month, attr.utc_day} == {0, 0, 0}
        assert {attr.utc_hour, attr.utc_minute, attr.utc_second} == {24, 60, 60}
      end
    end
  end

  describe "type 9: whole-knot SOG, 1/10 degree COG, altitude in metres" do
    test "position, special values and boundaries" do
      unavailable = parse(sar_aircraft(lon: @lon_unavailable, lat: @lat_unavailable))
      assert {unavailable.longitude, unavailable.latitude} == {181.0, 91.0}

      east_north = parse(sar_aircraft(lon: @lon_max, lat: @lat_max))
      assert {east_north.longitude, east_north.latitude} == {180.0, 90.0}

      west_south = parse(sar_aircraft(lon: -@lon_max, lat: -@lat_max))
      assert {west_south.longitude, west_south.latitude} == {-180.0, -90.0}
    end

    test "SOG is whole knots (not divided by 10); 1023 is returned unmapped" do
      assert parse(sar_aircraft(sog: 123)).sog == 123
      assert parse(sar_aircraft(sog: 1022)).sog == 1022
      assert parse(sar_aircraft(sog: 1023)).sog == 1023
    end

    test "COG is divided by 10 and 3600 (not available) is returned unmapped" do
      assert parse(sar_aircraft(cog: 3599)).cog == 359.9
      assert parse(sar_aircraft(cog: 3600)).cog == 360.0
    end

    test "time stamp is the raw second; 60 (not available) is returned unmapped" do
      assert parse(sar_aircraft(time_stamp: 59)).time_stamp == 59
      assert parse(sar_aircraft(time_stamp: 60)).time_stamp == 60
    end

    test "altitude is raw metres; 4095 (not available) is returned unmapped" do
      assert parse(sar_aircraft(altitude: 4094)).altitude == 4094
      assert parse(sar_aircraft(altitude: 4095)).altitude == 4095
    end
  end

  describe "types 18 and 19: same units as types 1-3" do
    test "type 18 position, SOG, COG and heading" do
      unavailable = parse(class_b(lon: @lon_unavailable, lat: @lat_unavailable))
      assert {unavailable.longitude, unavailable.latitude} == {181.0, 91.0}

      east_north = parse(class_b(lon: @lon_max, lat: @lat_max))
      assert {east_north.longitude, east_north.latitude} == {180.0, 90.0}

      west_south = parse(class_b(lon: -@lon_max, lat: -@lat_max))
      assert {west_south.longitude, west_south.latitude} == {-180.0, -90.0}

      attr = parse(class_b(sog: 1023, cog: 3600, heading: 511, time_stamp: 60))
      assert {attr.sog, attr.cog, attr.true_heading, attr.time_stamp} == {102.3, 360.0, 511, 60}
    end

    test "type 19 position, SOG, COG and heading" do
      unavailable = parse(class_b_extended(lon: @lon_unavailable, lat: @lat_unavailable))
      assert {unavailable.longitude, unavailable.latitude} == {181.0, 91.0}

      boundary = parse(class_b_extended(lon: -@lon_max, lat: @lat_max))
      assert {boundary.longitude, boundary.latitude} == {-180.0, 90.0}

      attr = parse(class_b_extended(sog: 1023, cog: 3600, heading: 511, time_stamp: 60))
      assert {attr.sog, attr.cog, attr.true_heading, attr.time_stamp} == {102.3, 360.0, 511, 60}
    end
  end

  describe "type 21: AtoN position" do
    test "special values and boundaries" do
      unavailable = parse(aton(lon: @lon_unavailable, lat: @lat_unavailable))
      assert {unavailable.longitude, unavailable.latitude} == {181.0, 91.0}

      boundary = parse(aton(lon: @lon_max, lat: -@lat_max))
      assert {boundary.longitude, boundary.latitude} == {180.0, -90.0}

      assert parse(aton(time_stamp: 60)).time_stamp == 60
    end
  end

  describe "types 17 and 27: 1/10 minute positions" do
    test "type 17 special values and boundaries" do
      unavailable = parse(dgnss(lon: @short_lon_unavailable, lat: @short_lat_unavailable))
      assert {unavailable.longitude, unavailable.latitude} == {181.0, 91.0}

      boundary = parse(dgnss(lon: -@short_lon_max, lat: @short_lat_max))
      assert {boundary.longitude, boundary.latitude} == {-180.0, 90.0}
    end

    test "type 27 special values and boundaries" do
      unavailable = parse(satellite(lon: @short_lon_unavailable, lat: @short_lat_unavailable))
      assert {unavailable.longitude, unavailable.latitude} == {181.0, 91.0}

      boundary = parse(satellite(lon: -@short_lon_max, lat: -@short_lat_max))
      assert {boundary.longitude, boundary.latitude} == {-180.0, -90.0}
    end

    test "type 27 SOG is whole knots and COG whole degrees; 63 and 511 are returned unmapped" do
      attr = parse(satellite(sog: 62, cog: 359))
      assert {attr.sog, attr.cog} == {62, 359}

      unavailable = parse(satellite(sog: 63, cog: 511))
      assert {unavailable.sog, unavailable.cog} == {63, 511}
    end
  end
end
