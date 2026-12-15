defmodule ExAIS.Data.SixBit do
  @moduledoc """
  Six-bit ASCII decoder.
  """

  @doc """
  ## Example
      iex> SixBit.decode(~c"14eG")
      <<4, 75, 87>>
  """
  @spec decode(binary() | maybe_improper_list()) :: bitstring()
  def decode(string) when is_binary(string) do
    # ASCII payloads (every valid one) are read byte by byte. `to_charlist/1` reads UTF-8 code
    # points instead, so a payload with a byte above 127 takes the original route to keep its
    # result (and its error for invalid UTF-8) exactly as it was.
    case decode_ascii(string, <<>>) do
      :non_ascii -> string |> to_charlist() |> decode()
      bits -> bits
    end
  end

  def decode(list) when is_list(list) do
    Enum.map(list, &convert/1)
    |> :erlang.list_to_bitstring()
  end

  # Eight characters at a time, then four, so the accumulator is appended to once per 48 bits.
  defp decode_ascii(<<a, b, c, d, e, f, g, h, rest::binary>>, acc)
       when a < 128 and b < 128 and c < 128 and d < 128 and e < 128 and f < 128 and g < 128 and
              h < 128 do
    decode_ascii(
      rest,
      <<acc::bitstring, six(a)::6, six(b)::6, six(c)::6, six(d)::6, six(e)::6, six(f)::6,
        six(g)::6, six(h)::6>>
    )
  end

  defp decode_ascii(<<a, b, c, d, rest::binary>>, acc)
       when a < 128 and b < 128 and c < 128 and d < 128 do
    decode_ascii(rest, <<acc::bitstring, six(a)::6, six(b)::6, six(c)::6, six(d)::6>>)
  end

  defp decode_ascii(<<a, rest::binary>>, acc) when a < 128,
    do: decode_ascii(rest, <<acc::bitstring, six(a)::6>>)

  defp decode_ascii(<<>>, acc), do: acc
  defp decode_ascii(_non_ascii, _acc), do: :non_ascii

  @compile {:inline, six: 1}

  # The same arithmetic as `convert/1`; the 6 bit field truncates out-of-range values alike.
  defp six(char) when char - 48 > 40, do: char - 56
  defp six(char), do: char - 48

  @doc """
  Converts a single character.
  ## Examples
      iex> SixBit.convert(0)
      <<16::size(6)>>
      iex> SixBit.convert(1)
      <<17::size(6)>>
  """
  @spec convert(integer()) :: <<_::6>>
  def convert(char) do
    char6bit = if char - 48 > 40, do: char - 56, else: char - 48
    <<char6bit::size(6)>>
  end

  @text_padding_key :ex_ais_text_padding

  @doc """
  Converts a 6bit value to a 8bit ASCII string, with the `@` handling of the current text mode.

  The mode is `:join` (the default): every `@` is removed and the pieces are joined, so
  `AB@CD` is `"ABCD"`. `ExAIS.Data.Ais.parse/4` sets it to `:end` for the `text_padding: :end`
  option. Use `get_string/3` to choose a mode explicitly.

  ## Examples
      iex> SixBit.get_string(1584874876404, 42)
      "WDA9674"
      iex> SixBit.get_string(276724096922795722993303089619927040, 120)
      "MT.MITCHELL"
  """
  @spec get_string(integer(), non_neg_integer()) :: binary()
  def get_string(value, length),
    do: get_string(value, length, Process.get(@text_padding_key, :join))

  @doc """
  Converts a 6bit value to a 8bit ASCII string, choosing what `@` means.

  `@` is the padding character. With `:join` every `@` is removed and the pieces are joined.
  With `:end` the string ends at the first `@` after its text (ITU-R M.1371-6 Annex 8 puts
  unused characters at the end of the string), and anything after it is dropped. Some senders
  pad on the left, so with `:end` leading `@` are skipped first.

  ## Examples
      iex> SixBit.get_string(0b000001_000010_000000_000011, 24, :join)
      "ABC"
      iex> SixBit.get_string(0b000001_000010_000000_000011, 24, :end)
      "AB"
      iex> SixBit.get_string(0b000000_000000_000001_000010, 24, :end)
      "AB"
  """
  @spec get_string(integer(), non_neg_integer(), :join | :end) :: binary()
  def get_string(value, length, :join), do: value |> characters(length) |> String.replace("@", "")

  def get_string(value, length, :end) do
    value
    |> characters(length)
    |> String.trim_leading("@")
    |> String.split("@", parts: 2)
    |> hd()
  end

  @doc false
  # Runs `fun` with `mode` as the text mode of `get_string/2`, then restores the previous mode.
  # The mode is per process, so concurrent decoders do not affect each other.
  @spec with_text_padding(:join | :end, (-> result)) :: result when result: var
  def with_text_padding(mode, fun) when mode in [:join, :end] do
    # `:join` is what `get_string/2` does when nothing is set, so there is nothing to set and
    # nothing to restore. Only a mode already set to something else takes the general route.
    if mode == :join and Process.get(@text_padding_key) in [nil, :join],
      do: fun.(),
      else: with_mode(mode, fun)
  end

  defp with_mode(mode, fun) do
    previous = Process.put(@text_padding_key, mode)

    try do
      fun.()
    after
      if previous == nil,
        do: Process.delete(@text_padding_key),
        else: Process.put(@text_padding_key, previous)
    end
  end

  defp characters(value, length) do
    chunks(<<value::size(length)>>, 6)
    |> Enum.filter(fn x -> bit_size(x) == 6 end)
    |> Enum.map(&bitstring_to_binary/1)
    |> Enum.map_join(&get_character/1)
  end

  @doc """
  Converts a 6bit ASCII character (represented as an integer) to an 8bit ASCII character.
  ## Examples
      iex> SixBit.get_character(0)
      "@"
      iex> SixBit.get_character(48)
      "0"
      iex> SixBit.get_character(32)
      " "
  """
  @spec get_character(binary | maybe_improper_list(any, binary | []) | integer) :: binary
  def get_character(bitstring) when is_bitstring(bitstring) do
    value = :binary.decode_unsigned(bitstring)
    get_character(value)
  end

  def get_character(integer) when integer < 32 do
    get_character(integer + 64)
  end

  def get_character(integer) do
    List.to_string([integer])
  end

  defp chunks(binary, n) do
    do_chunks(binary, n, [])
  end

  defp do_chunks(binary, n, acc) when bit_size(binary) <= n do
    Enum.reverse([binary | acc])
  end

  defp do_chunks(binary, n, acc) do
    <<chunk::size(^n), rest::bitstring>> = binary
    do_chunks(rest, n, [<<chunk::size(n)>> | acc])
  end

  defp bitstring_to_binary(bitstring) when bit_size(bitstring) == 6 do
    <<(<<0::2>>)::bitstring, bitstring::bitstring>>
  end
end
