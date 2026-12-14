defmodule ExAIS.WeatherPositionTest do
  @moduledoc """
  The DAC 1 FI 31 weather report keeps its position in 1/1000 of a minute (IMO SN.1/Circ.289),
  ten times finer than the 1/10 000 minute of the position reports. The vector is the one in
  pyais's `test_decode_8.py`, a station off Stockholm.
  """
  use ExUnit.Case, async: true

  import Bitwise

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder
  alias ExAIS.Test.AisBits

  @all Ais.all_msg_types()
  @payload "8@2R5Ph0GhRbUqe?n>KS?wvlFR06EuOwiOl?wnSwe7wvlOwwsAwwnSGmwvwt"

  defp decode(payload, fill) do
    body = "AIVDM,1,1,,A,#{payload},#{fill}"
    sum = body |> :binary.bin_to_list() |> Enum.reduce(0, &bxor/2)

    line =
      "\\c:1700000000*00\\!#{body}*#{sum |> Integer.to_string(16) |> String.pad_leading(2, "0")}"

    {[message], _, _} =
      Decoder.decode_messages([line], %{groups: %{}, latest: DateTime.from_unix!(0)}, @all)

    message
  end

  test "the position of pyais's own FI 31 vector is in Stockholm, not the Gulf of Guinea" do
    message = decode(@payload, 0)

    assert message.dac == 1 and message.fi == 31
    assert_in_delta message.latitude, 59.66375, 1.0e-6
    assert_in_delta message.longitude, 18.931983, 1.0e-6
  end

  test "the edges of both fields, built from the layout" do
    # header (type 8, repeat, mmsi, spare, dac 1, fi 31), then lon 25 bits, lat 24 bits, and the
    # rest of the 360 bit message (255 bits) zero
    build = fn lon, lat ->
      {payload, fill} =
        AisBits.build([
          {6, 8},
          {2, 0},
          {30, 1},
          {2, 0},
          {10, 1},
          {6, 31},
          {25, lon},
          {24, lat},
          {255, 0}
        ])

      decode(payload, fill)
    end

    # 180 degrees is 10 800 000 thousandths of a minute: not available is 181 degrees, 10 860 000
    assert build.(10_800_000, 5_400_000) |> Map.take([:longitude, :latitude]) ==
             %{longitude: 180.0, latitude: 90.0}

    assert build.(-10_800_000, -5_400_000) |> Map.take([:longitude, :latitude]) ==
             %{longitude: -180.0, latitude: -90.0}

    assert build.(60_000, 60_000) |> Map.take([:longitude, :latitude]) ==
             %{longitude: 1.0, latitude: 1.0}

    assert build.(0, 0) |> Map.take([:longitude, :latitude]) == %{longitude: 0.0, latitude: 0.0}
  end
end
