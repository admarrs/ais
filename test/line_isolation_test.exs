defmodule ExAIS.LineIsolationTest do
  @moduledoc """
  One line that raises while it is decoded must not lose the rest of the batch.

  The decode runs inside a `Task.Supervisor.async_nolink` task, so an uncaught raise loses
  every message in the batch (the decoder only logs a `:DOWN`). The trigger used here is a
  list element that is not a binary: it raises inside the line pattern match and no
  specific bug fix addresses it, so this test keeps its meaning as other causes are fixed.
  """
  # Not async: capture_log/2 captures the log of every test running at the same time, which
  # would put other tests' output into the size assertion below.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @single "\\s:x,c:1782400298*00\\!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65"
  @first "\\s:x,c:1782400298*00\\!AIVDM,2,1,5,B,538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kk,0*2D"
  @second "\\s:x,c:1782400298*00\\!AIVDM,2,2,5,B,SQ@m3l`8880,2*0A"

  @epoch DateTime.from_unix!(0)

  defp state(groups), do: %{groups: groups, latest: @epoch}

  # Every dropped line is logged, so keep the expected errors out of the test output.
  defp decode(lines, groups \\ %{}) do
    {result, _log} = with_log(fn -> run(lines, groups) end)
    result
  end

  defp run(lines, groups) do
    Decoder.decode_messages(lines, state(groups), Ais.all_msg_types())
  end

  for {name, bad} <- [
        {"nil", nil},
        {"an integer", 42},
        {"an atom", :bad},
        {"a map", %{a: 1}},
        {"a tuple", {:ok, "line"}}
      ] do
    describe "a line that is #{name}" do
      test "is dropped and the rest of the batch still decodes" do
        {decoded, groups, latest} = decode([@single, unquote(Macro.escape(bad)), @single])

        assert [%{msg_type: 9}, %{msg_type: 9}] = decoded
        assert groups == %{}
        assert latest == DateTime.from_unix!(1_782_400_298)
      end

      test "leaves the latest timestamp intact" do
        {[%{msg_type: 9}], _groups, latest} = decode([@single, unquote(Macro.escape(bad))])

        assert latest == DateTime.from_unix!(1_782_400_298)
      end

      test "leaves pending groups intact" do
        {[], groups, _} = decode([@first])
        {[decoded], groups, _} = decode([unquote(Macro.escape(bad)), @second], groups)

        assert decoded.msg_type == 5
        assert groups == %{"x" => %{}}
      end
    end
  end

  test "decode_message/3 returns the state unchanged for a line that raises" do
    acc = %{groups: %{"p" => %{"k" => :entry}}, latest: ~U[2026-01-01 00:00:00Z]}

    {result, _log} = with_log(fn -> Decoder.decode_message(nil, acc, Ais.all_msg_types()) end)

    assert result == {nil, acc}
  end

  test "the failure is logged with the exception and the line" do
    log = capture_log(fn -> run([%{line: "x"}], %{}) end)

    assert log =~ "dropped a line"
    assert log =~ "FunctionClauseError"
    assert log =~ ~s(line: %{line: "x"})
  end

  test "the logged line is truncated" do
    log = capture_log(fn -> run([{:ok, String.duplicate("A", 5_000)}], %{}) end)

    assert log =~ "dropped a line"
    assert byte_size(log) < 1_500
  end

  test "valid input is unaffected" do
    {decoded, groups, latest} = decode([@single, @first, @second])

    assert [%{msg_type: 9}, %{msg_type: 5}] = decoded
    assert groups == %{"x" => %{}}
    assert latest == DateTime.from_unix!(1_782_400_298)
  end
end
