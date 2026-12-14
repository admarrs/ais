defmodule ExAIS.AisTest do
  @moduledoc false
  use ExUnit.Case

  alias ExAIS.Data.Ais
  alias ExAIS.Data.NMEA

  describe "decode sentences" do
    test "decode class 1" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,B,13IbQQ000100lq`LD7J6Vi<n88AM,0*52")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 1
      assert attr.mmsi == "228237700"
      assert attr.true_heading == 38
    end

    test "decode class 3" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,B,39NSDjP02201T0HLBJDBv2GD02s1,0*14")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 3
      assert attr.mmsi == "636015818"
      assert attr.true_heading == 75
    end

    test "decode class 4" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,402;bFQv@kkLc00Dl4LE52100@J6,0*58")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 4
      assert attr.mmsi == "2288218"
      assert attr.utc_day == 7
      assert attr.utc_year == 2020
    end

    test "decode class 5" do
      {:ok, sentence} =
        NMEA.parse(
          "!AIVDM,2,1,9,B,53qH`N0286j=<p8b220ti`62222222222222221?9p;554oF0;B3k51CPEH888888888880,0*68"
        )

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 5
      assert attr.mmsi == "261499000"
      assert attr.destination == "HOLTENAU"
      assert attr.call_sign == "SNBJ"
    end

    test "decode class 6" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,6>jCKIkfJjOt>db;q700@20,2*16")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 6
      assert attr.destination_id == 999_999_999
    end

    test "processes when FI = 10 (GLA Electrical message)" do
      # Example AIS VDM payload from a real GLA AtoN (FI=10)
      {:ok, sentence} =
        ExAIS.Data.NMEA.parse("!AIVDM,1,1,,A,6>jCKIkfJjOt>db;q700@20,2*16")

      {:ok, attr} = ExAIS.Data.Ais.parse(sentence.payload, sentence.padding)

      assert attr.msg_type == 6
      assert attr.destination_id == 999_999_999
      assert attr.application_identifier == "23510"
      assert attr.dac == 235
      assert attr.fi == 10

      assert attr.analogue_internal == 559
    end

    test "decode class 7" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,777QkG00RW38,0*62")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 7
      assert attr.mmsi == "477655900"
    end

    test "decode class 8" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,83HT5APj2P00000001BQJ@2E0000,0*72")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 8
      assert attr.mmsi == "227083590"
    end

    test "decode class 8 weather" do
      {:ok, sentence} =
        NMEA.parse(
          "!AIVDM,1,1,,B,8No3H9P0GurD0nPcNIt8AAB?jh8Kkw66?wl?wnSwe1?vlOwwsAwwnPomwvh0,0*63"
        )

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.air_pressure == 195
      assert attr.air_pressure_trend == 0
      assert attr.air_temp == 67
      assert attr.current_direction_1 == 360
      assert attr.current_direction_2 == 360
      assert attr.current_direction_3 == 360
      assert attr.current_measuring_level_2 == 4
      assert attr.current_measuring_level_3 == 31
      assert attr.current_speed_1 == 255
      assert attr.current_speed_2 == 255
      assert attr.current_speed_3 == 255
      assert attr.dew_point == -4
      assert attr.horizontal_visibility == 127
      assert attr.humidity == 60
      assert attr.ice == 3
      # In 1/1000 of a minute (IMO SN.1/Circ.289). MMSI 997251110 is an aid to navigation with
      # country code 725, Chile: 52.06 S, 73.01 W is in the Chilean channels. This test used to
      # expect a tenth of that, 5.2 S, 7.3 W, which is in the South Atlantic.
      assert_in_delta attr.latitude, -52.05781666666667, 1.0e-9
      assert_in_delta attr.longitude, -73.0111, 1.0e-9
      assert attr.mmsi == "997251110"
      assert attr.msg_type == 8
      assert attr.pos_accuracy == 0
      assert attr.precipitation_type == 7
      assert attr.salinity == 510
      assert attr.sea_state == 3
      assert attr.significant_wave_height == 255
      assert attr.swell_direction == 360
      assert attr.swell_height == 255
      assert attr.swell_period == 63
      assert attr.utc_day == 15
      assert attr.utc_hour == 16
      assert attr.utc_minute == 33
      assert attr.water_level == 4001
      assert attr.water_level_trend == 3
      assert attr.water_temperature == 501
      assert attr.wave_direction == 360
      assert attr.wave_period == 63
      assert attr.wind_dir == 287
      assert attr.wind_gust == 20
      assert attr.wind_gust_dir == 300
      assert attr.wind_speed == 10
    end

    test "decode class 9" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,B,91b55vRAirOn<94M097lV@@20<6=,0*5D")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 9
      assert attr.mmsi == "111232506"
      assert attr.sog == 122
    end

    test "decode class 10" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,:81:Jf1D02J0,0*0E")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 10
      assert attr.mmsi == "538090168"
      assert attr.destination_id == 352_324_000
    end

    test "decode class 12" do
      {:ok, sentence} =
        NMEA.parse("!AIVDM,1,1,,A,<42Lati0W:Ov=C7P6B?=Pjoihhjhqq0,2*2B")

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 12
      assert attr.mmsi == "271002099"
      assert attr.destination_id == 271_002_111
    end

    test "decode class 14" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,>5?Per18=HB1U:1@E=B0m<L,2*51")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 14
      assert attr.mmsi == "351809000"
      assert attr.text == "RCVD YR TEST MSG"
    end

    test "decode class 16 - 144 bit" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,B,@6STUk004lQ206bCKNOBAb6SJ@5s,0*74")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 16
      assert attr.mmsi == "439952844"
      assert attr.destination_a_id == 315_920
      assert attr.destination_b_id == 230_137_673
    end

    test "decode class 17" do
      {:ok, sentence} =
        NMEA.parse("!AIVDM,1,1,,A,A04757QAv0agH2JdGlLP7Oqa0@TGw9H170,4*5A")

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 17
      assert attr.mmsi == "4310302"
      assert attr.latitude == 35.61833333333333
      assert attr.longitude == 139.89333333333335
    end

    test "decode class 17 with no DGNSS data and fill bits" do
      {:ok, attr} = Ais.parse("A03n9rPMUpOSh0", "4")
      assert attr.msg_type == 17
      assert attr.mmsi == "4033002"
      assert_in_delta attr.latitude, 26.93, 0.0001
      assert_in_delta attr.longitude, 50.50333, 0.0001
      assert attr.data == nil
    end

    test "decode class 18" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,B,B3HOIj000H08MeW52k4F7wo5oP06,0*42")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 18
      assert attr.mmsi == "227006920"
      assert attr.longitude == 0.115565
      assert attr.latitude == 49.484455
    end

    test "decode class 19" do
      {:ok, sentence} =
        NMEA.parse("!AIVDM,1,1,,B,C69DqeP0Ar8;JH3R6<4O7wWPl@:62L>jcaQgh0000000?104222P,0*32")

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 19
      assert attr.mmsi == "412432822"
      assert attr.longitude == 118.99442666666667
      assert attr.latitude == 24.695788333333333
      assert attr.name == "ZHECANGYU4078"
    end

    test "decode class 20" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,Dh3OvjB8IN>4,0*1D")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 20
      assert attr.mmsi == "3669705"
      # `id` is a deprecated alias of `mmsi`
      assert attr.id == 3_669_705
      assert attr.offset_1 == 2182
    end

    # Fixtures encoded with pyais 3.3.1 (`msg_type` key, `VDM`) and truncated to the
    # 1-4 offset layouts of Table 70; the existing test above covers a real capture.
    for {offsets, sentence} <- [
          {1, "!AIVDM,1,1,,A,D03Ovj@6@D38,2*49"},
          {2, "!AIVDM,1,1,,A,D03Ovj@6@D38<PV6@,2*05"},
          {3, "!AIVDM,1,1,,A,D03Ovj@6@D38<PV6@Bhp9H,2*2E"},
          {4, "!AIVDM,1,1,,A,D03Ovj@6@D38<PV6@Bhp9HI1:<P,2*00"}
        ] do
      test "decode class 20 with #{offsets} offset(s) exposes mmsi and the id alias" do
        {:ok, nmea} = NMEA.parse(unquote(sentence))
        {:ok, attr} = Ais.parse(nmea.payload, nmea.padding)

        assert attr.msg_type == 20
        assert attr.mmsi == "3669705"
        assert attr.id == 3_669_705
        assert attr.offset_1 == 100
        assert Map.has_key?(attr, :offset_4) == (unquote(offsets) == 4)
      end
    end

    test "decode class 21" do
      {:ok, sentence} =
        NMEA.parse("!AIVDM,1,1,,B,E>jCfrv2`0c2h0W:0a2ah@@@@@@004WD>;2<H50hppN000,4*0A")

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 21
      assert attr.mmsi == "992276203"
      assert attr.latitude == 49.536165
      assert attr.longitude == 0.0315
      assert attr.assembled_name == "EPAVE ANTARES"
    end

    test "decode class 21 VDO" do
      {:ok, sentence} =
        NMEA.parse("!AIVDO,1,1,,A,ENjHOBn67cRa@9T7Wb9P0000000?qlGd>h:hP1088;hP00,4*1A")

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 21
      assert attr.mmsi == "992354123"
      assert attr.latitude == 51.564166666666665
      assert attr.longitude == -2.700833333333333
      assert attr.assembled_name == "LOWER SHOOTS"
    end

    test "decode class 22" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,B,F030p?j2N2P73FiiNesU3FR10000,0*32")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 22
      assert attr.mmsi == "3160127"
      # `id` is a deprecated alias of `mmsi`
      assert attr.id == 3_160_127
      assert attr.channel_a == 2087
      assert attr.channel_b == 2088
      assert attr.zone_size == 2
      assert attr.ne_lon == -51.75
      assert_in_delta attr.ne_lat, 48.416666666666664, 0.0000001
      assert attr.sw_lon == -56.5
      assert_in_delta attr.sw_lat, 45.766666666666664, 0.0000001
    end

    test "decode addressed class 22 destinations" do
      payload =
        <<22::6, 0::2, 3_160_127::30, 0::2, 2087::12, 2088::12, 0::4, 0::1, 315_920::30, 0::5,
          230_137_673::30, 0::5, 1::1, 0::1, 0::1, 2::3, 0::23>>
        |> six_bit_encode()

      {:ok, attr} = Ais.parse(payload, 0)

      assert attr.msg_type == 22
      assert attr.addressed == 1
      assert attr.destination_a_id == 315_920
      assert attr.destination_b_id == 230_137_673
      refute Map.has_key?(attr, :ne_lon)
    end

    test "decode unavailable class 22 coordinates as nil" do
      payload =
        <<22::6, 0::2, 3_160_127::30, 0::2, 2087::12, 2088::12, 0::4, 0::1, 108_600::18,
          54_600::17, 108_600::18, 54_600::17, 0::1, 0::1, 0::1, 2::3, 0::23>>
        |> six_bit_encode()

      {:ok, attr} = Ais.parse(payload, 0)

      assert attr.ne_lon == nil
      assert attr.ne_lat == nil
      assert attr.sw_lon == nil
      assert attr.sw_lat == nil
    end

    test "decode class 23" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,B,G02:Kn01R`sn@291nj600000900,2*12")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 23
      assert attr.mmsi == "2268120"
      assert attr.interval == 9
      assert_in_delta attr.ne_lon, 2.63, 0.0000001
      assert_in_delta attr.ne_lat, 51.07, 0.0000001
      assert_in_delta attr.sw_lon, 1.8266666666666667, 0.0000001
      assert_in_delta attr.sw_lat, 50.68, 0.0000001
    end

    test "decode class 23 negative coordinates as signed" do
      # 1/10 min: -51.75 deg lon, -30.5 deg lat (NE); -56.5 deg lon, -45.25 deg lat (SW)
      payload =
        <<23::6, 0::2, 2_268_120::30, 0::2, -31_050::signed-18, -18_300::signed-17,
          -33_900::signed-18, -27_150::signed-17, 0::4, 0::8, 0::22, 0::2, 9::4, 0::4, 0::6>>
        |> six_bit_encode()

      {:ok, attr} = Ais.parse(payload, 0)

      assert attr.ne_lon == -51.75
      assert attr.ne_lat == -30.5
      assert attr.sw_lon == -56.5
      assert attr.sw_lat == -45.25
    end

    test "decode unavailable class 23 coordinates as nil" do
      payload =
        <<23::6, 0::2, 2_268_120::30, 0::2, 108_600::18, 54_600::17, 108_600::18, 54_600::17,
          6::4, 0::8, 0::22, 0::2, 9::4, 0::4, 0::6>>
        |> six_bit_encode()

      {:ok, attr} = Ais.parse(payload, 0)

      assert attr.ne_lon == nil
      assert attr.ne_lat == nil
      assert attr.sw_lon == nil
      assert attr.sw_lat == nil
    end

    test "decode class 24 part B" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,H3HOIFTl00000006Gqjhm01p?650,0*4F")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 24
      assert attr.mmsi == "227006810"
      assert attr.call_sign == "FW9205"
      assert attr.ship_type == 52
    end

    test "decode class 24 part A" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,H3HOIj0LhuE@tp0000000000000,2*2B")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 24
      assert attr.mmsi == "227006920"
      assert attr.name == "GLOUTON"
    end

    test "decode class 25" do
      {:ok, sentence} =
        NMEA.parse(
          "!AIVDM,2,1,3,A,I`1ifG20UrcNTFE?UgLeo@Dk:o6G4hhI8;?vW2?El>Deju@c3Si451FJd9WPU<>B,0*04"
        )

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 25
      assert attr.mmsi == "538734172"
      assert attr.repeat_indicator == 2

      assert attr.binary_data ==
               <<128, 151, 170, 222, 145, 101, 79, 150, 247, 45, 221, 5, 51, 43, 113, 151, 19, 12,
                 25, 32, 179, 254, 156, 35, 213, 208, 229, 45, 203, 212, 43, 14, 60, 68, 20, 21,
                 154, 176, 153, 224, 148, 195, 146>>
    end

    test "decode class 25 with Destination" do
      {:ok, sentence} =
        NMEA.parse("!AIVDM,1,1,,B,I8Lg2:800000SBm@BLis@0O89h:1,0*0A")

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 25
      assert attr.mmsi == "567001640"
      assert attr.repeat_indicator == 0
      assert attr.destination_indicator == 1
      assert attr.destination_id == 0

      assert attr.binary_data ==
               <<141, 45, 80, 73, 204, 123, 64, 7, 200, 39, 2, 129>>
    end

    test "decode short class 21 missing trailing flags" do
      {:ok, attr} = Ais.parse("E:9uR3@adQaP000000000000000K`@qd:gk<000000N00", "0")
      assert attr.msg_type == 21
      assert attr.mmsi == "681533965"
      assert attr.assembled_name == "SYCS"
      assert_in_delta attr.latitude, 37.56304, 0.00001
      assert_in_delta attr.longitude, -122.21849, 0.00001
      assert attr.virtual_aton_flag == 0
      assert attr.assigned_mode_flag == nil
      assert attr.spare == nil

      {:ok, attr} = Ais.parse("ENjAVEg18:?Q?`?b0a90SWW0P00035?V;h7wp108883P0", "0")
      assert attr.mmsi == "992241238"
      assert attr.assembled_name == "BPT_B_P_TARRAGONA"
    end

    test "short class 21 with fill bits still decodes" do
      {:ok, attr} = Ais.parse("E:9uR3@adQaP000000000000000K`@qd:gk<000000N00", "2")
      assert attr.assembled_name == "SYCS"
      assert attr.raim_flag == nil
    end

    test "class 26 too short for radio status is invalid" do
      assert {:invalid, %{}} = Ais.parse("JnuowcsWowtcl@", "0")
    end

    test "class 6 too short is invalid" do
      assert {:invalid, %{}} = Ais.parse("62vvD8@00000", "0")
    end

    test "decode class 26" do
      {:ok, sentence} =
        NMEA.parse("!AIVDM,1,1,,A,J1@@0IK70PGgT740000000000@000?D0ih1e00006JlPC9C3,0*6B")

      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 26
      assert attr.mmsi == "84148325"
      assert attr.destination_id == 834_699_643

      assert attr.binary_data ==
               56_667_087_614_597_972_315_516_681_099_691_458_287_859_986_378_339_796_046_340
    end

    test "decode class 27 with extra trailing bits" do
      {:ok, attr} = Ais.parse("K3MAQrShfR2qoPOtU99", "0")
      assert attr.msg_type == 27
      assert attr.mmsi == "232022506"
      assert_in_delta attr.latitude, 39.65167, 0.00001
      assert_in_delta attr.longitude, 19.85333, 0.00001
      assert attr.cog == 511
    end

    test "decode class 27" do
      {:ok, sentence} = NMEA.parse("!AIVDM,1,1,,A,KCQ9r=hrFUnH7P00,0*41")
      {:ok, attr} = Ais.parse(sentence.payload, sentence.padding)
      assert attr.msg_type == 27
      assert attr.mmsi == "236091959"
      assert attr.latitude == 87.065
      assert attr.longitude == -154.20166666666665
    end
  end

  # Fixtures for types 2, 11, 13 and 15 were generated with pyais 3.3.1 and cross-checked
  # against ITU-R M.1371-6 (Feb 2026): Table 58/A7-3.1 (type 2 = type 1 layout), A7-3.9
  # (type 11 = type 4 layout), A7-3.11 (type 13 = type 7 layout) and Table 64 (type 15).
  # Types 2, 11 and 13 share the bit layout of 1, 4 and 7, so they only prove the dispatch.
  # Sentences were encoded with pyais `encode_dict` using the `msg_type` key (the `type` key
  # yields ids 1/4/7) and `sentence_type="VDM"`. Type 15 layouts that pyais cannot encode
  # (variable length) were truncated from a full encoding to the Table 64 bit length.
  describe "decode previously uncovered standard message types" do
    defp decode_sentence!(sentence) do
      {:ok, nmea} = NMEA.parse(sentence)
      {:ok, attr} = Ais.parse(nmea.payload, nmea.padding)
      attr
    end

    test "decode class 2" do
      attr = decode_sentence!("!AIVDM,1,1,,A,25M:Ih001so?d`0E`Ah3RBnt2000,0*66")

      assert attr.msg_type == 2
      assert attr.mmsi == "366123456"
      assert attr.repeat_indicator == 0
      assert attr.nav_status == 0
      assert attr.rot == 0
      assert attr.sog == 12.3
      assert attr.position_accuracy == 1
      assert attr.longitude == -122.4
      assert attr.latitude == 37.8
      assert attr.cog == 90.5
      assert attr.true_heading == 91
      assert attr.time_stamp == 30
      assert attr.special_maneuvre_indicator == 0
      assert attr.raim_flag == 1
      assert attr.communication_state == 0
    end

    test "decode class 11" do
      attr = decode_sentence!("!AIVDM,1,1,,A,;03OviQvc4:DNo?d`0E`Ah100000,0*67")

      assert attr.msg_type == 11
      assert attr.mmsi == "3669702"
      assert attr.repeat_indicator == 0
      assert attr.utc_year == 2026
      assert attr.utc_month == 12
      assert attr.utc_day == 8
      assert attr.utc_hour == 10
      assert attr.utc_minute == 20
      assert attr.utc_second == 30
      assert attr.position_accuracy == 1
      assert attr.longitude == -122.4
      assert attr.latitude == 37.8
      assert attr.type_of_electronic_position_fixing_device == 1
      assert attr.raim_flag == 0
      assert attr.communication_state == 0
    end

    test "decode class 13 with one acknowledged destination" do
      attr = decode_sentence!("!AIVDM,1,1,,A,=5M:Ih0n9`@1,0*0E")

      assert attr.msg_type == 13
      assert attr.mmsi == "366123456"
      assert attr.id_1 == 227_123_456
      assert attr.seq_1 == 1
      refute Map.has_key?(attr, :id_2)
    end

    test "decode class 13 with four acknowledged destinations" do
      attr = decode_sentence!("!AIVDM,1,1,,A,=5M:Ih0n9`@1=RG37SHdRkdn<m=D,0*46")

      assert attr.msg_type == 13
      assert attr.mmsi == "366123456"
      assert attr.id_1 == 227_123_456
      assert attr.seq_1 == 1
      assert attr.id_2 == 227_111_111
      assert attr.seq_2 == 2
      assert attr.id_3 == 227_222_222
      assert attr.seq_3 == 3
      assert attr.id_4 == 227_333_333
      assert attr.seq_4 == 0
    end

    test "decode class 15 with one station and one message" do
      attr = decode_sentence!("!AIVDM,1,1,,A,?5M:Ih0n9`@0<00,0*31")

      assert attr.msg_type == 15
      assert attr.mmsi == "366123456"
      assert attr.destination_id_1 == 227_123_456
      assert attr.msg_type_1 == 3
      assert attr.slot_offset_1 == 0
      refute Map.has_key?(attr, :msg_type_1_2)
      refute Map.has_key?(attr, :destination_id_2)
    end

    test "decode class 15 with one station and two messages" do
      attr = decode_sentence!("!AIVDM,1,1,,A,?5M:Ih0n9`@0<0`50D0,4*14")

      assert attr.msg_type == 15
      assert attr.mmsi == "366123456"
      assert attr.destination_id_1 == 227_123_456
      assert attr.msg_type_1 == 3
      assert attr.slot_offset_1 == 10
      assert attr.msg_type_1_2 == 5
      assert attr.slot_offset_1_2 == 20
      refute Map.has_key?(attr, :destination_id_2)
    end

    test "decode class 15 with two stations and one message each" do
      attr = decode_sentence!("!AIVDM,1,1,,A,?5M:Ih0n9`@0<0`0003I6rdA@7P,2*6F")

      assert attr.msg_type == 15
      assert attr.mmsi == "366123456"
      assert attr.destination_id_1 == 227_123_456
      assert attr.msg_type_1 == 3
      assert attr.slot_offset_1 == 10
      # Message ID1.2 and slot offset 1.2 are set to zero for this layout (Table 64)
      assert attr.msg_type_1_2 == 0
      assert attr.slot_offset_1_2 == 0
      assert attr.destination_id_2 == 227_654_321
      assert attr.msg_type_2 == 5
      assert attr.slot_offset_2 == 30
    end

    test "decode class 15 with two stations and three messages" do
      attr = decode_sentence!("!AIVDM,1,1,,A,?5M:Ih0n9`@0<0`50D3I6rdDP7P,2*0B")

      assert attr.msg_type == 15
      assert attr.mmsi == "366123456"
      assert attr.destination_id_1 == 227_123_456
      assert attr.msg_type_1 == 3
      assert attr.slot_offset_1 == 10
      assert attr.msg_type_1_2 == 5
      assert attr.slot_offset_1_2 == 20
      assert attr.destination_id_2 == 227_654_321
      assert attr.msg_type_2 == 18
      assert attr.slot_offset_2 == 30
    end
  end

  defp six_bit_encode(bits) do
    for <<value::6 <- bits>>, into: "" do
      encoded = if value < 40, do: value + 48, else: value + 56
      <<encoded>>
    end
  end
end
