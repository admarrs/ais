defmodule ExAIS.Decoder.Core do
  @moduledoc false
  # The pure decoding pipeline behind `ExAIS.Decoder`: lines in, decoded maps out, no processes.
  # `ExAIS.Decoder` delegates its public functions here and documents them.

  require Logger
  import Bitwise

  alias ExAIS.Data.Ais
  alias ExAIS.Data.Fragments
  alias ExAIS.Data.Line
  alias ExAIS.Data.NMEA

  @regex ~r/^\\[A-Za-z]:[^\\,*]+(?:,[A-Za-z]:[^\\,*]+)*\*[A-Fa-f0-9]{2}\\!((?:AB|AD|AI|AN|AR|AS|AT|AX|BS|SA)VD[MO]),[^
  *]+\*[A-Fa-f0-9]{2}$/

  # Fields some receivers add after the checksum (`*5B,s36310,d-081,T59.01777335`, receiver
  # metadata that is not part of the message). A suffix that could start another sentence or tag
  # block (`!`, `$`, a backslash, `*`) is not accepted, so two sentences on one line are still
  # dropped, not half decoded.
  @trailing_fields ~r/^(.*\*[A-Fa-f0-9]{2}),[^*!$\\\r\n]*$/s

  # The sentence of a line, or `nil`. A line that fits the pattern is matched as it is. One that
  # does not, and starts like a tagged line (the pattern needs the leading backslash), is retried
  # without fields after its checksum, so a normal line pays nothing and a garbage line almost
  # nothing.
  defp match_sentence(msg) do
    case Regex.run(@regex, msg) do
      nil -> retry_without_trailing_fields(msg)
      matched -> matched
    end
  end

  defp retry_without_trailing_fields(<<"\\", _::binary>> = msg) do
    with [head] <- Regex.run(@trailing_fields, msg, capture: :all_but_first),
         do: Regex.run(@regex, head)
  end

  defp retry_without_trailing_fields(_msg), do: nil

  # How far, in microseconds, bare line stamps may run ahead of the clock
  @max_stamp_lead 10_000_000

  # A sentence without a tag block gets the receive time as its `c:` tag, which is what a tag block
  # with an unrecognised `c:` value already means, so downstream code always sees a `:timestamp`.
  # The time has microsecond resolution (the 16 digit `c:` form) and is strictly later than the
  # one before it in the same read, so consumers that order messages by time, or drop one that is
  # not later than the last they saw, still see the lines in the order they arrived.
  #
  # Returns the stamped lines and the last time used, so a caller that reads in order (the
  # decoder process) can carry it into the next read.
  def stamp_bare_sentences(msgs, last \\ 0) do
    Enum.map_reduce(msgs, last, fn
      <<"!", _::binary>> = sentence, last ->
        now = System.os_time(:microsecond)
        # Keep increasing past the clock during a burst, but not for long: if the clock has
        # been stepped back, follow it instead of freezing until it catches up.
        time = if last >= now and last - now < @max_stamp_lead, do: last + 1, else: now
        {"\\c:#{time}*00\\" <> sentence, time}

      other, last ->
        {other, last}
    end)
  end

  def decode_messages(msgs, state, msg_types) do
    {decoded, groups, latest, _cache} = decode_lines(msgs, state, msg_types)
    {decoded, groups, latest}
  end

  # `decode_messages/3` that also takes the `c:` time cache in `state[:time_cache]` and returns the
  # new one, for a caller that decodes a feed in short reads and would otherwise start every read
  # with an empty cache, parsing the same time again for every line.
  @doc false
  def decode_lines(msgs, state, msg_types) do
    msgs = if state[:bare_sentences], do: elem(stamp_bare_sentences(msgs), 0), else: msgs

    opts = [
      strict: state[:strict] == true,
      text_padding: Ais.text_padding!(Map.get(state, :text_padding, :join))
    ]

    # One pass: the groups, the latest time and the last `c:` time seen travel with the list, and
    # a line that decodes to nothing is never added to it.
    {decoded, groups, latest, cache} =
      Enum.reduce(
        msgs,
        {[], state[:groups], state[:latest], state[:time_cache]},
        fn msg, {out, g, l, cache} ->
          case decode_line(msg, g, l, cache, msg_types, opts) do
            {nil, g, l, cache} -> {out, g, l, cache}
            {decoded, g, l, cache} -> {[decoded | out], g, l, cache}
          end
        end
      )

    {:lists.reverse(decoded), groups, latest, cache}
  end

  # `latest` is a `DateTime` by contract. If it is not, the general path decides what happens (it
  # drops the line and logs), exactly as it always did.
  defp fast_decode(msg, %DateTime{}, cache, msg_types, opts),
    do: Line.decode(msg, msg_types, opts, cache)

  defp fast_decode(_msg, _latest, cache, _msg_types, _opts), do: {:slow, cache}

  defp decode_line(msg, groups, latest, cache, msg_types, opts) do
    msg = trim_line_end(msg)

    case fast_decode(msg, latest, cache, msg_types, opts) do
      {{:ok, decoded}, cache} ->
        {decoded, groups, update_latest(latest, decoded), cache}

      {:error, cache} ->
        {nil, groups, latest, cache}

      {:slow, cache} ->
        {decoded, %{groups: groups, latest: latest}} =
          decode_message_general(msg, groups, latest, msg_types, opts)

        {decoded, groups, latest, cache}
    end
  end

  # Decoding runs inside a task, so an exception that escapes here loses every message in the
  # batch. A line that raises is dropped and logged instead, like a line that fails its
  # checksum. The state is immutable, so the groups are exactly as they were before the line.
  def decode_message(msg, %{groups: groups, latest: latest}, msg_types, opts \\ []) do
    {decoded, groups, latest, _cache} = decode_line(msg, groups, latest, nil, msg_types, opts)
    {decoded, %{groups: groups, latest: latest}}
  end

  # The general path, and the reference any faster path must agree with line for line.
  @doc false
  def decode_message_general(msg, groups, latest, msg_types, opts) do
    msg = trim_line_end(msg)

    with [sentence | _] <- match_sentence(msg),
         {:ok, parts} when parts != [] <- check_sum(sentence) do
      process_sentence_parts(parts, groups, latest, msg_types, opts)
    else
      _ -> {nil, %{groups: groups, latest: latest}}
    end
  rescue
    exception ->
      Logger.error(
        "decoder dropped a line: #{banner(exception)} " <>
          "line: #{inspect(msg, limit: 5, printable_limit: 120)}\n" <>
          format_frames(__STACKTRACE__)
      )

      {nil, %{groups: groups, latest: latest}}
  end

  # NMEA sentences end in <CR><LF> (IEC 61162-1) and the line pattern ends in `$`, which accepts
  # a final LF but not a CR. Strip trailing CR and LF only; other whitespace stays significant.
  defp trim_line_end(line) when is_binary(line) do
    size = byte_size(line)

    if size > 0 and :binary.last(line) in [?\r, ?\n] do
      line |> binary_part(0, size - 1) |> trim_line_end()
    else
      line
    end
  end

  defp trim_line_end(other), do: other

  defp process_sentence_parts(parts, groups, latest, msg_types, opts) do
    parts = normalize_parts(parts)

    cond do
      group_message?(parts) ->
        handle_group_message(parts, groups, latest, msg_types, opts)

      multi_sentence?(parts) ->
        handle_multi_sentence(parts, groups, latest, msg_types, opts)

      true ->
        handle_single_message(parts, groups, latest, msg_types, opts)
    end
  end

  defp normalize_parts(parts) do
    if Regex.match?(~r/!(?:AB|AD|AI|AN|AR|AS|AT|AX|BS|SA)VD[MO]/, Enum.at(parts, 0, "")) do
      Enum.drop(parts, 1)
    else
      parts
    end
  end

  # A `g:` tag-block group is only honoured when its value is well formed and spans more than
  # one sentence. A malformed `g:` is ignored (as pyais does) and the sentence is handled from
  # its NMEA fields; a group of size 1 is just a single-sentence message.
  defp group_message?(parts) do
    # The last g: wins, as it does in decode_tags/1 (and so in process_group/3).
    case Regex.scan(~r/,g:([^,*]*)/, Enum.at(parts, 0)) do
      [] ->
        false

      matches ->
        match?(
          {:ok, _num, size, _id} when size > 1,
          matches |> List.last() |> Enum.at(1) |> parse_group()
        )
    end
  end

  # `g:` is `sentence number - group size - group id`. The number and size are positive
  # integers with number <= size; the id is an opaque, non-empty string.
  defp parse_group(value) when is_binary(value) do
    with [number, size, id] when id != "" <- String.split(value, "-"),
         {:ok, number} <- positive_integer(number),
         {:ok, size} <- positive_integer(size),
         true <- number <= size do
      {:ok, number, size, id}
    else
      _ -> :error
    end
  end

  defp parse_group(_value), do: :error

  defp positive_integer(<<digit, _::binary>> = string) when digit in ?0..?9 do
    case Integer.parse(string) do
      {integer, ""} when integer > 0 -> {:ok, integer}
      _ -> :error
    end
  end

  defp positive_integer(_string), do: :error

  defp multi_sentence?(parts) do
    nmea = Enum.at(parts, 1, "")

    case NMEA.parse(nmea) do
      {:ok, %{total: total}} -> total != "1"
      _ -> false
    end
  end

  defp handle_group_message(parts, groups, latest, msg_types, opts) do
    {decoded, new_groups} = process_group(parts, groups, msg_types, opts)

    if decoded do
      {decoded, %{groups: new_groups, latest: update_latest(latest, decoded)}}
    else
      {nil, %{groups: new_groups, latest: latest}}
    end
  end

  defp handle_single_message(parts, groups, latest, msg_types, opts) do
    decoded = decode_parts(parts, msg_types, opts)
    {decoded, %{groups: groups, latest: update_latest(latest, decoded)}}
  end

  # Standard NMEA multi-sentence messages (no `g:` tag-block grouping). Fragment counters
  # are validated and the fragments held by `ExAIS.Data.Fragments`; this function only
  # decides which fragments belong together and what to do with the group.
  defp handle_multi_sentence([tag_str, nmea_str], groups, latest, msg_types, opts) do
    with {:ok, %{current: current, total: total, payload: payload, padding: padding} = parsed} <-
           NMEA.parse(nmea_str),
         {:ok, number, total} <- Fragments.position(current, total) do
      tags = decode_tags(tag_str)
      provider = Map.get(tags, :s, "unknown")

      # The sequential identifier is a short rolling value, so it only identifies a message
      # within one provider, talker/formatter and channel.
      group_key = {parsed.talker, parsed.formatter, parsed.channel, parsed.sequential}

      fragment = %{number: number, total: total, payload: payload, padding: padding}
      entry = get_in(groups, [Access.key(provider, %{}), group_key])

      case Fragments.add(entry && entry.fragments, fragment) do
        {:started, fragments} ->
          entry = %{tag: tags, fragments: fragments, time: DateTime.now!("Etc/UTC")}
          pending(groups, latest, provider, group_key, entry)

        {:added, fragments} ->
          pending(groups, latest, provider, group_key, %{entry | fragments: fragments})

        {:complete, combined, final_padding} ->
          new_groups = remove_provider_group(groups, provider, group_key)
          synthetic_nmea = build_synthetic_nmea(%{parsed | padding: final_padding}, combined)

          case decode_nmea(synthetic_nmea, msg_types, opts) do
            {:ok, decoded} ->
              merged = Map.merge(entry.tag, decoded)
              {merged, %{groups: new_groups, latest: update_latest(latest, merged)}}

            _ ->
              {nil, %{groups: new_groups, latest: latest}}
          end

        :discard ->
          {nil, %{groups: remove_provider_group(groups, provider, group_key), latest: latest}}

        unchanged when unchanged in [:duplicate, :ignore] ->
          {nil, %{groups: groups, latest: latest}}
      end
    else
      _ -> {nil, %{groups: groups, latest: latest}}
    end
  end

  defp handle_multi_sentence(_parts, groups, latest, _msg_types, _opts) do
    {nil, %{groups: groups, latest: latest}}
  end

  defp pending(groups, latest, provider, group_key, entry) do
    {nil, %{groups: update_provider_group(groups, provider, group_key, entry), latest: latest}}
  end

  defp update_latest(latest, nil), do: latest
  defp update_latest(latest, %{timestamp: nil}), do: latest

  defp update_latest(latest, decoded) do
    if decoded[:timestamp] do
      case DateTime.compare(decoded[:timestamp], latest) do
        :gt -> decoded[:timestamp]
        _ -> latest
      end
    else
      latest
    end
  end

  defp build_synthetic_nmea(parsed, combined_payload) do
    %{
      channel: channel,
      formatter: formatter,
      padding: padding,
      sequential: sequential,
      talker: talker
    } = parsed

    body =
      "#{talker}#{formatter},1,1,#{sequential},#{channel},#{combined_payload},#{padding}"

    checksum = calc_checksum(String.slice(body, 1..-1//1))
    "#{body}*#{checksum}"
  end

  def process_group(parts, groups, msg_types, opts \\ []) do
    tags = decode_tags(Enum.at(parts, 0))

    case parse_group(tags[:g]) do
      {:ok, 1, _size, id} -> process_first_message(parts, groups, tags, id)
      {:ok, size, size, id} -> process_last_message(parts, groups, tags, id, msg_types, opts)
      {:ok, _num, _size, id} -> process_middle_message(parts, groups, tags, id)
      :error -> {nil, groups}
    end
  end

  # Handles the first message in a group sequence
  defp process_first_message(parts, groups, tags, id) do
    case get_valid_msg(Enum.at(parts, 1)) do
      nil ->
        {nil, groups}

      msg ->
        group_entry = %{tag: tags, msg: msg, time: DateTime.now!("Etc/UTC")}
        new_groups = update_provider_group(groups, tags[:p], id, group_entry)
        {nil, new_groups}
    end
  end

  # Handles the last message in a group sequence
  defp process_last_message(parts, groups, tags, id, msg_types, opts) do
    provider_groups = Map.get(groups, tags[:p], %{})

    with {:group, group} when not is_nil(group) <- {:group, provider_groups[id]},
         true <- nmea_checksum(Enum.at(parts, 1)),
         {:msg_frag, msg_frag} when not is_nil(msg_frag) <-
           {:msg_frag, get_valid_msg(Enum.at(parts, 1))} do
      complete_group_message(group, msg_frag, groups, provider_groups, tags, id, msg_types, opts)
    else
      _ -> {nil, groups}
    end
  end

  # Completes a group message by merging fragments and decoding
  defp complete_group_message(
         group,
         msg_frag,
         groups,
         _provider_groups,
         tags,
         id,
         msg_types,
         opts
       ) do
    new_msg = merge_fragment(group[:msg], msg_frag)
    new_groups = remove_provider_group(groups, tags[:p], id)

    case decode_nmea(new_msg, msg_types, opts) do
      {:ok, data} ->
        {Map.merge(group[:tag], data), new_groups}

      {:error, _} ->
        {nil, new_groups}
    end
  end

  # Handles intermediate messages in a group sequence
  defp process_middle_message(parts, groups, tags, id) do
    provider_groups = Map.get(groups, tags[:p], %{})

    with {:group, group} when not is_nil(group) <- {:group, provider_groups[id]},
         true <- nmea_checksum(Enum.at(parts, 1)),
         {:msg_frag, msg_frag} when not is_nil(msg_frag) <-
           {:msg_frag, get_valid_msg(Enum.at(parts, 1))} do
      new_msg = merge_fragment(group[:msg], msg_frag)
      updated_group = %{group | msg: new_msg}
      new_groups = update_provider_group(groups, tags[:p], id, updated_group)
      {nil, new_groups}
    else
      _ -> {nil, groups}
    end
  end

  # Helper to update a specific group for a provider
  defp update_provider_group(groups, provider, group_id, group_data) do
    provider_groups = Map.get(groups, provider, %{})
    new_provider_groups = Map.put(provider_groups, group_id, group_data)
    Map.put(groups, provider, new_provider_groups)
  end

  # Helper to remove a specific group for a provider
  defp remove_provider_group(groups, provider, group_id) do
    provider_groups = Map.get(groups, provider, %{})
    {_, new_provider_groups} = Map.pop(provider_groups, group_id)
    Map.put(groups, provider, new_provider_groups)
  end

  def prune_groups(groups) do
    # With nothing pending there is nothing to drop, and the result is the same map.
    if Enum.all?(groups, fn {_provider, pending} -> map_size(pending) == 0 end),
      do: groups,
      else: prune_pending(groups)
  end

  defp prune_pending(groups) do
    now = DateTime.now!("Etc/UTC")

    groups
    |> Enum.map(fn {provider, grps} ->
      new_grps =
        grps
        |> Enum.filter(fn {_, v} -> DateTime.diff(now, v[:time]) < 30 end)
        |> Enum.into(%{})

      {provider, new_grps}
    end)
    |> Enum.into(%{})
  end

  defp merge_fragment(msg, frag) do
    [msg_0, _msg_1, msg_2, msg_3, msg_4, msg_5, _msg_6] = String.split(msg, ",")
    [_frag_0, _frag_1, _frag_2, _frag_3, _frag_4, frag_5, _frag_6] = String.split(frag, ",")

    # reset total number of messages to 1
    [msg_0, "1", msg_2, msg_3, msg_4, msg_5 <> frag_5, "0"]
    |> Enum.join(",")
    |> append_checksum()
  end

  defp append_checksum(str) do
    checksum = calc_checksum(str)
    str <> "*" <> checksum
  end

  defp get_valid_msg(sentence) do
    with true <- nmea_checksum(sentence),
         [msg, _chk] <- String.split(sentence, "*") do
      msg
    else
      _ -> nil
    end
  end

  defp decode_parts(parts, msg_types, opts) do
    with tags <- decode_tags(Enum.at(parts, 0)),
         {:ok, message} <- decode_nmea(Enum.at(parts, 1), msg_types, opts) do
      Map.merge(tags, message)
    else
      _ -> nil
    end
  end

  #
  # Convert tag string to map of tag values converting
  # timestamp to DateTime e.g.:
  #
  # decode_tags("s:terrestrial,c:1682853592*54") ->
  #    %{"c" => ~U[2023-04-30 11:19:52Z], "s" => "terrestrial"}
  #
  def decode_tags(tag_str) do
    # Remove the checksum part before parsing
    tag_str
    |> String.split("*")
    |> List.first()
    |> String.split(",")
    |> Enum.reduce(%{}, fn x, acc ->
      Map.merge(acc, decode_tag(String.split(x, ":", parts: 2)))
    end)
  end

  defp decode_tag(["p", val]), do: %{p: val}
  defp decode_tag(["g", val]), do: %{g: val}
  defp decode_tag(["s", val]), do: %{s: val}

  # 10 characters are Unix seconds and 16 are Unix microseconds. Any other value, or one that
  # is not an integer, keeps the raw `:c` and uses the receive time. This must not raise: tags
  # are parsed inside the decode task, so a raise loses every message in the batch.
  defp decode_tag(["c", val]),
    do: %{c: val, timestamp: tag_timestamp(val) || DateTime.now!("Etc/UTC")}

  defp decode_tag(["q", val]), do: %{q: val}
  defp decode_tag(["t", val]), do: %{t: val}
  defp decode_tag(["d", val]), do: %{d: val}
  defp decode_tag(["n", val]), do: %{n: val}
  defp decode_tag(["r", val]), do: %{r: val}
  defp decode_tag(_), do: %{}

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

  def decode_nmea(str, msg_types, opts \\ []) do
    {state, sentence} = NMEA.parse(str)

    try do
      cond do
        state == :error ->
          {:error, sentence}

        sentence[:total] == "1" ->
          {state, attributes} = Ais.parse(sentence.payload, sentence.padding, msg_types, opts)

          sentence = Map.merge(attributes, sentence)

          if state != :ok do
            {:error, {state, sentence}}
          else
            {state, sentence}
          end

        true ->
          {:error, {:incomplete, sentence}}
      end
    rescue
      e ->
        Logger.error("error decoding NMEA #{inspect(state)} #{inspect(sentence)} #{inspect(e)}")
        {:error, sentence}
    end
  end

  defp check_sum(sentence) do
    parts = Enum.drop(String.split(sentence, "\\"), 1)
    # Don't checksum the tags, we may have added our own tags
    case Enum.reduce(Enum.drop(parts, 1), true, fn x, acc -> nmea_checksum(x) || acc end) do
      true -> {:ok, parts}
      _ -> {:fail, parts}
    end
  end

  # Calculate NMEA checksum for sentence, sentence & checksum separated by *:
  # e.g.
  #   g:1-2-3244010,s:terrestrial,c:1682716530*10
  #  !AIVDM,2,1,0,B,53`lOt8000010W;WCD0m=AR37D0000000000000i0@721vP0004Sm51DQ0C@,0*32
  #
  # If sentence starts with !AIVDM, drop the ! before calculating checksum
  def nmea_checksum(x) do
    fields = String.split(x, ",")

    try do
      [z, chk] = String.split(Enum.at(fields, 6), "*")

      sum =
        calc_checksum(String.slice(Enum.join(Enum.take(fields, 6), ",") <> "," <> z, 1..-1//1))

      sum == chk
    rescue
      _e ->
        false
    end
  end

  defp calc_checksum(x) do
    chk =
      Integer.to_string(
        for <<x <- String.replace(x, "!", "")>>, reduce: 0 do
          acc -> bxor(acc, x)
        end,
        16
      )

    if String.length(chk) == 1 do
      "0" <> chk
    else
      chk
    end
  end

  # The banner of KeyError, MatchError and friends inspects the offending term, so cap it too.
  defp banner(exception), do: :error |> Exception.format_banner(exception) |> String.slice(0, 300)

  # The first frames only, with arities: a frame holds the call arguments, which would put the
  # whole raw line into the log again.
  defp format_frames(stacktrace) do
    stacktrace
    |> Enum.take(3)
    |> Enum.map(fn
      {module, function, args, location} when is_list(args) ->
        {module, function, length(args), location}

      frame ->
        frame
    end)
    |> Exception.format_stacktrace()
  end
end
