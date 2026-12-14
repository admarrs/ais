defmodule ExAIS.Decoder.Session do
  @moduledoc false
  # A decoder you own: a plain struct that carries what a multi-sentence message and a feed of
  # bare sentences need between reads, with no process, timer or processor behind it.
  #
  #     session = Session.new(batch_size: 500)
  #     session = Session.decode(session, lines)
  #     {messages, session} = Session.take(session)
  #
  # It does the same work as `ExAIS.Decoder.Core.decode_messages/3`, in the calling process and
  # in arrival order. What it adds is the state to carry from one read to the next: the groups of
  # unfinished multi-sentence messages (pruned after every read), the latest time seen, the clock
  # that keeps bare sentence stamps increasing across reads, and the decoded messages not yet
  # taken.
  #
  # Not part of the supported API yet: the `ExAIS.Decoder` process does not use it.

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
            # Decoded messages not yet taken, newest first, so adding a read is cheap.
            held: [],
            # Length of `held`, kept so `ready?/1` does not have to count.
            count: 0

  @type t :: %__MODULE__{
          msg_types: [pos_integer()],
          batch_size: pos_integer(),
          bare_sentences: boolean(),
          strict: boolean(),
          text_padding: :join | :end | nil,
          groups: map(),
          latest: DateTime.t(),
          last_stamp: non_neg_integer(),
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

  defp validate!(:msg_types, [_ | _] = types) when is_list(types) do
    if Enum.all?(types, &is_integer/1), do: :ok, else: invalid!(:msg_types, types)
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
      text_padding: session.text_padding || :join
    }

    {decoded, groups, latest} = Core.decode_messages(lines, state, session.msg_types)

    %{
      session
      | groups: Core.prune_groups(groups),
        latest: latest,
        last_stamp: last_stamp,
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
end
