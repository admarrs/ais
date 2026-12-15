defmodule ExAIS.Data.Ais do
  @moduledoc """
  Handle decoding of the AIS Payload to a convenient `Map`.

  ## Units and special values

  Values are returned as decoded, with these units. "Not available" values defined by
  ITU-R M.1371-6 are **not** mapped: they are returned as the number they encode (for
  example longitude `181.0`, or SOG `102.3` for the raw value 1023). Check for them
  explicitly.

  | Field | Types | Unit and returned value | Not available |
  |---|---|---|---|
  | `longitude` / `latitude` | 1-4, 9, 11, 18, 19, 21 | degrees (1/10 000 min field) | `181.0` / `91.0` |
  | `longitude` / `latitude` | 17, 27 | degrees (1/10 min field) | `181.0` / `91.0` |
  | `sog` | 1-3, 18, 19 | knots, 1/10 steps | raw 1023, returned as `102.3` |
  | `sog` | 9 | whole knots (not divided) | `1023` |
  | `sog` | 27 | whole knots (not divided) | `63` |
  | `cog` | 1-3, 9, 18, 19 | degrees, 1/10 steps | raw 3600, returned as `360.0` |
  | `cog` | 27 | whole degrees (not divided) | `511` |
  | `true_heading` | 1-3, 18, 19 | whole degrees | `511` |
  | `rot` | 1-3 | raw signed ROT (not converted to degrees per minute) | `-128` |
  | `rate_of_turn` | 1-3 | degrees per minute, positive to starboard, `sign(rot) * (rot / 4.733)^2` | `nil` for `-128`; `nil` for `127` and `-127` (turning faster than 10 degrees per minute, direction in `rot`) |
  | `altitude` | 9 | metres | `4095` |
  | `time_stamp` | 1-3, 9, 18, 19, 21 | UTC second | `60` (61-63 are position-system states) |
  | `utc_year`, `utc_month`, `utc_day` | 4, 11 | calendar fields | `0` |
  | `utc_hour`, `utc_minute`, `utc_second` | 4, 11 | calendar fields | `24`, `60`, `60` |

  Types 22 and 23 use 1/10 minute coordinates and are documented separately.
  ## Source ID

  Every message carries the sender's MMSI (the "Source ID" in ITU-R M.1371), exposed
  as the string `:mmsi`. Types 20 and 22 historically exposed it only as the integer
  `:id`. `:id` is kept for those two types as a deprecated alias of `:mmsi` and may
  be removed in a future release. Prefer `:mmsi`.
  """

  require Logger
  import Bitwise, only: [<<<: 2]

  alias ExAIS.Data.Decoders
  alias ExAIS.Data.SixBit, as: SixBit

  # Types 22/23 coordinates are in 1/10 minute. The "not available" values are
  # 181 degrees (longitude) and 91 degrees (latitude) in those units:
  # 181 * 60 * 10 and 91 * 60 * 10 (the short form shared with type 17).
  @coordinate_tenths_per_degree 600
  @lon_unavailable 108_600
  @lat_unavailable 54_600

  # See https://www.itu.int/dms_pubrec/itu-r/rec/m/R-REC-M.1371-1-200108-S!!PDF-E.pdf
  # for packet formats

  @all_msg_types [
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    11,
    12,
    13,
    14,
    15,
    16,
    17,
    18,
    19,
    20,
    21,
    22,
    23,
    24,
    25,
    26,
    27
  ]
  @doc "The message types decoded by default."
  def all_msg_types, do: @all_msg_types

  @doc """
  Parse an AIS payload.
  Takes a `bitstring()` payload and `non_neg_integer()` padding and return `{:ok, Map}` when decoding succeede, or `{:invalid, %{}}`.

  `parse` does not raise for a payload it cannot decode (an empty payload, or one too short
  for its message layout); it returns `{:invalid, %{}}`.

  ## Options

    * `:strict` - when `true`, additionally return `{:invalid, %{}}` for a payload with
      characters outside the six-bit armour alphabet (`0`..`W`, `` ` ``..`w`, IEC 61162-1), for a
      payload shorter than the minimum length of its message type (ITU-R M.1371-6 Annex 8) and
      for a payload that matches no message layout. By default (`false`) such payloads are
      decoded as far as possible: an unmatched layout returns `{:ok, %{msg_type: type}}` and
      unexpected characters are converted regardless. The default is kept for compatibility.
      Strict mode also always honours the sentence's fill-bit count; by default the count is
      ignored for a payload that is exactly the minimum length of its type, where it cannot
      be right.

    * `:text_padding` - what `@` means in the fixed-width text fields (ship and aid names, call
      signs and destinations). `@` is the six-bit padding character and ITU-R M.1371-6
      Annex 8 puts unused characters at the end of the string. With `:join` (the default) every
      `@` is removed and the pieces are joined, so `HAN KANG NO3@@@@@@B-` becomes
      `HAN KANG NO3B-`. With `:end` the string ends at the first `@` after its text, so it
      becomes `HAN KANG NO3`; padding on the left (`@@K780A`) is still skipped. The type 21 name
      extension follows the same rule. The free text of types 12 and 14 and the type 24 vendor
      id (which ends in a binary model and serial number) are not padding and are never affected.
      Any other value raises `ArgumentError`.
  """
  @spec parse(binary() | charlist(), non_neg_integer() | binary(), [non_neg_integer()], keyword()) ::
          {:invalid, %{}} | {:ok, any()}
  def parse(payload, padding, msg_types \\ @all_msg_types, opts \\ []) do
    strict? = Keyword.get(opts, :strict, false) == true
    text_padding = text_padding!(Keyword.get(opts, :text_padding, :join))

    with true <- not strict? or armoured?(payload),
         <<msg_type::6, tail::bitstring>> <-
           payload |> SixBit.decode() |> strip_fill_bits(padding, strict?),
         true <- msg_type in msg_types,
         true <- not strict? or long_enough?(msg_type, bit_size(tail) + 6),
         {:ok, attributes} <-
           SixBit.with_text_padding(text_padding, fn ->
             parse_attributes(msg_type, tail, payload, strict?)
           end) do
      {:ok, Map.merge(%{msg_type: msg_type}, stringify_mmsi(attributes))}
    else
      _ -> {:invalid, %{}}
    end
  end

  @doc """
  Returns `mode` if it is a valid `:text_padding` option (`:join` or `:end`), and raises
  `ArgumentError` otherwise.
  """
  @spec text_padding!(term()) :: :join | :end
  def text_padding!(mode) when mode in [:join, :end], do: mode

  def text_padding!(mode) do
    raise ArgumentError, "unknown :text_padding #{inspect(mode)}, expected :join or :end"
  end

  # The shortest message each type can be, in bits, from ITU-R M.1371-6 Annex 8: the "Number of
  # bits" row, or for variable length messages the fixed fields (types 6 and 8 include the 16 bit
  # application identifier, type 26 the communication state). A longer payload is not an error,
  # the extra bits are ignored.
  @minimum_bits %{
    1 => 168,
    2 => 168,
    3 => 168,
    4 => 168,
    5 => 424,
    6 => 88,
    7 => 72,
    8 => 56,
    9 => 168,
    10 => 72,
    11 => 168,
    12 => 72,
    13 => 72,
    14 => 40,
    15 => 88,
    16 => 96,
    17 => 80,
    18 => 168,
    19 => 312,
    20 => 72,
    21 => 272,
    22 => 168,
    23 => 160,
    24 => 160,
    25 => 40,
    26 => 60,
    27 => 96
  }

  defp long_enough?(msg_type, bits), do: bits >= Map.get(@minimum_bits, msg_type, 0)

  # Convert MMSIs to strings
  defp stringify_mmsi(%{mmsi: mmsi} = attributes),
    do: %{attributes | mmsi: Integer.to_string(mmsi)}

  defp stringify_mmsi(attributes), do: attributes

  # A payload that does not fit any layout is invalid, never an exception: a clause that
  # cannot match raises MatchError (the layout is longer than the payload) or, where a type
  # is handled by a helper, FunctionClauseError.
  defp parse_attributes(msg_type, tail, orig_payload, strict?) do
    attributes = parse_message(msg_type, tail)

    # No layout matched. By default that is an empty success, kept for compatibility; strict
    # mode reports it, because it covers both truncated and unsupported payloads.
    if strict? and attributes == %{}, do: :error, else: {:ok, attributes}
  rescue
    e in [MatchError, FunctionClauseError] ->
      Logger.debug(
        "Error decoding message type #{msg_type} '#{orig_payload}' #{inspect(IO.iodata_length(orig_payload))}: " <>
          Exception.message(e) <> Exception.format_stacktrace(nil)
      )

      :error
  end

  # The six-bit armour alphabet of IEC 61162-1 is `0`..`W` and `` ` ``..`w`.
  defp armoured?(payload) when is_binary(payload), do: armoured_binary?(payload)
  defp armoured?(payload) when is_list(payload), do: Enum.all?(payload, &armour_char?/1)
  defp armoured?(_payload), do: false

  defp armoured_binary?(<<char, rest::binary>>) when char in 48..87 or char in 96..119,
    do: armoured_binary?(rest)

  defp armoured_binary?(<<>>), do: true
  defp armoured_binary?(_), do: false

  defp armour_char?(char), do: char in 48..87 or char in 96..119

  # The last field of an NMEA sentence says how many fill bits (0-5) were added
  # to pad the payload to a whole number of 6-bit characters. They are not part
  # of the AIS message and must be removed before decoding.
  #
  # By default the count is ignored for a payload that is exactly the minimum length
  # of its type: a whole-character message of that size has no room for padding, and
  # some receivers report a non-zero count on one anyway. Strict mode always honours
  # the count, because a message a few bits short of its minimum with a correct count
  # looks the same, and strict mode exists to reject those.
  defp strip_fill_bits(bits, padding, strict?) do
    fill = fill_bit_count(padding)
    keep = bit_size(bits) - fill

    if fill > 0 and keep >= 6 and (strict? or not exactly_minimum?(bits)) do
      <<kept::bitstring-size(^keep), _fill::bitstring>> = bits
      kept
    else
      bits
    end
  end

  defp exactly_minimum?(<<msg_type::6, _::bitstring>> = bits),
    do: bit_size(bits) == Map.get(@minimum_bits, msg_type, -1)

  defp fill_bit_count(padding) when is_integer(padding) and padding in 0..5, do: padding

  defp fill_bit_count(padding) when is_binary(padding) do
    case Integer.parse(padding) do
      {n, ""} when n in 0..5 -> n
      _ -> 0
    end
  end

  defp fill_bit_count(_), do: 0

  # Takes up to `count` 1-bit flags from the front of `bits`, using nil for any
  # flag missing because the transmitter sent a shortened message.
  defp take_flags(bits, count), do: take_flags(bits, count, [])

  defp take_flags(bits, 0, acc), do: {Enum.reverse(acc), bits}

  defp take_flags(<<flag::1, rest::bitstring>>, count, acc),
    do: take_flags(rest, count - 1, [flag | acc])

  defp take_flags(<<>>, count, acc), do: take_flags(<<>>, count - 1, [nil | acc])

  # ROT_AIS = 4.733 * sqrt(ROT_sensor) degrees per minute (ITU-R M.1371-6 Table 46), so the
  # sensor rate is (ROT_AIS / 4.733)^2, positive to starboard. 127 and -127 mean turning
  # faster than 5 degrees per 30 seconds with no rate, and -128 means no information.
  defp rate_of_turn_degrees(raw) when raw in [-128, -127, 127], do: nil
  defp rate_of_turn_degrees(raw) when raw < 0, do: -((raw / 4.733) ** 2)
  defp rate_of_turn_degrees(raw), do: (raw / 4.733) ** 2

  defguard valid_type_5(msg_type, payload) when msg_type == 5 and bit_size(payload) >= 418

  # Class A AIS Position Report (Messages 1, 2, and 3)
  # https://www.navcen.uscg.gov/?pageName=AISMessagesA
  # !AIVDM,1,1,,B,13IbQQ000100lq`LD7J6Vi<n88AM,0*52  ID 1
  # !AIVDM,1,1,,B,39NSDjP02201T0HLBJDBv2GD02s1,0*14  ID 3
  defp parse_message(msg_type, payload)
       when msg_type == 1 or msg_type == 2 or msg_type == 3 do
    <<repeat_indicator::2, mmsi::30, navigational_status::4, rate_of_turn::integer-signed-size(8),
      sog::integer-unsigned-size(10), position_accuracy::1, longitude::integer-signed-size(28),
      latitude::integer-signed-size(27), cog::12, true_heading::9, time_stamp::6,
      special_maneuvre_indicator::2, spare::3, raim_flag::1, communication_state::19,
      _::bitstring>> = payload

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      nav_status: navigational_status,
      rot: rate_of_turn,
      rate_of_turn: rate_of_turn_degrees(rate_of_turn),
      sog: sog / 10.0,
      position_accuracy: position_accuracy,
      longitude: longitude / 600_000.0,
      latitude: latitude / 600_000.0,
      cog: cog / 10.0,
      true_heading: true_heading,
      time_stamp: time_stamp,
      special_maneuvre_indicator: special_maneuvre_indicator,
      spare: spare,
      raim_flag: raim_flag,
      communication_state: communication_state
    }
  end

  # AIS Base Station Report (Message 4) And Coordinated Universal Time And Date Response (Message 11)
  # https://www.navcen.uscg.gov/?pageName=AIS_Base_Station_Report
  # !AIVDM,1,1,,A,402;bFQv@kkLc00Dl4LE52100@J6,0*58  ID 4
  defp parse_message(msg_type, payload) when msg_type == 4 or msg_type == 11 do
    <<repeat_indicator::2, user_id::30, utc_year::14, utc_month::4, utc_day::5, utc_hour::5,
      utc_minute::6, utc_second::6, position_accuracy::1, longitude::integer-signed-size(28),
      latitude::integer-signed-size(27), type_of_electronic_position_fixing_device::4,
      transmission_control_for_long_range_broadcast_message::1, spare::9, raim_flag::1,
      communication_state::19, _::bitstring>> = payload

    %{
      repeat_indicator: repeat_indicator,
      mmsi: user_id,
      utc_year: utc_year,
      utc_month: utc_month,
      utc_day: utc_day,
      utc_hour: utc_hour,
      utc_minute: utc_minute,
      utc_second: utc_second,
      position_accuracy: position_accuracy,
      longitude: longitude / 600_000.0,
      latitude: latitude / 600_000.0,
      type_of_electronic_position_fixing_device: type_of_electronic_position_fixing_device,
      transmission_control_for_long_range_broadcast_message:
        transmission_control_for_long_range_broadcast_message,
      spare: spare,
      raim_flag: raim_flag,
      communication_state: communication_state
    }
  end

  # AIS Class A Ship Static And Voyage Related Data (Message 5)
  # https://www.navcen.uscg.gov/?pageName=AISMessagesAStatic
  # !AIVDM,2,1,9,B,53qH`N0286j=<p8b220ti`62222222222222221?9p;554oF0;B3k51CPEH8,0*58
  # !AIVDM,2,2,9,B,88888888880,2*2E
  defp parse_message(msg_type, payload) when valid_type_5(msg_type, payload) do
    <<repeat_indicator::2, mmsi::30, ais_version_indicator::2, imo_number::30, call_sign::42,
      name::120, ship_type::8, dimension_to_bow::9, dimension_to_stern::9, dimension_to_port::6,
      dimension_to_starboard::6, position_fix_type::4, eta_month::4, eta_day::5, eta_hour::5,
      eta_minute::6, draught::8, destination::120, dte::1, spare::1, _::bitstring>> = payload

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      ais_version_indicator: ais_version_indicator,
      imo_number: imo_number,
      call_sign: String.trim(SixBit.get_string(call_sign, 42)),
      name: String.trim(SixBit.get_string(name, 120)),
      ship_type: ship_type,
      dimension_to_bow: dimension_to_bow,
      dimension_to_stern: dimension_to_stern,
      dimension_to_port: dimension_to_port,
      dimension_to_starboard: dimension_to_starboard,
      position_fix_type: position_fix_type,
      eta: %{
        month: eta_month,
        day: eta_day,
        hour: eta_hour,
        minute: eta_minute
      },
      draught: draught / 10.0,
      destination: String.trim(SixBit.get_string(destination, 120)),
      dte: dte,
      spare: spare
    }
  end

  # AIS Binary Addressed Message (Message 6)
  # https://www.navcen.uscg.gov/?pageName=AISMessage6
  # !AIVDM,1,1,,A,6>jCKIkfJjOt>db;q700@20,2*16
  defp parse_message(msg_type, payload) when msg_type == 6 do
    <<repeat_indicator::2, mmsi::30, sequence_number::2, destination_id::30, retransmit_flag::1,
      spare::1, dac::10, fi::6, data::bitstring>> = payload

    application_data_map = Decoders.Type6.decode(dac, fi, data)

    %{
      application_data: data,
      application_identifier: "#{dac}#{fi}",
      dac: dac,
      destination_id: destination_id,
      fi: fi,
      mmsi: mmsi,
      repeat_indicator: repeat_indicator,
      retransmit_flag: retransmit_flag,
      sequence_number: sequence_number,
      spare: spare
    }
    |> Map.merge(application_data_map)
  end

  # AIS Binary Acknowledgment Message (Message 7)
  # https://gpsd.gitlab.io/gpsd/AIVDM.html#_type_7_binary_acknowledge
  # !AIVDM,1,1,,A,777QkG00RW38,0*62
  # 4 destinations
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare::2, id_1::30, seq_1::2, id_2::30, seq_2::2,
           id_3::30, seq_3::2, id_4::30, seq_4::2, _::bitstring>>
       )
       when msg_type == 7 or msg_type == 13 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare: spare,
      id_1: id_1,
      seq_1: seq_1,
      id_2: id_2,
      seq_2: seq_2,
      id_3: id_3,
      seq_3: seq_3,
      id_4: id_4,
      seq_4: seq_4
    }
  end

  # 3 destinations
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare::2, id_1::30, seq_1::2, id_2::30, seq_2::2,
           id_3::30, seq_3::2, _::bitstring>>
       )
       when msg_type == 7 or msg_type == 13 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare: spare,
      id_1: id_1,
      seq_1: seq_1,
      id_2: id_2,
      seq_2: seq_2,
      id_3: id_3,
      seq_3: seq_3
    }
  end

  # 2 destinations
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare::2, id_1::30, seq_1::2, id_2::30, seq_2::2,
           _::bitstring>>
       )
       when msg_type == 7 or msg_type == 13 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare: spare,
      id_1: id_1,
      seq_1: seq_1,
      id_2: id_2,
      seq_2: seq_2
    }
  end

  # 1 destination
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare::2, id_1::30, seq_1::2, _::bitstring>>
       )
       when msg_type == 7 or msg_type == 13 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare: spare,
      id_1: id_1,
      seq_1: seq_1
    }
  end

  # AIS Binary Broadcast Message (Message 8)
  # https://www.navcen.uscg.gov/?pageName=AISMessage8
  # !AIVDM,1,1,,A,83HT5APj2P00000001BQJ@2E0000,0*72
  defp parse_message(msg_type, payload) when msg_type == 8 do
    <<repeat_indicator::2, mmsi::30, spare::2, dac::10, fi::6, data::bitstring>> =
      payload

    weather_map =
      if fi == 31 do
        Decoders.WeatherReport.from_binary(data)
        |> Map.from_struct()
      else
        %{}
      end

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare: spare,
      application_identifier: "#{dac}#{fi}",
      dac: dac,
      fi: fi
    }
    |> Map.merge(weather_map)
  end

  # AIS STANDARD SEARCH AND RESCUE AIRCRAFT POSITION REPORT (MESSAGE 9)
  # https://www.navcen.uscg.gov/?pageName=AISMessage9
  # !AIVDM,1,1,,B,91b55vRAirOn<94M097lV@@20<6=,0*5D
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, user_id::30, altitude::12, sog::10, position_accuracy::1,
           longitude::integer-signed-size(28), latitude::integer-signed-size(27), cog::12,
           time_stamp::6, altitude_sensor::1, spare1::7, dte::1, spare2::3, assigned_mode_flag::1,
           raim_flag::1, communication_state_selector_flag::1, communication_state::19>>
       )
       when msg_type == 9 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: user_id,
      altitude: altitude,
      sog: sog,
      position_accuracy: position_accuracy,
      longitude: longitude / 600_000.0,
      latitude: latitude / 600_000.0,
      cog: cog / 10,
      time_stamp: time_stamp,
      altitude_sensor: altitude_sensor,
      spare1: spare1,
      dte: dte,
      spare2: spare2,
      assigned_mode_flag: assigned_mode_flag,
      raim_flag: raim_flag,
      communication_state_selector_flag: communication_state_selector_flag,
      communication_state: communication_state
    }
  end

  # AIS COORDINATED UNIVERSAL TIME AND DATE INQUIRY (MESSAGE 10)
  # https://www.navcen.uscg.gov/?pageName=AIS_Base_Station_Report
  # !AIVDM,1,1,,A,:81:Jf1D02J0,0*0E
  defp parse_message(msg_type, payload) when msg_type == 10 do
    <<repeat_indicator::2, mmsi::30, spare1::2, destination_id::30, spare2::2>> = payload

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare1: spare1,
      destination_id: destination_id,
      spare2: spare2
    }
  end

  # AIS ADDRESSED SAFETY RELATED MESSAGE (MESSAGE 12)
  # https://www.navcen.uscg.gov/?pageName=AISMessage12
  # !AIVDM,1,1,,A,<42Lati0W:Ov=C7P6B?=Pjoihhjhqq0,2*2B
  defp parse_message(msg_type, payload) when msg_type == 12 do
    <<repeat_indicator::2, mmsi::30, sequence_number::2, destination_id::30, retransmit_flag::1,
      spare::1, safety_related_text::bitstring>> = payload

    safety_text_size = Kernel.floor(bit_size(safety_related_text) / 6) * 6
    <<safety_text::size(^safety_text_size), _::bitstring>> = safety_related_text

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      sequence_number: sequence_number,
      destination_id: destination_id,
      retransmit_flag: retransmit_flag,
      spare: spare,
      safety_related_text: SixBit.get_string(safety_text, safety_text_size, :join)
    }
  end

  # AIS SAFETY RELATED BROADCAST MESSAGE (MESSAGE 14)
  # https://www.navcen.uscg.gov/?pageName=AISMessage14
  # !AIVDM,1,1,,A,>5?Per18=HB1U:1@E=B0m<L,2*51
  defp parse_message(msg_type, payload) when msg_type == 14 do
    <<repeat_indicator::2, mmsi::30, spare::2, safety_related_text::bitstring>> = payload

    safety_text_size = Kernel.floor(bit_size(safety_related_text) / 6) * 6
    <<safety_text::size(^safety_text_size), _::bitstring>> = safety_related_text

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare: spare,
      text: SixBit.get_string(safety_text, safety_text_size, :join)
    }
  end

  # Interrogation (Message 15)
  # https://www.navcen.uscg.gov/pdf/AIS/ITU_R_M_1371_5_3_13_Message_15.pdf
  #
  # Also has spurious datas at the end
  # The first station is interrogated two (2) messages, and the second station is interrogated one(1)
  # message: All parameters should be defined same as
  # The  first  station  and  the  second  station  are  interrogated  one  (1)  message  each:
  # The  parameters  destination  ID1,  message  ID1.1,  slot  offset  1.1,  destination  ID2,
  # message ID2.1, and slot offset 2.1 should be defined.
  # The parameters message ID1.2 and slot offset 1.2 should be set to zero (0)
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare1::2, destination_id_1::30, msg_type_1::6,
           slot_offset_1::12, spare2::2, msg_type_1_2::6, slot_offset_1_2::12, spare3::2,
           destination_id_2::30, msg_type_2::6, slot_offset_2::12, spare4::2, _::bitstring>>
       )
       when msg_type == 15 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare1: spare1,
      destination_id_1: destination_id_1,
      msg_type_1: msg_type_1,
      slot_offset_1: slot_offset_1,
      spare2: spare2,
      msg_type_1_2: msg_type_1_2,
      slot_offset_1_2: slot_offset_1_2,
      spare3: spare3,
      destination_id_2: destination_id_2,
      msg_type_2: msg_type_2,
      slot_offset_2: slot_offset_2,
      spare4: spare4
    }
  end

  # One  (1)  station  is  interrogated  two  (2)  messages:  The  parameters  destination  ID1,
  # message  ID1.1,  slot  offset  1.1,  message  ID1.2, and  slot  offset  1.2  should  be
  # defined. The parameters destination ID2, message ID2.1, and slot offset 2.1 should be omitted.
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare1::2, destination_id_1::30, msg_type_1::6,
           slot_offset_1::12, spare2::2, msg_type_1_2::6, slot_offset_1_2::12, _::bitstring>>
       )
       when msg_type == 15 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare1: spare1,
      destination_id_1: destination_id_1,
      msg_type_1: msg_type_1,
      slot_offset_1: slot_offset_1,
      spare2: spare2,
      msg_type_1_2: msg_type_1_2,
      slot_offset_1_2: slot_offset_1_2
    }
  end

  # One (1) station is interrogated one (1) message: The parameters destination ID1, message ID1.1
  # and slot offset 1.1 ßshould be defined. All other parameters should be omitted.
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare1::2, destination_id_1::30, msg_type_1::6,
           slot_offset_1::12, _::bitstring>>
       )
       when msg_type == 15 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare1: spare1,
      destination_id_1: destination_id_1,
      msg_type_1: msg_type_1,
      slot_offset_1: slot_offset_1
    }
  end

  # Assignment mode command (Message 16) - 144 bit version
  # !AIVDM,1,1,,B,@6STUk004lQ206bCKNOBAb6SJ@5s,0*74
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare::2, destination_a_id::30, offset_a::12,
           increment_a::10, destination_b_id::30, offset_b::12, increment_b::10, _::bitstring>>
       )
       when msg_type == 16 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare: spare,
      destination_a_id: destination_a_id,
      offset_a: offset_a,
      increment_a: increment_a,
      destination_b_id: destination_b_id,
      offset_b: offset_b,
      increment_b: increment_b
    }
  end

  # Assignment mode command (Message 16) - 96 bit version
  # !AIVDM,1,1,,B,@6STUk004lQ206bCKNOBAb6SJ@5s,0*74
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare::2, destination_a_id::30, offset_a::12,
           increment_a::10, _padding::4, _::bitstring>>
       )
       when msg_type == 16 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare: spare,
      destination_a_id: destination_a_id,
      offset_a: offset_a,
      increment_a: increment_a
    }
  end

  # AIS GLOBAL NAVIGATION-SATELLITE SYSTEM BROADCAST BINARY MESSAGE (MESSAGE 17)
  # https://www.navcen.uscg.gov/?pageName=AISMessage17
  # !AIVDM,1,1,,A,A04757QAv0agH2JdGlLP7Oqa0@TGw9H170,4*5A
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, spare1::2, longitude::integer-signed-size(18),
           latitude::integer-signed-size(17), spare2::5, data::bitstring>>
       )
       when msg_type == 17 do
    # Type 17 positions are in 1/10 minute, unlike the 1/10000 minute of types 1-3
    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare1: spare1,
      longitude: longitude / 600.0,
      latitude: latitude / 600.0,
      spare2: spare2,
      data: decode_dgnss(data)
    }
  end

  # AIS Standard Class B Equipment Position Report (Message 18)
  # https://www.navcen.uscg.gov/?pageName=AISMessagesB
  # !AIVDM,1,1,,B,B3HOIj000H08MeW52k4F7wo5oP06,0*42
  # Seems to have spurious datas sometime at the end or undocumented values
  defp parse_message(msg_type, payload) when msg_type == 18 do
    <<repeat_indicator::2, mmsi::30, spare1::8, sog::10, position_accuracy::1,
      longitude::integer-signed-size(28), latitude::integer-signed-size(27), cog::12,
      true_heading::9, time_stamp::6, spare2::2, class_b_unit_flag::1, class_b_display_flag::1,
      class_b_dsc_flag::1, class_b_band_flag::1, class_b_message_22_flag::1, mode_flag::1,
      raim_flag::1, communication_state_selector_flag::1, communication_state::19,
      _::bitstring>> =
      payload

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      spare1: spare1,
      sog: sog / 10.0,
      position_accuracy: position_accuracy,
      longitude: longitude / 600_000.0,
      latitude: latitude / 600_000.0,
      cog: cog / 10.0,
      true_heading: true_heading,
      time_stamp: time_stamp,
      spare2: spare2,
      class_b_unit_flag: class_b_unit_flag,
      class_b_display_flag: class_b_display_flag,
      class_b_dsc_flag: class_b_dsc_flag,
      class_b_band_flag: class_b_band_flag,
      class_b_message_22_flag: class_b_message_22_flag,
      mode_flag: mode_flag,
      raim_flag: raim_flag,
      communication_state_selector_flag: communication_state_selector_flag,
      communication_state: communication_state
    }
  end

  # MESSAGE 19: EXTENDED CLASS B EQUIPMENT POSITION REPORT (legacy)
  # https://www.navcen.uscg.gov/?pageName=AISMessagesB
  # !AIVDM,1,1,,B,C69DqeP0Ar8;JH3R6<4O7wWPl@:62L>jcaQgh0000000?104222P,0*32
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, user_id::30, spare1::8, sog::10, position_accuracy::1,
           longitude::integer-signed-size(28), latitude::integer-signed-size(27), cog::12,
           true_heading::9, time_stamp::6, spare2::4, name::120, type_of_ship_and_cargo_type::8,
           dimension_a::9, dimension_b::9, dimension_c::6, dimension_d::6,
           type_of_electronic_position_fixing_device::4, raim_flag::1, dte::1,
           assigned_mode_flag::1, spare3::4>>
       )
       when msg_type == 19 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: user_id,
      spare1: spare1,
      sog: sog / 10.0,
      position_accuracy: position_accuracy,
      longitude: longitude / 600_000.0,
      latitude: latitude / 600_000.0,
      cog: cog / 10.0,
      true_heading: true_heading,
      time_stamp: time_stamp,
      spare2: spare2,
      name: String.trim(SixBit.get_string(name, 120)),
      type_of_ship_and_cargo_type: type_of_ship_and_cargo_type,
      dimension_a: dimension_a,
      dimension_b: dimension_b,
      dimension_c: dimension_c,
      dimension_d: dimension_d,
      type_of_electronic_position_fixing_device: type_of_electronic_position_fixing_device,
      raim_flag: raim_flag,
      dte: dte,
      assigned_mode_flag: assigned_mode_flag,
      spare3: spare3
    }
  end

  # Data link management message
  # https://gpsd.gitlab.io/gpsd/AIVDM.html#_type_20_data_link_management_message
  # !AIVDM,1,1,,A,Dh3OvjB8IN>4,0*1D
  # 4 offsets
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, id::30, _::2, offset_1::12, slots_1::4, timeout_1::3,
           increment_1::11, offset_2::12, slots_2::4, timeout_2::3, increment_2::11, offset_3::12,
           slots_3::4, timeout_3::3, increment_3::11, offset_4::12, slots_4::4, timeout_4::3,
           increment_4::11, _::bitstring>>
       )
       when msg_type == 20 do
    %{
      repeat_indicator: repeat_indicator,
      id: id,
      mmsi: id,
      offset_1: offset_1,
      slots_1: slots_1,
      timeout_1: timeout_1,
      increment_1: increment_1,
      offset_2: offset_2,
      slots_2: slots_2,
      timeout_2: timeout_2,
      increment_2: increment_2,
      offset_3: offset_3,
      slots_3: slots_3,
      timeout_3: timeout_3,
      increment_3: increment_3,
      offset_4: offset_4,
      slots_4: slots_4,
      timeout_4: timeout_4,
      increment_4: increment_4
    }
  end

  # 3 offsets
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, id::30, _::2, offset_1::12, slots_1::4, timeout_1::3,
           increment_1::11, offset_2::12, slots_2::4, timeout_2::3, increment_2::11, offset_3::12,
           slots_3::4, timeout_3::3, increment_3::11, _::bitstring>>
       )
       when msg_type == 20 do
    %{
      repeat_indicator: repeat_indicator,
      id: id,
      mmsi: id,
      offset_1: offset_1,
      slots_1: slots_1,
      timeout_1: timeout_1,
      increment_1: increment_1,
      offset_2: offset_2,
      slots_2: slots_2,
      timeout_2: timeout_2,
      increment_2: increment_2,
      offset_3: offset_3,
      slots_3: slots_3,
      timeout_3: timeout_3,
      increment_3: increment_3
    }
  end

  # 2 offsets
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, id::30, _::2, offset_1::12, slots_1::4, timeout_1::3,
           increment_1::11, offset_2::12, slots_2::4, timeout_2::3, increment_2::11,
           _::bitstring>>
       )
       when msg_type == 20 do
    %{
      repeat_indicator: repeat_indicator,
      id: id,
      mmsi: id,
      offset_1: offset_1,
      slots_1: slots_1,
      timeout_1: timeout_1,
      increment_1: increment_1,
      offset_2: offset_2,
      slots_2: slots_2,
      timeout_2: timeout_2,
      increment_2: increment_2
    }
  end

  # 1 offset
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, id::30, _::2, offset_1::12, slots_1::4, timeout_1::3,
           increment_1::11, _::bitstring>>
       )
       when msg_type == 20 do
    %{
      repeat_indicator: repeat_indicator,
      id: id,
      mmsi: id,
      offset_1: offset_1,
      slots_1: slots_1,
      timeout_1: timeout_1,
      increment_1: increment_1
    }
  end

  # AIS Aids To Navigation (ATON) Report (Message 21)
  # https://www.navcen.uscg.gov/?pageName=AISMessage21
  # !AIVDM,1,1,,B,E>jCfrv2`0c2h0W:0a2ah@@@@@@004WD>;2<H50hppN000,4*0A
  defp parse_message(msg_type, payload) when msg_type == 21 do
    <<repeat_indicator::2, mmsi::30, aid_type::5, aid_name::120, position_accuracy::1,
      longitude::integer-signed-size(28), latitude::integer-signed-size(27), dimension_a::9,
      dimension_b::9, dimension_c::6, dimension_d::6, type_of_epfd::4, time_stamp::6,
      off_position_indicator::1, aton_status::8, tail::bitstring>> = payload

    # Some AtoN transmitters send fewer than the 272 bits the standard requires,
    # dropping the trailing flags. Missing flags are returned as nil.
    {[raim_flag, virtual_aton_flag, assigned_mode_flag, spare], name_extension} =
      take_flags(tail, 4)

    name_extension_size = bit_size(name_extension)

    # The extension is at most 84 bits (14 characters) and spare bits follow it to a byte
    # boundary, so the spec maximum for the tail after the flags is 88 bits. Up to 90 is accepted
    # leniently so a sender that pads to 6 spare bits is still read. Spare bits are never read as
    # text.
    name_extension =
      if name_extension_size >= 6 and name_extension_size <= 90 do
        rounded = min(Kernel.floor(name_extension_size / 6) * 6, 84)
        <<name::size(^rounded), _::bitstring>> = name_extension
        SixBit.get_string(name, rounded)
      else
        ""
      end

    name = String.trim(SixBit.get_string(aid_name, 120))

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      aid_type: aid_type,
      # `aid_name` is the raw 120 bit value, kept for compatibility. `name` is its text.
      aid_name: aid_name,
      name: name,
      position_accuracy: position_accuracy,
      longitude: longitude / 600_000.0,
      latitude: latitude / 600_000.0,
      dimension_a: dimension_a,
      dimension_b: dimension_b,
      dimension_c: dimension_c,
      dimension_d: dimension_d,
      type_of_epfd: type_of_epfd,
      time_stamp: time_stamp,
      off_position_indicator: off_position_indicator,
      aton_status: aton_status,
      raim_flag: raim_flag,
      virtual_aton_flag: virtual_aton_flag,
      assigned_mode_flag: assigned_mode_flag,
      spare: spare,
      name_extension: name_extension,
      assembled_name: name <> name_extension
    }
  end

  # Channel management
  # https://www.itu.int/dms_pubrec/itu-r/rec/m/R-REC-M.1371-1-200108-S!!PDF-E.pdf page 66
  # !AIVDM,1,1,,B,F030p?j2N2P73FiiNesU3FR10000,0*32
  # !AIVDM,1,1,,B,F030pD22N2P5iQAoR;H6SQ010000,0*7F
  defp parse_message(msg_type, payload) when msg_type == 22 do
    <<repeat_indicator::2, id::30, spare1::2, channel_a::12, channel_b::12, tx_rx::4, power::1,
      ne_lon::18, ne_lat::17, sw_lon::18, sw_lat::17, addressed::1, channel_a_band::1,
      channel_b_band::1, zone_size::3, spare2::23>> = payload

    attributes = %{
      repeat_indicator: repeat_indicator,
      id: id,
      mmsi: id,
      spare1: spare1,
      channel_a: channel_a,
      channel_b: channel_b,
      tx_rx: tx_rx,
      power: power,
      addressed: addressed,
      channel_a_band: channel_a_band,
      channel_b_band: channel_b_band,
      zone_size: zone_size,
      spare2: spare2
    }

    coordinates =
      case addressed do
        0 ->
          %{
            ne_lon: signed_coordinate(ne_lon, 18, @lon_unavailable),
            ne_lat: signed_coordinate(ne_lat, 17, @lat_unavailable),
            sw_lon: signed_coordinate(sw_lon, 18, @lon_unavailable),
            sw_lat: signed_coordinate(sw_lat, 17, @lat_unavailable)
          }

        1 ->
          %{
            destination_a_id: (ne_lon <<< 12) + div(ne_lat, 32),
            destination_b_id: (sw_lon <<< 12) + div(sw_lat, 32)
          }
      end

    Map.merge(attributes, coordinates)
  end

  # Group assignment command
  # https://gpsd.gitlab.io/gpsd/AIVDM.html#_type_23_group_assignment_command
  # !AIVDM,1,1,,B,G02:Kn01R`sn@291nj600000900,2*12
  defp parse_message(msg_type, payload) when msg_type == 23 do
    <<repeat_indicator::2, user_id::30, spare1::2, ne_lon::18, ne_lat::17, sw_lon::18, sw_lat::17,
      station_type::4, ship_type::8, spare2::22, tx_rx::2, interval::4, quiet::4,
      _::bitstring>> =
      payload

    %{
      repeat_indicator: repeat_indicator,
      mmsi: user_id,
      spare1: spare1,
      ne_lon: signed_coordinate(ne_lon, 18, @lon_unavailable),
      ne_lat: signed_coordinate(ne_lat, 17, @lat_unavailable),
      sw_lon: signed_coordinate(sw_lon, 18, @lon_unavailable),
      sw_lat: signed_coordinate(sw_lat, 17, @lat_unavailable),
      station_type: station_type,
      ship_type: ship_type,
      spare2: spare2,
      tx_rx: tx_rx,
      interval: interval,
      quiet: quiet
    }
  end

  # MESSAGE 24: STATIC DATA REPORT (PART B)
  # !AIVDM,1,1,,A,H3HOIFTl00000006Gqjhm01p?650,0*4F     Part B
  # part_number=1 when part B
  # Pattern-matching magic: B is before A
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, mmsi::30, part_number::2, ship_type::8, vendor_id::42,
           call_sign::42, dimension_a::9, dimension_b::9, dimension_c::6, dimension_d::6,
           type_of_epfd::4, spare::2>>
       )
       when msg_type == 24 do
    # ITU-R M.1371-6 Table 78 splits the 42 bit field into a three character manufacturer ID,
    # a 4 bit unit model code and a 20 bit serial number. `vendor_id` keeps the older reading
    # of the whole field as seven characters, which equipment from before Table 78 still sends.
    <<manufacturer_id::18, unit_model_code::4, serial_number::20>> = <<vendor_id::42>>

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      part_number: part_number,
      ship_type: ship_type,
      # Not padded text: since M.1371-3 the field ends in a binary model and serial number.
      vendor_id: String.trim(SixBit.get_string(vendor_id, 42, :join)),
      manufacturer_id: String.trim(SixBit.get_string(manufacturer_id, 18)),
      unit_model_code: unit_model_code,
      serial_number: serial_number,
      call_sign: String.trim(SixBit.get_string(call_sign, 42)),
      dimension_a: dimension_a,
      dimension_b: dimension_b,
      dimension_c: dimension_c,
      dimension_d: dimension_d,
      type_of_epfd: type_of_epfd,
      spare: spare
    }
  end

  # MESSAGE 24: STATIC DATA REPORT (PART A)
  # https://www.navcen.uscg.gov/?pageName=AISMessagesB
  # !AIVDM,1,1,,A,H3HOIj0LhuE@tp0000000000000,2*2B      Part A
  # part_number=0 when part A
  # For some reasons some spurious datas seems present sometime after the name
  defp parse_message(
         msg_type,
         <<repeat_indicator::2, user_id::30, part_number::2, name::120, _::bitstring>>
       )
       when msg_type == 24 do
    %{
      repeat_indicator: repeat_indicator,
      mmsi: user_id,
      part_number: part_number,
      name: String.trim(SixBit.get_string(name, 120))
    }
  end

  # AIS SINGLE SLOT BINARY MESSAGE (MESSAGE 25)
  # https://www.navcen.uscg.gov/?pageName=AISMessage25
  # !AIVDM,2,1,3,A,I`1ifG20UrcNTFE?UgLeo@Dk:o6G4hhI8;?vW2?El>Deju@c3Si451FJd9WPU<>B,0*04
  # !AIVDM,2,2,3,A,gML6TO918o:?6uoOFu3k@=vE,3*41
  defp parse_message(msg_type, payload) when msg_type == 25 do
    <<repeat_indicator::2, mmsi::30, destination_indicator::1, binary_data_flag::1,
      bindata::bitstring>> = payload

    msg = %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      destination_indicator: destination_indicator,
      binary_data_flag: binary_data_flag
    }

    {msg, bindata} =
      if destination_indicator == 1 do
        <<destination_id::30, spare::2, rest::bitstring>> = bindata

        {Map.merge(msg, %{destination_id: destination_id, spare: spare}), rest}
      else
        {msg, bindata}
      end

    if binary_data_flag == 1 do
      <<application_identifier::16, binary_data::bitstring>> = bindata

      Map.merge(msg, %{
        application_identifier: application_identifier,
        binary_data: binary_data
      })
    else
      <<binary_data::bitstring>> = bindata
      Map.put(msg, :binary_data, binary_data)
    end
  end

  # MULTIPLE SLOT BINARY MESSAGE WITH COMMUNICATIONS STATE (MESSAGE 26)
  # https://www.navcen.uscg.gov/?pageName=AISMessage26
  # !AIVDM,1,1,,A,J1@@0IK70PGgT740000000000@000?D0ih1e00006JlPC9C3,0*6B
  # That message format isn't friendly at all, but seems very rare so not really great decoding expected for now
  defp parse_message(
         msg_type,
         payload
       )
       when msg_type == 26 do
    <<repeat_indicator::2, user_id::30, destination_indicator::1, binary_data_flag::1,
      bindata::bitstring>> = payload

    msg = %{
      repeat_indicator: repeat_indicator,
      mmsi: user_id,
      destination_indicator: destination_indicator,
      binary_data_flag: binary_data_flag
    }

    # Add destination_id and spare if destination_indicator == 0 else ignore it
    {msg, bindata} =
      if destination_indicator == 1 do
        <<destination_id::30, spare::2, bindat::bitstring>> = bindata
        {Map.merge(msg, %{destination_id: destination_id, spare: spare}), bindat}
      else
        {msg, bindata}
      end

    # Binary data is variable length and runs up to the 20-bit radio status
    bin_size = bit_size(bindata) - 20
    if bin_size < 0, do: raise(MatchError, term: bindata)

    <<binary_datas::size(^bin_size), radio_status::20>> = bindata
    Map.merge(msg, %{binary_data: binary_datas, radio_status: radio_status})
  end

  # LONG-RANGE AUTOMATIC IDENTIFCATION SYSTEM BROADCAST MESSAGE (MESSAGE 27)
  # https://www.navcen.uscg.gov/?pageName=AISMessage27
  # !AIVDM,1,1,,A,KCQ9r=hrFUnH7P00,0*41
  defp parse_message(
         msg_type,
         payload
       )
       when msg_type == 27 do
    <<repeat_indicator::2, mmsi::30, position_accuracy::1, raim_flag::1, navigational_status::4,
      longitude::integer-signed-size(18), latitude::integer-signed-size(17), sog::6, cog::9,
      position_latency::1, spare::1, _::bitstring>> = payload

    %{
      repeat_indicator: repeat_indicator,
      mmsi: mmsi,
      position_accuracy: position_accuracy,
      raim_flag: raim_flag,
      navigational_status: navigational_status,
      longitude: longitude / 600.0,
      latitude: latitude / 600.0,
      sog: sog,
      cog: cog,
      position_latency: position_latency,
      spare: spare
    }
  end

  # Message 28 to 63 are reserved for future use
  # 45 appeared in the NMEA sample
  defp parse_message(msg_type, _payload) when msg_type in 28..63 do
    %{}
  end

  defp parse_message(_msg_type, _payload) do
    %{}
  end

  defp signed_value(value, bits) do
    if value >= 1 <<< (bits - 1) do
      value - (1 <<< bits)
    else
      value
    end
  end

  defp signed_coordinate(value, bits, unavailable) do
    value
    |> signed_value(bits)
    |> coordinate_value(unavailable)
  end

  defp coordinate_value(value, unavailable) when value == unavailable, do: nil
  defp coordinate_value(value, _unavailable), do: value / @coordinate_tenths_per_degree

  # Legacy DGNSS data. Base stations often send Type 17 with no correction data,
  # so a missing or partial header is not an error.
  defp decode_dgnss(
         <<dcdt_message_type::6, dcdt_station_id::10, dcdt_z_count::13, dcdt_sequence_number::3,
           dcdt_n::5, dcdt_health::3, dcdt_dgnss_data_word::bitstring>>
       ) do
    %{
      dcdt_message_type: dcdt_message_type,
      dcdt_station_id: dcdt_station_id,
      dcdt_z_count: dcdt_z_count,
      dcdt_sequence_number: dcdt_sequence_number,
      dcdt_n: dcdt_n,
      dcdt_health: dcdt_health,
      dcdt_dgnss_data_word: dcdt_dgnss_data_word
    }
  end

  defp decode_dgnss(_data), do: nil
end
