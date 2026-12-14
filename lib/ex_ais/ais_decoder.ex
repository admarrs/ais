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
  use GenServer

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder.Core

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

  @doc false
  defdelegate stamp_bare_sentences(msgs, last \\ 0), to: Core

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
  defdelegate decode_messages(msgs, state, msg_types), to: Core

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
  def decode_message(msg, %{groups: _, latest: _} = map, msg_types, opts \\ []),
    do: Core.decode_message(msg, map, msg_types, opts)

  @doc """
  Add one tagged part of a `g:` group to `groups` and return the message if it completes it.

  Called by `decode_message/4`; most callers should use that instead.
  """
  def process_group(parts, groups, msg_types, opts \\ []),
    do: Core.process_group(parts, groups, msg_types, opts)

  @doc """
  Drop incomplete groups that are 30 seconds old or older, so a message that never completes
  does not stay in `groups` for ever. Groups are `%{provider => %{group_key => entry}}`.
  """
  defdelegate prune_groups(groups), to: Core

  @doc """
  Convert the inside of a tag block (`"s:terrestrial,c:1682853592*54"`) to a map.

  The known tags are `c` (with its `DateTime` in `:timestamp`), `s`, `p`, `g`, `q`, `t`, `d`, `n`
  and `r`; anything else is ignored. Never raises: a `c:` value that is not 10 or 16 digits keeps
  the raw `:c` and gets the receive time as `:timestamp`.
  """
  defdelegate decode_tags(tag_str), to: Core

  @doc """
  Decode one bare, single-sentence NMEA line (`!AIVDM,1,1,,B,payload,0*5C`).

  Returns `{:ok, message}`, or `{:error, reason}` for a line that is not a sentence, a
  multi-part sentence (`{:error, {:incomplete, sentence}}`), or a payload that does not decode or
  is not in `msg_types`. `opts` takes `strict: true`. Use `decode_message/4` for tagged or
  multi-sentence input.
  """
  def decode_nmea(str, msg_types, opts \\ []), do: Core.decode_nmea(str, msg_types, opts)

  @doc """
  Check the NMEA checksum of one sentence, `"!AIVDM,1,1,,B,payload,0*5C"`. Returns a boolean;
  a sentence that is not in that shape is `false`.
  """
  defdelegate nmea_checksum(x), to: Core
end
