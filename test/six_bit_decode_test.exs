defmodule ExAIS.SixBitDecodeTest do
  @moduledoc """
  `SixBit.decode/1` reads a payload four characters at a time. For every input it must return
  the bits the character-by-character route returns, and raise the same error where that raises.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.SixBit

  # The original route: code points through `to_charlist/1`, one character at a time.
  defp reference(binary), do: binary |> to_charlist() |> SixBit.decode()

  defp outcome(fun) do
    {:ok, fun.()}
  rescue
    exception -> {:raised, exception.__struct__}
  end

  test "agrees with the character-by-character route for every length of ASCII payload" do
    :rand.seed(:exsss, {7, 8, 9})

    for length <- 0..130, _ <- 1..20 do
      payload = for _ <- 1..length//1, into: "", do: <<:rand.uniform(128) - 1>>
      assert SixBit.decode(payload) == reference(payload)
    end
  end

  test "agrees on valid payloads of every length" do
    :rand.seed(:exsss, {3, 2, 1})

    for length <- 0..130, _ <- 1..20 do
      payload = for _ <- 1..length//1, into: "", do: <<47 + :rand.uniform(73)>>
      assert SixBit.decode(payload) == reference(payload)
    end
  end

  test "agrees at the edges of the armoured range, in every position of an eight byte step" do
    for edge <- [0, 47, 48, 87, 88, 119, 120, 127], position <- 0..16 do
      payload = String.duplicate("A", position) <> <<edge>> <> String.duplicate("w", 9)
      assert SixBit.decode(payload) == reference(payload)
    end
  end

  test "agrees on every single ASCII character" do
    for char <- 0..127 do
      payload = <<char>>
      assert SixBit.decode(payload) == reference(payload)
    end
  end

  test "agrees on the whole six-bit alphabet in every alignment" do
    alphabet =
      for c <- ~c"0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvw",
          into: "",
          do: <<c>>

    for offset <- 0..3, length <- 0..(byte_size(alphabet) - offset) do
      payload = binary_part(alphabet, offset, length)
      assert SixBit.decode(payload) == reference(payload)
    end
  end

  test "non-ASCII and invalid UTF-8 take the original route and give its result or its error" do
    :rand.seed(:exsss, {1, 1, 1})

    for _ <- 1..500 do
      length = :rand.uniform(40)
      payload = for _ <- 1..length, into: "", do: <<:rand.uniform(256) - 1>>
      assert outcome(fn -> SixBit.decode(payload) end) == outcome(fn -> reference(payload) end)
    end

    for payload <- ["é", "14eGé", "abcdé", "é14eG", <<255>>, "14eG" <> <<200>>, <<0xC3>>] do
      assert outcome(fn -> SixBit.decode(payload) end) == outcome(fn -> reference(payload) end)
    end
  end

  test "keeps the documented result" do
    assert SixBit.decode("14eG") == <<4, 75, 87>>
    assert SixBit.decode(~c"14eG") == <<4, 75, 87>>
  end
end
