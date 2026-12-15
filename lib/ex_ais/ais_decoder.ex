defmodule ExAIS.Decoder do
  @moduledoc """
  Decodes AIS lines, either with pure functions (`decode_nmea/3`, `decode_message/4`,
  `decode_messages/3`) or with a `GenServer` that decodes a stream and passes the results to a
  processor of yours in batches.

  ## The decoder process

  Start it with a map of options (it is a child spec, so `{ExAIS.Decoder, opts}` works in a
  supervision tree) and send it lines:

      GenServer.cast(:my_decoder, {:decode, lines})   # do not wait
      GenServer.call(:my_decoder, {:decode, lines})   # returns :ok once the lines are accepted

  | Option | Required | Default | |
  |---|---|---|---|
  | `:name` | yes | | Registered name, used to send it lines |
  | `:processor` | yes | | Name or pid that receives `{:decoded, messages}` |
  | `:supervisor` | yes | | A `Task.Supervisor`; each read is decoded in a task under it |
  | `:batch_size` | yes | | Messages are passed on once more than this many are waiting |
  | `:msg_types` | no | all (1 to 27) | Only decode these message types |
  | `:bare_sentences` | no | `false` | Also decode lines with no tag block |
  | `:strict` | no | `false` | Drop malformed payloads, see `ExAIS.Data.Ais.parse/4` |

  The processor is called with `GenServer.call(processor, {:decoded, messages}, :infinity)` and
  must reply (any reply). `messages` is a list of decoded maps. The decoder waits for the reply, so
  a slow processor slows the decoder.

  There is no flush timer: messages are passed on when a read takes the number waiting past
  `:batch_size`, so a feed that goes quiet leaves its last messages waiting until more lines
  arrive.

  A message sent in several sentences is held until its last part arrives. A group whose parts
  are more than 30 seconds apart is dropped, and so is a later part that arrives before the first.

  A line that fails its checksum, is malformed or raises while decoding is dropped and the rest of
  the read is unaffected. A raise is logged.

  Lines are expected to start with a tag block (`\\s:source,c:1682853592*54\\!AIVDM,...`). Set
  `bare_sentences: true` to also accept bare VDM/VDO sentences (`!AIVDM,...`); they are decoded
  with the receive time as their `c:` tag (so `:timestamp`, and the decoder's `latest`, are the
  receive time) and the `"unknown"` provider. It is off by default.

  ## Times

  A decoded message can carry three things that look alike. They are unrelated:

  | Key | Type | Meaning |
  |---|---|---|
  | `:time_stamp` | integer 0-63 | The UTC second the sender says it took the position fix (types 1-3, 9, 18, 19, 21). It has no minute or date, so it cannot order messages. 60-63 are not times: not available, manual, estimated, inoperative. |
  | `:timestamp` | `DateTime` | When the line was received: the `c:` tag when it is a 10 digit (seconds) or 16 digit (microseconds) Unix time, otherwise the time the decoder saw the line. A tagged line with no `c:` tag has no `:timestamp` at all. |
  | `:c` | string | The raw `c:` tag as sent, or the receive time the decoder stamped. |

  What this guarantees about `:timestamp`, so consumers that order messages by it, or drop one
  that is not later than the last they saw for a vessel, know what to expect:

    * With `bare_sentences: true`, every bare line is stamped in microseconds, and each stamp is
      strictly later than the one before, across reads as well as within one, in the order the
      lines reached the decoder process. The stamps may run ahead of the clock during a burst
      (a few milliseconds per 10,000 lines), by at most 10 seconds; if the clock has been stepped
      back by more than that, stamping follows it. Calling `decode_messages/3` directly stamps
      from scratch each time, so the "across reads" part applies to the decoder process only.
    * A tagged line keeps the time its tag block gives it. The decoder does not make those
      unique: a receiver that stamps whole seconds gives all the lines of that second the same
      `:timestamp`. If your consumer needs strict ordering, the feed must send 16 digit times.
    * A message reassembled from several sentences carries the tags of its **first** sentence,
      so its `:timestamp` is when the first fragment arrived, not when the message was complete.
      A line that arrives between the fragments is emitted before the message but has a later
      `:timestamp`.

  What it does **not** guarantee: the order in which decoded messages reach the processor.
  Each read is decoded in its own task and results are added as the tasks finish, so a small
  read sent after a large one can be emitted first. The `:timestamp` of each message is still
  correct and in arrival order, so a consumer that needs order must sort by it. For the same
  reason the decoder's `latest` and `groups` are those of whichever task finished last: `latest`
  is not guaranteed to be the greatest `:timestamp` decoded, and a multi-sentence message split
  across two overlapping reads can be lost.

  Set `text_padding: :end` to end names, call signs and destinations at the first `@` instead of
  joining the pieces around it (`HAN KANG NO3@@@@@@B-` is then `HAN KANG NO3`, not
  `HAN KANG NO3B-`). See `ExAIS.Data.Ais.parse/4`. The default, `:join`, keeps the current output.
  Any other value raises `ArgumentError`, so the decoder does not start.

  Example:

    %{
      id: :satdecoder,
      module: ExAIS.Decoder,
      name: :satdecoder,
      batch_size: 10_000,
      processor: :satprocessor,
      supervisor: Portal.TaskSupervisor,
      msg_types: [1, 2, 3],
      bare_sentences: false,
      strict: false,
      text_padding: :join
    }
  """
  require Logger
  import Bitwise
  use GenServer

  alias ExAIS.Data.Ais
  alias ExAIS.Data.Fragments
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

  @initial_state %{
    # Used to handle fragmented messages
    fragment: "",
    decoded: [],
    # Map of list of grouped messages keyed by group id
    groups: %{},
    count: 0,
    latest: DateTime.from_unix!(0),
    # Microsecond time of the last bare line stamped, so stamps keep increasing across reads
    last_stamp: 0
  }

  def start_link(opts) do
    Logger.info("Starting #{opts.name} feed")
    GenServer.start_link(__MODULE__, Map.merge(opts, @initial_state), name: opts.name)
  end

  def init(state) do
    Logger.info("Ais Decoder init #{inspect(state)}")
    Ais.text_padding!(Map.get(state, :text_padding, :join))

    {:ok, state}
  end

  def terminate(reason, _state) do
    Logger.warning("decoder terminate reason: #{inspect(reason)}")
  end

  def handle_cast({:decode, msgs}, %{supervisor: task_supervisor} = state) do
    msg_types = Map.get(state, :msg_types, Ais.all_msg_types())
    {msgs, state} = stamp_in_arrival_order(msgs, state)

    Task.Supervisor.async_nolink(
      task_supervisor,
      fn ->
        {new_decoded, groups, latest} = decode_messages(msgs, state, msg_types)

        {:decoded, new_decoded, groups, latest}
      end
    )

    {:noreply, state}
  end

  def handle_call({:decode, msgs}, _from, %{supervisor: task_supervisor} = state) do
    msg_types = Map.get(state, :msg_types, Ais.all_msg_types())
    {msgs, state} = stamp_in_arrival_order(msgs, state)

    Task.Supervisor.async_nolink(
      task_supervisor,
      fn ->
        {new_decoded, groups, latest} = decode_messages(msgs, state, msg_types)

        {:decoded, new_decoded, groups, latest}
      end
    )

    {:reply, :ok, state}
  end

  def handle_info(
        {_ref, {:decoded, new_decoded, groups, latest}},
        %{processor: processor} = state
      ) do
    decoded = state[:decoded] ++ new_decoded
    count = Enum.count(decoded)

    state =
      if count > state[:batch_size] do
        GenServer.call(processor, {:decoded, decoded}, :infinity)
        :erlang.garbage_collect()
        %{state | decoded: [], count: state[:count] + count}
      else
        %{state | decoded: decoded, count: state[:count] + count}
      end

    {:noreply, %{state | groups: prune_groups(groups), latest: latest}}
  end

  def handle_info({:DOWN, _ref, :process, _pid, :normal}, state) do
    # Logger.warning("Got :DOWN")
    {:noreply, state}
  end

  def handle_info({:DOWN, _ref, :process, _pid, reason}, state) do
    Logger.warning("AisDecoder, got :DOWN #{inspect(reason)}")
    {:noreply, state}
  end

  # A sentence without a tag block gets the receive time as its `c:` tag, which is what a tag block
  # with an unrecognised `c:` value already means, so downstream code always sees a `:timestamp`.
  # The time has microsecond resolution (the 16 digit `c:` form) and is strictly later than the
  # one before it in the same read, so consumers that order messages by time, or drop one that is
  # not later than the last they saw, still see the lines in the order they arrived.
  #
  # Returns the stamped lines and the last time used, so a caller that reads in order (the
  # decoder process) can carry it into the next read.
  @doc false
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

  # Stamps in the decoder process, which handles reads one at a time in the order they arrive.
  # Stamping inside the decode tasks would order the stamps by when each task happened to start.
  defp stamp_in_arrival_order(msgs, state) do
    if state[:bare_sentences] do
      {stamped, last} = stamp_bare_sentences(msgs, Map.get(state, :last_stamp, 0))
      {stamped, Map.put(state, :last_stamp, last)}
    else
      {msgs, state}
    end
  end

  @doc """
  Decode a list of lines, keeping the state needed for multi-sentence messages.

  `state` is a map with `:groups` (start with `%{}`) and `:latest` (a `DateTime`; start with
  `DateTime.from_unix!(0)`). It may also have `:bare_sentences` and `:strict`, which have the
  meaning of the decoder options of the same name. `msg_types` is the list of message types to
  decode, for example `ExAIS.Data.Ais.all_msg_types()`.

  Returns `{messages, groups, latest}`. `messages` are the decoded maps, in the order of the
  lines that completed them; lines that produced nothing (a first part, a bad checksum, a type
  not asked for) are left out. `groups` and `latest` go into the next call.

  With `bare_sentences: true`, bare lines are stamped from scratch on every call. The decoder
  process keeps the stamps increasing across reads; this function cannot.
  """
  def decode_messages(msgs, state, msg_types) do
    msgs = if state[:bare_sentences], do: elem(stamp_bare_sentences(msgs), 0), else: msgs

    opts = [
      strict: state[:strict] == true,
      text_padding: Ais.text_padding!(Map.get(state, :text_padding, :join))
    ]

    {decoded, %{groups: groups, latest: latest}} =
      Enum.map_reduce(msgs, %{groups: state[:groups], latest: state[:latest]}, fn m, acc ->
        decode_message(m, acc, msg_types, opts)
      end)

    _failed = Enum.filter(decoded, &is_nil(&1))
    decoded = Enum.filter(decoded, &(!is_nil(&1)))
    {decoded, groups, latest}
  end

  # Decoding runs inside a task, so an exception that escapes here loses every message in the
  # batch. A line that raises is dropped and logged instead, like a line that fails its
  # checksum. The state is immutable, so the groups are exactly as they were before the line.
  @doc """
  Decode one line that starts with a tag block (`\\s:src,c:1682853592*54\\!AIVDM,...`).

  Takes `%{groups: groups, latest: latest}`, the message types to decode, and optional
  `opts` (`strict: true`). Returns `{message_or_nil, %{groups: groups, latest: latest}}`; pass the
  returned state to the next call.

  `message` is `nil` when there is nothing to emit: the line is the first part of a
  multi-sentence message, fails its checksum, is malformed, or is of a type not in `msg_types`.
  A bare sentence with no tag block is also `nil` here; see `decode_messages/3` and
  `:bare_sentences`. The message is the tag block keys (`:c`, `:timestamp`, `:s`, `:p`, ...)
  merged with the NMEA fields and the decoded message fields. This function does not raise on a
  bad line.
  """
  def decode_message(msg, %{groups: groups, latest: latest}, msg_types, opts \\ []) do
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

  @doc """
  Add one tagged part of a `g:` group to `groups` and return the message if it completes it.

  Called by `decode_message/4`; most callers should use that instead.
  """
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

  @doc """
  Drop incomplete groups that are 30 seconds old or older, so a message that never completes
  does not stay in `groups` for ever. Groups are `%{provider => %{group_key => entry}}`.
  """
  def prune_groups(groups) do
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
  @doc """
  Convert the inside of a tag block (`"s:terrestrial,c:1682853592*54"`) to a map.

  The known tags are `c` (with its `DateTime` in `:timestamp`), `s`, `p`, `g`, `q`, `t`, `d`, `n`
  and `r`; anything else is ignored. Never raises: a `c:` value that is not 10 or 16 digits keeps
  the raw `:c` and gets the receive time as `:timestamp`.
  """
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

  @doc """
  Decode one bare, single-sentence NMEA line (`!AIVDM,1,1,,B,payload,0*5C`).

  Returns `{:ok, message}`, or `{:error, reason}` for a line that is not a sentence, a
  multi-part sentence (`{:error, {:incomplete, sentence}}`), or a payload that does not decode or
  is not in `msg_types`. `opts` takes `strict: true`. Use `decode_message/4` for tagged or
  multi-sentence input.
  """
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
  @doc """
  Check the NMEA checksum of one sentence, `"!AIVDM,1,1,,B,payload,0*5C"`. Returns a boolean;
  a sentence that is not in that shape is `false`.
  """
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
