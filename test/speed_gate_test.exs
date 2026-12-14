defmodule ExAIS.SpeedGateTest do
  @moduledoc """
  A speed gate that does not depend on the clock.

  Time on a CI machine is noisy; the number of BEAM reductions a piece of code takes is not: the
  same code on the same lines takes the same count, to within about 1%, on any machine. So these
  tests count reductions (`Process.info(self(), :reductions)`) and compare:

    * the fast path against the general path it must agree with, on the same lines. Measured
      ratio 0.32; the gate fails above 0.40, so it fails if the fast path stops being much cheaper
      than the path it replaces, and not for machine speed.
    * a decoder session fed one line at a time against the same lines in one batch. Measured
      1.07; the gate fails above 1.25, so per-read cost added to a session shows up.
    * the fast path's cost per line, with a ceiling of about twice the measured count (about 480),
      to catch a rise that hits both paths alike.

  What it can and cannot see: it was checked by making the code worse on purpose. Turning the fast
  path off, adding 600 reductions to each line, and adding 200 to each session read all fail it. A
  rise of about 30% or more of the fast path's cost is the limit: below that it is within what a
  different OTP version can move, so a smaller rise passes. Use `bench/` for finer comparisons.

  If one of these fails after a change that is meant to be slower (a new field, say), measure,
  decide, and change the number here in the same commit, with the new measure in the message.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder.Core
  alias ExAIS.Decoder.Session
  alias ExAIS.MessageFixtures

  @all Ais.all_msg_types()
  @latest DateTime.from_unix!(0)
  @repeats 20

  # Single-sentence lines with a `c:` time: the lines both paths decode on their own.
  defp lines do
    MessageFixtures.messages()
    |> Enum.filter(
      &(String.starts_with?(&1, "\\") and String.contains?(&1, "c:") and
          String.contains?(&1, "!AIVDM,1,1,"))
    )
    |> List.duplicate(@repeats)
    |> List.flatten()
  end

  defp reductions(fun) do
    {:reductions, before} = Process.info(self(), :reductions)
    fun.()
    {:reductions, after_} = Process.info(self(), :reductions)
    after_ - before
  end

  defp fast(lines), do: Core.decode_messages(lines, %{groups: %{}, latest: @latest}, @all)

  defp general(lines),
    do: Enum.each(lines, &Core.decode_message_general(&1, %{}, @latest, @all, []))

  defp one_line_session(lines) do
    Enum.reduce(lines, Session.new(), fn line, session ->
      {_messages, session} = session |> Session.decode([line]) |> Session.flush()
      session
    end)
  end

  setup_all do
    lines = lines()
    # Load the code and warm the caches, so the first measure is not the loading.
    fast(lines)
    general(lines)
    one_line_session(lines)
    {:ok, lines: lines}
  end

  test "the lines are a real workload: all of them decode", %{lines: lines} do
    assert length(lines) >= 20 * @repeats
    {decoded, _groups, _latest} = fast(lines)
    assert length(decoded) == length(lines)
  end

  test "the fast path takes under 40% of the reductions of the general path", %{lines: lines} do
    fast = reductions(fn -> fast(lines) end)
    general = reductions(fn -> general(lines) end)

    assert fast / general < 0.40,
           "fast path #{div(fast, length(lines))} reductions per line, general #{div(general, length(lines))}: ratio #{Float.round(fast / general, 3)} (measured 0.32)"
  end

  test "the fast path stays under 1000 reductions per line", %{lines: lines} do
    per_line = div(reductions(fn -> fast(lines) end), length(lines))
    assert per_line < 1000, "#{per_line} reductions per line (measured about 480)"
  end

  test "a session read one line at a time costs under 1.25 times the same lines in one batch", %{
    lines: lines
  } do
    batch = reductions(fn -> fast(lines) end)
    one_by_one = reductions(fn -> one_line_session(lines) end)

    assert one_by_one / batch < 1.25,
           "one line per read #{div(one_by_one, length(lines))} reductions per line, batch #{div(batch, length(lines))}: ratio #{Float.round(one_by_one / batch, 2)} (measured 1.07)"
  end
end
