defmodule ExAIS.Type21NameExtensionTest do
  @moduledoc """
  Type 21 (Aid-to-Navigation report) may end with a name extension of 0, 6, 12, ... 84 bits
  (up to 14 characters), followed by spare bits to reach a byte boundary, so the message is 272
  to 360 bits (ITU-R M.1371-6 Table 79). 272 bits plus a full extension needs 4 spare bits, so
  the longest valid tail after the flags is 88 bits; the decoder also accepts 6 spare bits.
  `assembled_name` is the 20 character name followed by the extension.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Data.NMEA
  alias ExAIS.Test.AisBits

  @name "STREAM MOORING"
  @letters "ABCDEFGHIJKLMN"

  # The six-bit value of an ASCII character (`@`, `A`..`Z` are 0..26; digits and space as is).
  defp six(char) when char >= 64, do: char - 64
  defp six(char), do: char

  defp text(string, length) do
    padded = String.to_charlist(string) ++ List.duplicate(?@, length - String.length(string))
    for c <- padded, do: {6, six(c)}
  end

  # A type 21 message with `extension` after the four flags and `spare` bits (zero unless
  # `spare_value` says otherwise; -1 is all ones) after that.
  defp message(extension, spare, spare_value \\ 0) do
    [
      {6, 21},
      {2, 0},
      {30, 992_351_056},
      {5, 1},
      text(@name, 20),
      {1, 1},
      {28, -73_440_000},
      {27, 22_680_000},
      {9, 10},
      {9, 10},
      {6, 3},
      {6, 3},
      {4, 7},
      {6, 30},
      {1, 0},
      {8, 0},
      {1, 1},
      {1, 0},
      {1, 0},
      {1, 0},
      text(extension, String.length(extension)),
      {spare, spare_value}
    ]
    |> List.flatten()
    |> AisBits.build()
  end

  describe "name extensions of every length and spare padding" do
    for length <- [0, 1, 2, 12, 13, 14], spare <- [0, 2, 4, 6] do
      test "#{length} characters with #{spare} spare bits" do
        extension = String.slice(@letters, 0, unquote(length))
        {payload, fill} = message(extension, unquote(spare))

        assert {:ok, attr} = Ais.parse(payload, fill)
        assert attr.name_extension == extension
        assert attr.assembled_name == @name <> extension
        assert attr.mmsi == "992351056"
        assert attr.raim_flag == 1
        assert attr.spare == 0
      end
    end
  end

  describe "spare bits and oversized tails" do
    test "non-zero spare bits after a full extension are never read as text" do
      extension = String.slice(@letters, 0, 14)
      {payload, fill} = message(extension, 6, -1)

      assert {:ok, attr} = Ais.parse(payload, fill)
      assert attr.name_extension == extension
    end

    test "a tail longer than 90 bits is not read as an extension" do
      # 15 characters and a spare bit: 91 bits after the flags, which is beyond even the lenient 90 bit limit.
      {payload, fill} = message(String.slice(@letters, 0, 14) <> "A", 1)

      assert {:ok, attr} = Ais.parse(payload, fill)
      assert attr.name_extension == ""
      assert attr.assembled_name == @name
    end
  end

  describe "sentences pyais 3.3.1 decodes with the same extension" do
    # Tails of 24, 76, 88 and 84 bits; pyais gives the same extension.
    for {sentence, extension} <- [
          {"!AIVDM,1,1,,A,E>jHCD0ab92PVh6WWa4W3P00000KWnD0:l8p0:1@HKg023Sp<@,4*24", "NO 1"},
          {"!AIVDM,1,1,,A,E>jHCD0ab92PVh6WWa4W3P00000KWnD0:l8p0:1@HKg0255iC5QH0j0DTh,0*58",
           "TWELVE CHARS"},
          {"!AIVDM,1,1,,A,E>jHCD0ab92PVh6WWa4W3P00000KWnD0:l8p0:1@HKg021SmDU1AC`0j0DTh,4*17",
           "FOURTEEN CHARS"},
          {"!AIVDM,1,1,,A,E>jHCD0ab92PVh6WWa4W3P00000KWnD0:l8p0:1@HKg021SmDU1AC`0j0DTh,0*13",
           "FOURTEEN CHARS"}
        ] do
      test "#{extension} (#{sentence})" do
        {:ok, s} = NMEA.parse(unquote(sentence))
        assert {:ok, attr} = Ais.parse(s.payload, s.padding)

        assert attr.name_extension == unquote(extension)
        assert attr.assembled_name == "STREAM MOORING" <> unquote(extension)
      end
    end
  end

  test "a type 21 with no extension has an empty one" do
    {:ok, s} = NMEA.parse("!AIVDM,1,1,,A,E>jHCD0ab92PVh6WWa4W3P00000KWnD0:l8p0:1@HKg020,4*78")

    assert {:ok, %{name_extension: "", assembled_name: "STREAM MOORING"}} =
             Ais.parse(s.payload, s.padding)
  end
end
