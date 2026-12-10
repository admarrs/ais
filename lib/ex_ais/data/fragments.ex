defmodule ExAIS.Data.Fragments do
  @moduledoc """
  The fragments of one multi-sentence NMEA `VDM`/`VDO` AIS message.

  This module is pure: it validates the fragment counters and keeps the received
  fragments of a single message, but knows nothing about talkers, channels, sequential
  identifiers or time. The caller decides which fragments belong together (the group key)
  and when an incomplete group expires.

  ## Specification

  The sentence structure is defined by IEC 61162-1:2007 (7.3.8 and the VDM sentence), not
  by ITU-R M.1371. The sequential identifier is `0..9`, assigned per sentence formatter,
  shared by every sentence of one message and null for a single-sentence message. A
  listener must check that the sentences of a message are contiguous and must discard the
  whole message if any sentence is in error. Other sentences may be interleaved between
  the sentences of a message.

  Accepting fragments `2..total` in any order once fragment 1 has arrived is a deliberate
  extension: a conforming source sends them in order, but feeds that have been aggregated
  or redistributed can reorder them. Slots are keyed by fragment number, so this cannot
  corrupt a payload. An empty sequential identifier on a multi-sentence message is not
  conforming but is accepted, as it was before, for feed compatibility.

  ## Rules

    * The total number of sentences is `2..9` and the fragment number is `1..total`, both
      a single digit. Anything else is invalid and is reported, never raised.
    * Fragment 1 opens a group. Fragments `2..total` are stored by number, so they may
      arrive in any order once the group is open.
    * A fragment that arrives before fragment 1 is ignored rather than buffered. The
      sequential identifier is a short rolling value, so a buffered orphan could be
      joined to a later, unrelated message that reuses the same identifier and decode as
      a corrupt payload.
    * Receiving the same fragment again with the same content changes nothing.
    * A fragment 1 that differs from the stored one, or declares a different total,
      starts the group again: the sequential identifier was reused or the message was
      retransmitted. Any other conflicting fragment makes the group ambiguous and it is
      discarded.
    * When every fragment `1..total` is present the payloads are joined in order and the
      fill bits are taken from the final fragment.
  """

  @max_total 9

  @typedoc "A validated sentence of a multi-sentence message."
  @type fragment :: %{
          number: pos_integer(),
          total: 2..9,
          payload: binary(),
          padding: binary()
        }

  @typedoc "Fragments received so far, keyed by fragment number."
  @type t :: %{total: 2..9, parts: %{pos_integer() => {payload :: binary(), padding :: binary()}}}

  @type result ::
          {:started, t()}
          | {:added, t()}
          | :duplicate
          | :ignore
          | :discard
          | {:complete, payload :: binary(), padding :: binary()}

  @doc """
  Validates the `current` and `total` sentence counters as they appear in the NMEA
  sentence (`total` sentences, this is sentence number `current`).

  The counters must be unsigned decimal digits (leading zeros are tolerated), the total
  must be `2..9` and the number `1..total`.

  ## Examples

      iex> ExAIS.Data.Fragments.position("1", "2")
      {:ok, 1, 2}
      iex> ExAIS.Data.Fragments.position("02", "03")
      {:ok, 2, 3}
      iex> ExAIS.Data.Fragments.position("3", "2")
      :error
      iex> ExAIS.Data.Fragments.position("1", "10")
      :error
      iex> ExAIS.Data.Fragments.position("", "2")
      :error
  """
  @spec position(current :: binary(), total :: binary()) ::
          {:ok, number :: pos_integer(), total :: 2..9} | :error
  def position(current, total) do
    with {:ok, number} <- unsigned(current),
         {:ok, total} <- unsigned(total),
         true <- total in 2..@max_total and number in 1..total//1 do
      {:ok, number, total}
    else
      _ -> :error
    end
  end

  defp unsigned(<<d, _::binary>> = string) when d in ?0..?9 do
    case Integer.parse(string) do
      {value, ""} -> {:ok, value}
      _ -> :error
    end
  end

  defp unsigned(_), do: :error

  @doc """
  Adds `fragment` to the group `group` (`nil` when no group is open).

  Returns:

    * `{:started, group}` - a new group was opened, or the existing one was restarted
    * `{:added, group}` - the fragment was stored in the open group
    * `:duplicate` - an identical fragment was already stored; nothing to do
    * `:ignore` - no group is open and this is not fragment 1; nothing to do
    * `:discard` - the group is ambiguous and must be dropped
    * `{:complete, payload, padding}` - all fragments are present; the group is finished
  """
  @spec add(t() | nil, fragment()) :: result()
  def add(nil, %{number: 1} = fragment), do: {:started, start(fragment)}
  def add(nil, _fragment), do: :ignore

  def add(%{total: total}, %{total: other} = fragment) when total != other do
    restart_or_discard(fragment)
  end

  def add(
        %{parts: parts} = group,
        %{number: number, payload: payload, padding: padding} = fragment
      ) do
    case Map.fetch(parts, number) do
      :error -> store(group, fragment)
      {:ok, {^payload, ^padding}} -> :duplicate
      {:ok, _different} -> restart_or_discard(fragment)
    end
  end

  defp start(%{number: number, total: total, payload: payload, padding: padding}) do
    %{total: total, parts: %{number => {payload, padding}}}
  end

  defp restart_or_discard(%{number: 1} = fragment), do: {:started, start(fragment)}
  defp restart_or_discard(_fragment), do: :discard

  defp store(%{total: total, parts: parts} = group, fragment) do
    %{number: number, payload: payload, padding: padding} = fragment
    parts = Map.put(parts, number, {payload, padding})

    if map_size(parts) == total do
      {:complete, join(parts, total), parts |> Map.fetch!(total) |> elem(1)}
    else
      {:added, %{group | parts: parts}}
    end
  end

  defp join(parts, total) do
    1..total
    |> Enum.map(fn number -> parts |> Map.fetch!(number) |> elem(0) end)
    |> IO.iodata_to_binary()
  end
end
