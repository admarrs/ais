defmodule ExAIS.Type21NameTest do
  @moduledoc """
  Type 21 keeps `aid_name` as the raw 120 bit integer of the name field and also returns the
  decoded text as `name`, the key types 5, 19 and 24 use. `assembled_name` is the name followed
  by the extension.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Test.AisBits

  # {payload, fill, name, name_extension}: real AtoN reports. The names are confirmed by pyais
  # 3.3.1; none of these reports carries an extension.
  @reports [
    {"E>jCfrv2`0c2h0W:0a2ah@@@@@@004WD>;2<H50hppN000", 4, "EPAVE ANTARES", ""},
    {"ENjHOBn67cRa@9T7Wb9P0000000?qlGd>h:hP1088;hP00", 4, "LOWER SHOOTS", ""},
    {"ENjAVEg18:?Q?`?b0a90SWW0P00035?V;h7wp108883P0", 0, "BPT_B_P_TARRAGONA", ""},
    {"E:9uR3@adQaP000000000000000K`@qd:gk<000000N00", 2, "SYCS", ""}
  ]

  for {payload, fill, name, extension} <- @reports do
    test "#{name}: name is the text and the raw integer is kept" do
      {:ok, attr} = Ais.parse(unquote(payload), unquote(fill))

      assert attr.name == unquote(name)
      assert attr.name_extension == unquote(extension)
      assert attr.assembled_name == unquote(name) <> unquote(extension)
      assert is_integer(attr.aid_name)
    end
  end

  # Six-bit codes of the characters used below: "A" is 1, "B" is 2, "C" is 3, "D" is 4,
  # "@" (padding) is 0.
  defp text(codes, width), do: {width, Enum.reduce(codes, 0, &(&2 * 64 + &1))}

  test "an extension is returned in name_extension and joined in assembled_name only" do
    # Name "AB" followed by 18 characters of "@" padding, 4 flag bits, then the extension "CD".
    name = text([1, 2] ++ List.duplicate(0, 18), 120)

    fields =
      [{6, 21}, {2, 0}, {30, 992_276_203}, {5, 1}, name, {1, 0}, {28, 0}, {27, 0}] ++
        [{9, 0}, {9, 0}, {6, 0}, {6, 0}, {4, 0}, {6, 60}, {1, 0}, {8, 0}] ++
        [{1, 0}, {1, 0}, {1, 0}, {1, 0}, text([3, 4], 12)]

    {payload, fill} = AisBits.build(fields)
    {:ok, attr} = Ais.parse(payload, fill)

    assert attr.name == "AB"
    assert attr.name_extension == "CD"
    assert attr.assembled_name == "ABCD"
  end
end
