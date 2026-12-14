defmodule ExAIS.Decoder.Session do
  @moduledoc """
  A decoder you own: a plain struct that decodes lines in your process, with no process, timer or
  processor behind it.

  Use it when you already have a process reading the feed (a socket, a file, a message queue) and
  want decoded messages back from the same process, in the order the lines arrived. It does the
  work of the pure functions, without the copy of every line to a decoder process and of every
  message back.

      session = ExAIS.Decoder.Session.new(batch_size: 500)

      # in your read loop:
      session = ExAIS.Decoder.Session.decode(session, lines)
      {messages, session} = ExAIS.Decoder.Session.take(session)

  A `Session` carries what one read leaves for the next:

    * the parts of multi-sentence messages that have not all arrived. At the end of each read, a
      group whose first part arrived 30 seconds ago or more is dropped,
    * the clock that keeps the stamps of bare sentences (`bare_sentences: true`) strictly
      increasing from one read to the next,
    * the decoded messages you have not taken yet.

  It does the same decoding as `ExAIS.Decoder.decode_messages/3`: the same maps, the same options,
  and the same kinds of dropped line (a failed checksum, a malformed line, a type you did not ask
  for). Lines must be binaries; anything else is dropped and logged.

  ## Options

  | Option | Default | |
  |---|---|---|
  | `:msg_types` | all (1 to 27) | Only decode these message types; a type outside 1 to 27 raises |
  | `:batch_size` | `1_000` | `ready?/1` and `take/1` say yes from this many held messages |
  | `:bare_sentences` | `false` | Also decode lines with no tag block |
  | `:strict` | `false` | Drop malformed payloads, see `ExAIS.Data.Ais.parse/4` |
  | `:text_padding` | `:join` | `:end` ends names at the first `@`, see `ExAIS.Data.Ais.parse/4`; `nil` is `:join` |

  Any other key, and a value of the wrong kind, raises `ArgumentError`.

  ## Taking messages

  `decode/2` holds what it decodes. `take/1` hands the held messages out once there are
  `:batch_size` of them and returns `{[], session}` until then; `flush/1` hands out whatever is held.
  Both return the messages oldest first, and leave the groups, time and stamp clock in the session.
  A loop that wants every message at once can call `flush/1` after each `decode/2`, or use
  `stream/2`.

  The decoder process passes messages on when it holds *more than* its `:batch_size`; a session says
  ready *at* the size.

  ## A socket loop

  Open the socket in line mode, so every `recv` returns one whole line, and the session never sees
  half of one:

      {:ok, socket} = :gen_tcp.connect(host, port, [:binary, packet: :line, active: false])
      loop(socket, ExAIS.Decoder.Session.new())

      defp loop(socket, session) do
        case :gen_tcp.recv(socket, 0) do
          {:ok, line} ->
            {messages, session} =
              session
              |> ExAIS.Decoder.Session.decode([line])
              |> ExAIS.Decoder.Session.flush()

            Enum.each(messages, &handle/1)
            loop(socket, session)

          {:error, reason} ->
            {:error, reason}
        end
      end

  If you read raw chunks instead (`packet: :raw`), a chunk can end in the middle of a line: split
  it on newlines, keep the unfinished last piece, and put it in front of the next chunk.

  A session is a value: it belongs to the process that holds it, and two processes decoding two
  feeds need two sessions. Decoding runs in the calling process, so a very long read blocks it for
  as long as the decoding takes; split a long read into several calls.

  ## Example

      iex> alias ExAIS.Decoder.Session
      iex> session = Session.new(bare_sentences: true)
      iex> session = Session.decode(session, ["!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65"])
      iex> {[message], session} = Session.flush(session)
      iex> {message.msg_type, message.mmsi}
      {9, "111232019"}
      iex> Session.ready?(session)
      false
  """

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder.Core

  @default_batch_size 1_000

  defstruct msg_types: Ais.all_msg_types(),
            batch_size: @default_batch_size,
            bare_sentences: false,
            strict: false,
            text_padding: nil,
            groups: %{},
            latest: DateTime.from_unix!(0),
            last_stamp: 0,
            # The last `c:` value and its time, so a feed read a line at a time does not parse
            # the same time again for every line.
            time_cache: nil,
            # Decoded messages not yet taken, newest first, so adding a read is cheap.
            held: [],
            # Length of `held`, kept so `ready?/1` does not have to count.
            count: 0

  @typedoc "A session. Build one with `new/1`; its fields are not part of the API."
  @opaque t :: %__MODULE__{
            msg_types: [pos_integer()],
            batch_size: pos_integer(),
            bare_sentences: boolean(),
            strict: boolean(),
            text_padding: :join | :end | nil,
            groups: map(),
            latest: DateTime.t(),
            last_stamp: non_neg_integer(),
            time_cache: {binary(), DateTime.t()} | nil,
            held: [map()],
            count: non_neg_integer()
          }

  @options [:msg_types, :batch_size, :bare_sentences, :strict, :text_padding]

  @doc """
  A new, empty session.

  Takes a keyword list or map of `:msg_types` (default all, 1 to 27), `:batch_size` (a positive
  integer, default 1,000), `:bare_sentences` and `:strict` (booleans, default `false`) and
  `:text_padding` (`:join` or `:end`, default `:join`), which mean what the decoder options of the
  same name mean. Any other key, or a value of the wrong kind, raises `ArgumentError`, so a
  mistake is not silently ignored.
  """
  @spec new(keyword() | map()) :: t()
  def new(opts \\ []) do
    opts = Map.new(opts)

    case Map.keys(opts) -- @options do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "unknown session options #{inspect(unknown)}, expected #{inspect(@options)}"
    end

    Enum.each(opts, fn {key, value} -> validate!(key, value) end)
    struct!(__MODULE__, opts)
  end

  defp validate!(:msg_types, [_ | _] = types) do
    if Enum.all?(types, &(&1 in Ais.all_msg_types())), do: :ok, else: invalid!(:msg_types, types)
  end

  defp validate!(:batch_size, size) when is_integer(size) and size > 0, do: :ok
  defp validate!(key, value) when key in [:bare_sentences, :strict] and is_boolean(value), do: :ok
  defp validate!(:text_padding, value) when value in [nil, :join, :end], do: :ok
  defp validate!(key, value), do: invalid!(key, value)

  defp invalid!(key, value),
    do:
      raise(ArgumentError, "invalid value for session option #{inspect(key)}: #{inspect(value)}")

  @doc """
  Decode `lines` and hold the messages they produce, after those already held.

  A message sent in several sentences is held back until its last part arrives, in this read or
  a later one.
  """
  @spec decode(t(), [binary()]) :: t()
  def decode(%__MODULE__{} = session, lines) when is_list(lines) do
    # Stamp here, in arrival order, and decode the stamped lines. `decode_messages/3` would stamp
    # from scratch on every call, and the stamps could then go backwards across reads.
    {lines, last_stamp} =
      if session.bare_sentences,
        do: Core.stamp_bare_sentences(lines, session.last_stamp),
        else: {lines, session.last_stamp}

    state = %{
      groups: session.groups,
      latest: session.latest,
      bare_sentences: false,
      strict: session.strict,
      text_padding: session.text_padding || :join,
      time_cache: session.time_cache
    }

    {decoded, groups, latest, time_cache} = Core.decode_lines(lines, state, session.msg_types)

    %{
      session
      | groups: Core.prune_groups(groups),
        latest: latest,
        last_stamp: last_stamp,
        time_cache: time_cache,
        held: :lists.reverse(decoded, session.held),
        count: session.count + length(decoded)
    }
  end

  @doc """
  Whether at least `:batch_size` messages are held.

  The decoder process passes messages on once it holds *more than* `:batch_size`; a session says
  ready at the size itself, and its default is 1,000 where the process requires one.
  """
  @spec ready?(t()) :: boolean()
  def ready?(%__MODULE__{count: count, batch_size: batch_size}), do: count >= batch_size

  @doc """
  Take the held messages, oldest first, once there are `:batch_size` of them; until then
  `{[], session}`.

  Use `flush/1` to take what is held whatever the count.
  """
  @spec take(t()) :: {[map()], t()}
  def take(%__MODULE__{} = session) do
    if ready?(session), do: flush(session), else: {[], session}
  end

  @doc "Take every held message, oldest first, however few there are."
  @spec flush(t()) :: {[map()], t()}
  def flush(%__MODULE__{held: held} = session) do
    {:lists.reverse(held), %{session | held: [], count: 0}}
  end

  @doc """
  A `Stream` of decoded messages from a stream (or any enumerable) of lines.

  The lines are decoded in chunks of `:chunk_size` (default 100) in the process that runs the
  stream, in order, with the state of a session carried from one chunk to the next, so a message
  split over several sentences is put together wherever a chunk ends. The messages of a chunk are
  emitted when the chunk is complete, so on a source that can go quiet, such as a socket, use a small
  `:chunk_size` (`1` decodes line by line) or lines can wait for the rest of their chunk. Parts of a
  message still waiting when the lines end are dropped, and so are the lines of a chunk the source
  never finished (a source that raises).

  Takes a keyword list or map of the options of `new/1`, except `:batch_size`, which has no use
  here and raises, and `:chunk_size`. Options are checked when `stream/2` is called.

      "feed.nmea"
      |> File.stream!()
      |> ExAIS.Decoder.Session.stream(bare_sentences: true)
      |> Enum.take(10)
  """
  @spec stream(Enumerable.t(), keyword() | map()) :: Enumerable.t()
  def stream(lines, opts \\ []) do
    {chunk_size, opts} = opts |> Map.new() |> Map.pop(:chunk_size, 100)

    unless is_integer(chunk_size) and chunk_size > 0 do
      raise ArgumentError, "invalid value for :chunk_size: #{inspect(chunk_size)}"
    end

    if Map.has_key?(opts, :batch_size) do
      raise ArgumentError, "stream/2 does not take :batch_size, it emits every chunk it decodes"
    end

    # Fail now, not when the stream is first read.
    _validated = new(opts)

    lines
    |> Stream.chunk_every(chunk_size)
    |> Stream.transform(
      fn -> new(opts) end,
      fn chunk, session -> session |> decode(chunk) |> flush() end,
      fn _session -> :ok end
    )
  end
end
