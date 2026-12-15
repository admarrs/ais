defmodule ExAIS.Data.Line do
  @moduledoc false
  # The fast path for the line a feed is made of: a tag block followed by one complete VDM/VDO
  # sentence. It reads the line once with binary pattern matching, computes the checksum once, and
  # builds the decoded map directly, where the general path matches a regex twice, splits and joins
  # the line several times and parses the sentence three times.
  #
  # The contract is exactness: for the lines it accepts it returns exactly what the general path
  # in `ExAIS.Decoder.Core` returns. Anything it is not sure about (a `g:` group tag, a multi-sentence
  # message, unusual field counts, a bare sentence, any exception) is returned as `:slow` and
  # handled by the general path, which stays the reference.

  import Bitwise

  alias ExAIS.Data.Ais

  @type result :: {:ok, map()} | :error | :slow
  # The last `c:` value seen and its time: consecutive lines of a feed usually share one.
  @type cache :: {binary(), DateTime.t()} | nil

  @spec decode(binary(), [non_neg_integer()], keyword(), cache) :: {result, cache}
  def decode(<<"\\", rest::binary>>, msg_types, opts, cache) do
    with [tag_block, <<"!", _::binary>> = sentence] <- :binary.split(rest, "\\"),
         {:ok, tags, cache} <- tags(tag_block, cache),
         {:ok, nmea} <- sentence(sentence) do
      {finish(tags, nmea, msg_types, opts), cache}
    else
      _ -> {:slow, cache}
    end
  rescue
    _ -> {:slow, cache}
  end

  def decode(_line, _msg_types, _opts, cache), do: {:slow, cache}

  defp finish(tags, nmea, msg_types, opts) do
    case Ais.parse(nmea.payload, nmea.padding, msg_types, opts) do
      {:ok, attributes} -> {:ok, tags |> Map.merge(attributes) |> Map.merge(nmea)}
      _ -> :error
    end
  end

  # ---- sentence ------------------------------------------------------------------------------

  # `!AIVDM,1,1,,B,<payload>,<pad>*HH`: the single complete sentence of a talker/formatter the
  # decoder knows, with exactly six fields after the formatter and a correct checksum.
  defp sentence(<<"!", talker::binary-size(2), "VD", formatter, ",", _::binary>> = whole)
       when talker in ["AI", "AB", "BS", "AN"] and formatter in [?M, ?O] do
    star = byte_size(whole) - 3

    with <<"!", body::binary-size(star - 1), "*", c1, c2>> <- whole,
         # one pass: XOR of the body (the checksum covers everything between `!` and `*`) and the
         # positions of the commas; `\`, newline, space and `*` cannot occur in a body (the general
         # path's line pattern rejects a space, so a line with one is left to it)
         {:ok, sum, commas} <- scan(body, 0, 0, 0, []),
         true <- hex_digit(sum >>> 4) == c1 and hex_digit(sum &&& 15) == c2,
         # AIVDM|, total|current|sequential|channel|payload|padding: six commas
         [c_total, c_current, c_seq, c_channel, c_payload] <- tl_commas(commas),
         "1" <- binary_part(body, 6, c_total - 6) do
      {:ok,
       %{
         talker: <<"!", talker::binary>>,
         formatter: <<"VD", formatter>>,
         total: "1",
         current: slice(body, c_total + 1, c_current),
         sequential: slice(body, c_current + 1, c_seq),
         channel: slice(body, c_seq + 1, c_channel),
         payload: slice(body, c_channel + 1, c_payload),
         padding: slice(body, c_payload + 1, byte_size(body)),
         checksum: <<c1, c2>>
       }}
    else
      _ -> :slow
    end
  end

  defp sentence(_other), do: :slow

  defp slice(body, from, to), do: binary_part(body, from, to - from)

  # The first comma (after the formatter) is the 6th byte of an `AIVDM,` body; the five after it
  # separate the fields. Takes the positions newest first (as `scan/5` collects them) and returns them
  # in order, or :slow when there are not exactly six commas.
  defp tl_commas([e, d, c, b, a, 5]), do: [a, b, c, d, e]
  defp tl_commas(_), do: :slow

  defp scan(<<byte, rest::binary>>, i, acc, n, commas)
       when byte < 128 and byte != ?\\ and byte != ?\n and byte != ?* and byte != ?\s do
    if byte == ?, do
      if n >= 6, do: :slow, else: scan(rest, i + 1, bxor(acc, byte), n + 1, [i | commas])
    else
      scan(rest, i + 1, bxor(acc, byte), n, commas)
    end
  end

  defp scan(<<>>, _i, acc, _n, commas), do: {:ok, acc, commas}
  defp scan(_special, _i, _acc, _n, _commas), do: :slow

  defp hex_digit(n) when n < 10, do: ?0 + n
  defp hex_digit(n), do: ?A + n - 10

  defp hex?(c), do: c in ?0..?9 or c in ?A..?F or c in ?a..?f

  # ---- tag block -----------------------------------------------------------------------------

  # `s:name,c:1700000000*HH`: tags of the letters the decoder knows, each with a non-empty value,
  # ending in `*HH`. A `g:` tag is left to the general path, which handles groups.
  defp tags(block, cache), do: tags(block, %{}, cache)

  defp tags(<<letter, ":", rest::binary>>, acc, cache) when letter in ~c"pscqt" do
    {value, rest} = value(rest, 0)
    {acc, cache} = put(acc, letter, value, cache)

    case {value, rest} do
      {"", _} -> :slow
      {_, <<",", more::binary>>} -> tags(more, acc, cache)
      {_, <<"*", c1, c2>>} -> if hex?(c1) and hex?(c2), do: {:ok, acc, cache}, else: :slow
      _ -> :slow
    end
  end

  defp tags(_block, _acc, _cache), do: :slow

  # The value runs to the next `,` or `*`; a `\\` cannot occur (the line was split on it).
  defp value(binary, n), do: scan_value(binary, n, binary)

  # A `:` inside a value (`s:host:1`) is dropped by the general path, so it is left to it.
  defp scan_value(<<?:, _::binary>>, _n, _whole), do: {"", <<>>}

  # A `!` in a tag value is left to the general path too: where it spells a sentence start
  # (`!AIVDM`), that path takes the tag block for the sentence and drops the line.
  defp scan_value(<<?!, _::binary>>, _n, _whole), do: {"", <<>>}

  defp scan_value(<<c, _::binary>>, n, whole) when c in [?,, ?*],
    do: {binary_part(whole, 0, n), binary_part(whole, n, byte_size(whole) - n)}

  defp scan_value(<<_, rest::binary>>, n, whole), do: scan_value(rest, n + 1, whole)
  defp scan_value(<<>>, n, whole), do: {binary_part(whole, 0, n), <<>>}

  defp put(acc, ?p, v, cache), do: {Map.put(acc, :p, v), cache}
  defp put(acc, ?s, v, cache), do: {Map.put(acc, :s, v), cache}
  defp put(acc, ?q, v, cache), do: {Map.put(acc, :q, v), cache}
  defp put(acc, ?t, v, cache), do: {Map.put(acc, :t, v), cache}

  # The time of an unusable `c:` is the receive time, which is not worth caching.
  defp put(acc, ?c, v, {v, time} = cache),
    do: {acc |> Map.put(:c, v) |> Map.put(:timestamp, time), cache}

  defp put(acc, ?c, v, cache) do
    case tag_timestamp(v) do
      nil -> {acc |> Map.put(:c, v) |> Map.put(:timestamp, DateTime.now!("Etc/UTC")), cache}
      time -> {acc |> Map.put(:c, v) |> Map.put(:timestamp, time), {v, time}}
    end
  end

  # 10 digits are Unix seconds and 16 are Unix microseconds; anything else is the receive time.
  defp tag_timestamp(val) when byte_size(val) == 10, do: unix_time(val, :second)
  defp tag_timestamp(val) when byte_size(val) == 16, do: unix_time(val, :microsecond)
  defp tag_timestamp(_val), do: nil

  defp unix_time(val, unit) do
    with {integer, ""} <- Integer.parse(val),
         {:ok, time} <- DateTime.from_unix(integer, unit) do
      time
    else
      _ -> nil
    end
  end
end
