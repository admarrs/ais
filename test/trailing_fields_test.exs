defmodule ExAIS.TrailingFieldsTest do
  @moduledoc """
  Some receivers add their own fields after the checksum: `!AIVDM,...*5B,s36310,d-081,T59.01777335`.
  The sentence is complete and its checksum good, so it is decoded as if the extra fields were not
  there. The first four sentences below are real ones from gpsd's test file (`test/sample.aivdm`), with
  the suffix they have there; pyais and gpsd decode them, and this library used to drop them without a
  log line.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @all Ais.all_msg_types()
  @state %{groups: %{}, latest: DateTime.from_unix!(0), bare_sentences: true}

  @real [
    {10, "!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B", ",s36310,d-081,T59.01777335"},
    {11, "!AIVDM,1,1,,B,;4R33:1uUK2F`q?mOt@@GoQ00000,0*5D",
     ",s28089,d-103,T39.44353985,x147521,r08TPHI1,1242958962"},
    {15, "!AIVDM,1,1,,B,?h3Ovn1GP<K0<P@59a0,2*04",
     ",d-077,S1832,t004248.00,T48.85520485,r07RPAL1,1272415370"},
    {17, "!AIVDM,1,1,1,A,A;wUJKU>io;WlWuwH`W1PpnuN<isf;5iHtOM1S6q?vsvNrNGOqLcr5mfD6t,2*51",
     ",d-127,S1378,t024436.00,T36.76385108,r09SCHA1,1272422678"}
  ]

  defp decode(lines, state \\ @state) do
    {messages, _groups, _latest} = Decoder.decode_messages(lines, state, @all)
    messages
  end

  # The decoded message without the time the bare line was stamped with.
  defp strip(message), do: Map.drop(message, [:c, :timestamp])

  describe "a sentence with fields after its checksum" do
    for {type, sentence, suffix} <- @real do
      test "type #{type} is decoded, as without the fields" do
        plain = decode([unquote(sentence)])
        with_suffix = decode([unquote(sentence) <> unquote(suffix)])

        assert [%{msg_type: unquote(type)}] = with_suffix
        assert Enum.map(with_suffix, &strip/1) == Enum.map(plain, &strip/1)
      end
    end

    test "a tagged sentence" do
      tag = "\\c:1700000000*00\\"
      plain = decode([tag <> "!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B"])
      assert [%{msg_type: 10, c: "1700000000"}] = plain
      assert decode([tag <> "!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B,s1,d-081"]) == plain
    end

    test "the suffix on only one part of a multi-sentence message" do
      first = "!AIVDM,2,1,9,B,53qH`N0286j=<p8b220ti`62222222222222221?9p;554oF0;B3k51CPEH8,0*58"
      second = "!AIVDM,2,2,9,B,88888888880,2*2E"

      plain = decode([first, second])
      assert [%{msg_type: 5, name: name}] = plain
      assert name != ""

      assert Enum.map(decode([first, second <> ",b003660465"]), &strip/1) ==
               Enum.map(plain, &strip/1)

      both = decode([first <> ",b003660465", second <> ",b003660465"])
      assert Enum.map(both, &strip/1) == Enum.map(plain, &strip/1)
    end

    test "an empty suffix is accepted too" do
      assert [%{msg_type: 10}] = decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B,"])
    end
  end

  describe "what is still dropped" do
    test "a wrong checksum, with or without the fields" do
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5C,s36310"])
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5C"])
    end

    test "two sentences on one line are not half decoded" do
      two = "!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B,!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B"
      assert [] == decode([two])
    end

    test "a cut-off second sentence glued on is not half decoded either" do
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B,!AIVDM,1,1,,B,:6TM"])
    end

    test "a suffix with a new tag block, a star or a line break inside" do
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B,\\c:1*00\\"])
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B,a*b"])
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B,a\nb"])
    end

    test "a backslash, a dollar sign or a space before the comma" do
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B,a\\b"])
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B,$GPGGA,1,2"])
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B ,s1"])
    end

    test "text after the checksum that is not preceded by a comma" do
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5Bxyz"])
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B xyz"])
    end

    test "a malformed tag block is still dropped, with the fields as without them" do
      sentence = "!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B"

      for tag <- ["\\garbage\\", "\\c:1700000000\\", "\\c:1700000000*00"] do
        assert [] == decode([tag <> sentence])
        assert [] == decode([tag <> sentence <> ",s36310"])
      end

      assert [_] = decode(["\\c:1700000000*00\\" <> sentence <> ",s36310"])
    end

    test "a line break inside the tag block is read the same with and without the fields" do
      sentence = "!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B"
      tag = "\\c:1\n2*00\\"

      assert [plain] = decode([tag <> sentence])
      assert [suffixed] = decode([tag <> sentence <> ",s36310"])
      assert strip(plain) == strip(suffixed)
    end

    test "a line with no checksum at all" do
      assert [] == decode(["!AIVDM,1,1,,B,:6TMCD1GOS60,0,s36310"])
    end
  end

  describe "the other ways in" do
    @tagged "\\c:1700000000*00\\!AIVDM,1,1,,B,:6TMCD1GOS60,0*5B"

    test "decode_message/4 takes the suffix, and a line ending after it" do
      state = %{groups: %{}, latest: DateTime.from_unix!(0)}

      for suffix <- [",s36310", ",s36310\r\n", ",s36310\n", ","] do
        assert {%{msg_type: 10}, _state} = Decoder.decode_message(@tagged <> suffix, state, @all)
      end

      assert {nil, _state} = Decoder.decode_message(@tagged <> ",a\\b", state, @all)
    end

    test "strict mode takes it too, and still checks the checksum" do
      state = %{groups: %{}, latest: DateTime.from_unix!(0), strict: true}
      assert [%{msg_type: 10}] = decode([@tagged <> ",s36310"], state)
      assert [] == decode(["\\c:1700000000*00\\!AIVDM,1,1,,B,:6TMCD1GOS60,0*5C,s36310"], state)
    end
  end

  test "a normal line is untouched and decodes as before" do
    assert [%{msg_type: 1, mmsi: "371798000"}] =
             decode(["!AIVDM,1,1,,A,15RTgt0PAso;90TKcjM8h6g208CQ,0*4A"])
  end
end
