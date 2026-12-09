defmodule ExAIS.DecoderStrictTest do
  @moduledoc """
  The decoder's `strict: true` option, passed through to `Ais.parse/4`.

  Off by default (and for `false` or `nil`) nothing changes. With it, a line whose payload has
  characters outside the six-bit armour alphabet, is shorter than the minimum for its message
  type, or matches no message layout is dropped instead of producing a garbage or empty record.
  """
  use ExUnit.Case, async: true

  import Bitwise

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder
  alias ExAIS.Test.AisBits

  @type9 "91b544h70LwpTKnM0ghE0:P245pd"
  @first_5 "538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kk"
  @second_5 "SQ@m3l`8880"

  defp checksum(body), do: body |> :binary.bin_to_list() |> Enum.reduce(0, &bxor/2)

  defp hex(n), do: n |> Integer.to_string(16) |> String.pad_leading(2, "0")

  defp sentence(payload, fill \\ 0, total \\ 1, current \\ 1, seq \\ "") do
    body = "AIVDM,#{total},#{current},#{seq},B,#{payload},#{fill}"
    "!#{body}*#{hex(checksum(body))}"
  end

  defp tagged(sentence, tags \\ "s:x,c:1782400298"), do: "\\#{tags}*00\\#{sentence}"

  defp decode(lines, opts) do
    state = Map.merge(%{groups: %{}, latest: DateTime.from_unix!(0)}, Map.new(opts))
    {decoded, groups, _latest} = Decoder.decode_messages(lines, state, Ais.all_msg_types())
    {decoded, groups}
  end

  defp short_payload(type, bits), do: AisBits.build([{6, type}, {bits - 6, 0}])

  describe "without strict" do
    for option <- [[], [strict: false], [strict: nil]] do
      test "garbage payloads still decode with #{inspect(option)}" do
        bad_char = tagged(sentence("91b544h70Lwp~KnM0ghE0:P245pd"))
        {payload, fill} = short_payload(9, 100)
        no_layout = tagged(sentence(payload, fill))

        assert {[%{msg_type: 9}, %{msg_type: 9} = empty], _} =
                 decode([bad_char, no_layout], unquote(option))

        assert Map.take(empty, [:msg_type, :mmsi]) == %{msg_type: 9}
      end
    end
  end

  describe "with strict: true" do
    test "a valid line decodes exactly as it does without strict" do
      line = tagged(sentence(@type9))

      assert decode([line], strict: true) == decode([line], [])
    end

    test "a payload character outside the armour alphabet drops the line" do
      assert {[], _} = decode([tagged(sentence("91b544h70Lwp~KnM0ghE0:P245pd"))], strict: true)
    end

    test "a payload that matches no layout drops the line" do
      {payload, fill} = short_payload(9, 100)

      assert {[], _} = decode([tagged(sentence(payload, fill))], strict: true)
    end

    test "a payload below the minimum length of its type drops the line" do
      {payload, fill} = short_payload(21, 271)

      assert {[%{msg_type: 21}], _} = decode([tagged(sentence(payload, fill))], [])
      assert {[], _} = decode([tagged(sentence(payload, fill))], strict: true)
    end

    test "a bad line does not affect the others in the batch" do
      lines = [
        tagged(sentence(@type9)),
        tagged(sentence("91b544h70Lwp~KnM0ghE0:P245pd")),
        tagged(sentence(@type9))
      ]

      assert {[%{msg_type: 9}, %{msg_type: 9}], _} = decode(lines, strict: true)
    end

    test "a multi-sentence message is checked once reassembled" do
      lines = [
        tagged(sentence(@first_5, 0, 2, 1, "5")),
        tagged(sentence(@second_5, 2, 2, 2, "5"))
      ]

      assert {[%{msg_type: 5}], %{"x" => %{}}} = decode(lines, strict: true)

      # The same reassembly with an invalid character in the second fragment.
      broken = [
        tagged(sentence(@first_5, 0, 2, 1, "5")),
        tagged(sentence("SQ@m3~`8880", 2, 2, 2, "5"))
      ]

      assert {[], _} = decode(broken, strict: true)
      assert {[%{msg_type: 5}], _} = decode(broken, [])
    end

    test "a g: group is checked once reassembled" do
      first = tagged(sentence(@first_5, 0, 2, 1, "5"), "p:spire,g:1-2-7,s:t")
      last = tagged(sentence("SQ@m3~`8880", 2, 2, 2, "5"), "p:spire,g:2-2-7")

      assert {[%{msg_type: 5}], _} = decode([first, last], [])
      assert {[], %{"spire" => %{}}} = decode([first, last], strict: true)
    end

    test "it combines with bare_sentences" do
      bare = sentence(@type9)

      assert {[%{msg_type: 9}], _} = decode([bare], strict: true, bare_sentences: true)

      assert {[], _} =
               decode([sentence("91b544h70Lwp~KnM0ghE0:P245pd")],
                 strict: true,
                 bare_sentences: true
               )
    end
  end

  describe "public functions keep their arities" do
    test "decode_message/3 and decode_message/4" do
      acc = %{groups: %{}, latest: DateTime.from_unix!(0)}
      line = tagged(sentence("91b544h70Lwp~KnM0ghE0:P245pd"))

      assert {%{msg_type: 9}, _} = Decoder.decode_message(line, acc, Ais.all_msg_types())

      assert {%{msg_type: 9}, _} =
               Decoder.decode_message(line, acc, Ais.all_msg_types(), strict: false)

      assert {nil, _} = Decoder.decode_message(line, acc, Ais.all_msg_types(), strict: true)
    end

    test "decode_nmea/2 and decode_nmea/3" do
      line = sentence("91b544h70Lwp~KnM0ghE0:P245pd")

      assert {:ok, %{msg_type: 9}} = Decoder.decode_nmea(line, Ais.all_msg_types())
      assert {:ok, %{msg_type: 9}} = Decoder.decode_nmea(line, Ais.all_msg_types(), strict: false)

      assert {:error, {:invalid, _}} =
               Decoder.decode_nmea(line, Ais.all_msg_types(), strict: true)
    end
  end
end
