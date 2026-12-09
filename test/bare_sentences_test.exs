defmodule ExAIS.BareSentencesTest do
  @moduledoc """
  Sentences without a tag block (`!AIVDM,...`).

  The decoder only accepts lines that start with a tag block unless the `:bare_sentences`
  option is set. With it, a bare sentence is decoded with the receive time as its `c:` tag,
  exactly as a tag block with an unrecognised `c:` value is, so `:timestamp` is always set.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @bare "!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65"
  @tagged "\\s:x,c:1782400298*00\\" <> @bare
  @first "!AIVDM,2,1,5,B,538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kk,0*2D"
  @second "!AIVDM,2,2,5,B,SQ@m3l`8880,2*0A"

  defp decode(lines, opts \\ []) do
    state = Map.merge(%{groups: %{}, latest: DateTime.from_unix!(0)}, Map.new(opts))
    Decoder.decode_messages(lines, state, Ais.all_msg_types())
  end

  defp recent?(%DateTime{} = time), do: abs(DateTime.diff(DateTime.utc_now(), time)) < 5

  describe "by default (unchanged)" do
    test "a bare sentence is not decoded" do
      assert {[], groups, _} = decode([@bare])
      assert groups == %{}
      assert {[], groups, _} = decode([@first, @second])
      assert groups == %{}
    end

    test "an explicit false is the same as the default" do
      for option <- [false, nil] do
        assert {[], groups, _} = decode([@bare], bare_sentences: option)
        assert groups == %{}
      end
    end

    test "tagged lines decode" do
      assert {[%{msg_type: 9, timestamp: ~U[2026-06-25 15:11:38Z]}], %{}, _} = decode([@tagged])
    end
  end

  describe "with bare_sentences: true" do
    test "a bare sentence is decoded and stamped with the receive time" do
      {[decoded], groups, latest} = decode([@bare], bare_sentences: true)

      assert decoded.msg_type == 9
      assert decoded.mmsi == "111232019"
      assert recent?(decoded.timestamp)
      assert decoded.c == decoded.timestamp |> DateTime.to_unix() |> Integer.to_string()
      refute Map.has_key?(decoded, :s)
      assert groups == %{}
      assert recent?(latest)
    end

    test "a bare multi-sentence message is reassembled under the unknown provider" do
      {[decoded], groups, _} = decode([@first, @second], bare_sentences: true)

      assert decoded.msg_type == 5
      assert groups == %{"unknown" => %{}}
    end

    test "tagged lines decode exactly as without the option" do
      assert decode([@tagged], bare_sentences: true) == decode([@tagged])
    end

    test "bare and tagged lines can be mixed in one batch" do
      {decoded, _groups, _} = decode([@tagged, @bare, @tagged], bare_sentences: true)

      assert [%{c: "1782400298"}, %{msg_type: 9}, %{c: "1782400298"}] = decoded
    end

    test "invalid bare lines are dropped without raising" do
      lines = [
        String.replace(@bare, "*65", "*66"),
        "!AIVDM",
        "!AIVDM,1,1,,B,*00",
        "!",
        "!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65\\garbage",
        "!AIVDM,1,1,,B,91b544h70Lwp\\nTKnM0ghE0:P245pd,0*65",
        "garbage",
        "",
        @bare
      ]

      assert {[%{msg_type: 9}], _groups, _} = decode(lines, bare_sentences: true)
    end

    test "lines that are not bare VDM or VDO sentences are left alone" do
      lines = ["", "garbage", "$GPGLL,5133.81,N,00042.25,W*75", "!FOO,1,1,,B,xx,0*00"]

      assert {[], groups, _} = decode(lines, bare_sentences: true)
      assert groups == %{}
    end

    test "a trailing LF is accepted, as it is for tagged lines" do
      assert {[%{msg_type: 9}], _groups, _} = decode([@bare <> "\n"], bare_sentences: true)
    end
  end
end
