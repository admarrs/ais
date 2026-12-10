defmodule ExAIS.TagTimestampTest do
  @moduledoc """
  The `c:` tag-block timestamp.

  A `c:` value of 10 characters is Unix seconds and one of 16 characters is Unix
  microseconds. Any other value keeps the raw `:c` and falls back to the receive time.
  A value that is not an integer must never raise, because the tags are parsed inside the
  decode task and a raise there loses every message in the batch.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @sentence "!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65"

  defp decode(lines) do
    {decoded, _groups, _latest} =
      Decoder.decode_messages(
        lines,
        %{groups: %{}, latest: DateTime.from_unix!(0)},
        Ais.all_msg_types()
      )

    decoded
  end

  defp line(c), do: "\\s:x,c:#{c}*00\\#{@sentence}"

  defp recent?(%DateTime{} = time), do: abs(DateTime.diff(DateTime.utc_now(), time)) < 5

  describe "valid values (unchanged)" do
    test "10 characters are Unix seconds" do
      assert %{c: "1782400298", timestamp: ~U[2026-06-25 15:11:38Z]} =
               Decoder.decode_tags("s:x,c:1782400298*00")
    end

    test "16 characters are Unix microseconds" do
      assert %{c: "1782400298123456", timestamp: ~U[2026-06-25 15:11:38.123456Z]} =
               Decoder.decode_tags("s:x,c:1782400298123456*00")
    end

    test "other lengths keep the raw value and use the receive time" do
      for value <- ["17824002981", "1782400298123"] do
        assert %{c: ^value, timestamp: time} = Decoder.decode_tags("c:#{value}*00")
        assert recent?(time)
      end
    end

    test "signed integers of the right length parse as before" do
      assert %{timestamp: ~U[1966-02-02 02:26:51Z]} = Decoder.decode_tags("c:-123456789*00")
      assert %{timestamp: ~U[1973-11-29 21:33:09Z]} = Decoder.decode_tags("c:+123456789*00")
    end

    test "a valid line decodes with its timestamp" do
      assert [%{timestamp: ~U[2026-06-25 15:11:38Z], msg_type: 9}] = decode([line("1782400298")])
    end
  end

  describe "malformed values" do
    for {name, value} <- [
          {"10 letters", "abcdefghij"},
          {"16 letters", "abcdefghijklmnop"},
          {"10 characters, digits then letters", "12345abcde"},
          {"16 characters, digits then letters", "1234567890abcdef"},
          {"10 characters with a decimal point", "1782400.98"},
          {"10 characters with a space", "1782 00298"}
        ] do
      test "#{name} does not raise and falls back to the receive time" do
        value = unquote(value)

        assert %{c: ^value, timestamp: time} = Decoder.decode_tags("s:x,c:#{value}*00")
        assert recent?(time)
      end

      test "#{name} does not lose the message" do
        assert [%{msg_type: 9, c: c, timestamp: time}] = decode([line(unquote(value))])
        assert c == unquote(value)
        assert recent?(time)
      end
    end

    test "a bad line does not lose the rest of the batch" do
      decoded = decode([line("1782400298"), line("abcdefghij"), line("1782400299")])

      assert length(decoded) == 3
      assert Enum.map(decoded, & &1.c) == ["1782400298", "abcdefghij", "1782400299"]
    end
  end
end
