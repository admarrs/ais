defmodule ExAIS.DecoderServerTest do
  @moduledoc """
  The `ExAIS.Decoder` process: lines cast or called into it are decoded in a task under the
  configured supervisor, the results are collected in its state and handed to the processor in
  batches, and a task that dies must not take the decoder down.
  """
  # capture_log inspects the global log and the decoders are named processes.
  use ExUnit.Case, async: false

  import Bitwise
  import ExUnit.CaptureLog

  alias ExAIS.Decoder
  alias ExAIS.Test.AisBits

  defmodule Collector do
    @moduledoc false
    use GenServer

    def start_link(test_pid), do: GenServer.start_link(__MODULE__, test_pid)

    def child_spec(test_pid), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [test_pid]}}
    def init(test_pid), do: {:ok, test_pid}

    def handle_call({:decoded, decoded}, _from, test_pid) do
      send(test_pid, {:batch, decoded})
      {:reply, :ok, test_pid}
    end
  end

  @payload "13aIkM@P00PJ@qPNL=e@0?wJ28JO"

  defp checksum(body), do: body |> :binary.bin_to_list() |> Enum.reduce(0, &bxor/2)
  defp hex(n), do: n |> Integer.to_string(16) |> String.pad_leading(2, "0")

  defp line(time \\ 1_782_400_298) do
    tags = "s:test,c:#{time}"
    body = "AIVDM,1,1,,A,#{@payload},0"
    "\\#{tags}*#{hex(checksum(tags))}\\!#{body}*#{hex(checksum(body))}"
  end

  # A base station report (type 4), built field by field.
  defp base_station_line do
    {payload, fill} =
      AisBits.build([
        {6, 4},
        {2, 0},
        {30, 3_669_702},
        {14, 2026},
        {4, 12},
        {5, 10},
        {5, 10},
        {6, 20},
        {6, 30},
        {1, 0},
        {28, 0},
        {27, 0},
        {4, 1},
        {10, 0},
        {1, 0},
        {19, 0}
      ])

    tags = "s:test,c:1782400298"
    body = "AIVDM,1,1,,A,#{payload},#{fill}"
    "\\#{tags}*#{hex(checksum(tags))}\\!#{body}*#{hex(checksum(body))}"
  end

  # The decoder works in a task and replies asynchronously, so poll until the condition holds.
  defp eventually(fun, attempts \\ 500) do
    cond do
      fun.() ->
        :ok

      attempts == 0 ->
        flunk("condition not met")

      true ->
        Process.sleep(10)
        eventually(fun, attempts - 1)
    end
  end

  setup context do
    collector = start_supervised!({Collector, self()})
    supervisor = start_supervised!(Task.Supervisor)
    name = :"decoder_#{System.unique_integer([:positive])}"

    opts =
      Map.merge(
        %{
          name: name,
          batch_size: Map.get(context, :batch_size, 100),
          processor: collector,
          supervisor: supervisor
        },
        Map.get(context, :opts, %{})
      )

    pid =
      start_supervised!(%{
        id: Decoder,
        start: {Decoder, :start_link, [opts]},
        restart: :temporary
      })

    %{decoder: pid, supervisor: supervisor, name: name}
  end

  describe "startup" do
    test "registers under its name and starts with an empty state", %{decoder: pid, name: name} do
      assert Process.whereis(name) == pid

      assert %{decoded: [], groups: groups, count: 0, latest: latest} = :sys.get_state(pid)
      assert groups == %{}
      assert latest == ~U[1970-01-01 00:00:00Z]
    end

    test "refuses to start with an unknown text_padding", %{supervisor: supervisor} do
      opts = %{
        name: :"decoder_#{System.unique_integer([:positive])}",
        batch_size: 100,
        processor: self(),
        supervisor: supervisor,
        text_padding: :bogus
      }

      capture_log(fn ->
        assert {:error, {{%ArgumentError{message: message}, _stack}, _child}} =
                 start_supervised(%{
                   id: :bad_decoder,
                   start: {Decoder, :start_link, [opts]},
                   restart: :temporary
                 })

        assert message =~ "text_padding"
      end)
    end
  end

  describe "decoding" do
    test "a cast is decoded and held until the batch size is passed", %{decoder: pid} do
      GenServer.cast(pid, {:decode, [line()]})
      eventually(fn -> :sys.get_state(pid).count == 1 end)

      state = :sys.get_state(pid)
      assert [%{msg_type: 1, s: "test"}] = state.decoded
      assert state.latest == ~U[2026-06-25 15:11:38Z]
      refute_received {:batch, _}
    end

    # Characterisation: handle_call currently duplicates handle_cast. The planned decoder
    # refactor may change how a call is handled; the :ok reply and the decoded result should stay.
    test "a call returns :ok straight away and the result arrives the same way", %{decoder: pid} do
      assert GenServer.call(pid, {:decode, [line()]}) == :ok
      eventually(fn -> :sys.get_state(pid).count == 1 end)
      assert [%{msg_type: 1}] = :sys.get_state(pid).decoded
    end

    test "lines that do not decode are dropped without failing the batch", %{decoder: pid} do
      GenServer.cast(pid, {:decode, ["garbage", line(), "", line()]})
      eventually(fn -> :sys.get_state(pid).count == 2 end)

      assert [%{msg_type: 1}, %{msg_type: 1}] = :sys.get_state(pid).decoded
    end

    @tag opts: %{msg_types: [4]}
    test "only the requested message types are kept", %{decoder: pid} do
      # The type 1 line is filtered out; the type 4 line after it is kept, so waiting for it
      # proves the first line has been handled.
      GenServer.cast(pid, {:decode, [line(), base_station_line()]})
      eventually(fn -> :sys.get_state(pid).count == 1 end)

      assert [%{msg_type: 4}] = :sys.get_state(pid).decoded
    end
  end

  describe "fragment groups" do
    test "groups older than 30 seconds are pruned and newer ones are kept", %{decoder: pid} do
      now = DateTime.utc_now()
      old = %{time: DateTime.add(now, -60, :second)}
      recent = %{time: DateTime.add(now, -5, :second)}

      :sys.replace_state(
        pid,
        &%{&1 | groups: %{"provider" => %{"old" => old, "recent" => recent}}}
      )

      GenServer.cast(pid, {:decode, [line()]})
      eventually(fn -> :sys.get_state(pid).count == 1 end)

      assert :sys.get_state(pid).groups == %{"provider" => %{"recent" => recent}}
    end
  end

  describe "batching" do
    @tag batch_size: 2
    test "the decoded messages go to the processor once more than batch_size are held",
         %{decoder: pid} do
      GenServer.cast(pid, {:decode, [line(), line(), line()]})

      assert_receive {:batch, batch}, 1_000
      assert length(batch) == 3
      assert Enum.all?(batch, &match?(%{msg_type: 1}, &1))

      eventually(fn -> :sys.get_state(pid).decoded == [] end)
    end

    @tag batch_size: 2
    test "messages at or below batch_size are not flushed", %{decoder: pid} do
      GenServer.cast(pid, {:decode, [line(), line()]})
      eventually(fn -> :sys.get_state(pid).count == 2 end)

      refute_receive {:batch, _}, 100
    end
  end

  describe "failures" do
    test "a task that dies is logged and the decoder survives", %{decoder: pid} do
      log =
        capture_log(fn ->
          # Wait for the decoder to receive the task's :DOWN rather than for a fixed time.
          :erlang.trace(pid, true, [:receive])
          # An argument that is not enumerable makes the decode task raise.
          GenServer.cast(pid, {:decode, :not_a_list})
          assert_receive {:trace, ^pid, :receive, {:DOWN, _, :process, _, _}}, 5_000
          # A call is handled after the :DOWN message, so the warning has been logged.
          :sys.get_state(pid)
          :erlang.trace(pid, false, [:receive])
        end)

      assert Process.alive?(pid)
      assert log =~ "AisDecoder, got :DOWN"

      # And it still decodes afterwards.
      GenServer.cast(pid, {:decode, [line()]})
      eventually(fn -> :sys.get_state(pid).count == 1 end)
    end

    test "terminate logs the reason", %{decoder: pid} do
      # The decoder is a temporary child of the test supervisor, so stopping it is not restarted.
      log = capture_log(fn -> GenServer.stop(pid, :shutdown) end)

      assert log =~ "decoder terminate reason: :shutdown"
    end
  end
end
