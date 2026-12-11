defmodule ExAIS.BareSentencesTest do
  @moduledoc """
  Sentences without a tag block (`!AIVDM,...`).

  The decoder only accepts lines that start with a tag block unless the `:bare_sentences`
  option is set. With it, a bare sentence is decoded with the receive time as its `c:` tag,
  exactly as a tag block with an unrecognised `c:` value is, so `:timestamp` is always set.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @bare "!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65"
  @tagged "\\s:x,c:1782400298*00\\" <> @bare
  @first "!AIVDM,2,1,5,B,538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kk,0*2D"
  @second "!AIVDM,2,2,5,B,SQ@m3l`8880,2*0A"

  defp decode(lines, opts \\ []) do
    state = Map.merge(%{groups: %{}, latest: DateTime.from_unix!(0)}, Map.new(opts))
    Decoder.decode_messages(lines, state, Ais.all_msg_types())
  end

  defp recent?(%DateTime{} = time), do: abs(DateTime.diff(DateTime.utc_now(), time)) < 5

  describe "by default (unchanged)" do
    test "a bare sentence is not decoded" do
      assert {[], groups, _} = decode([@bare])
      assert groups == %{}
      assert {[], groups, _} = decode([@first, @second])
      assert groups == %{}
    end

    test "an explicit false is the same as the default" do
      for option <- [false, nil] do
        assert {[], groups, _} = decode([@bare], bare_sentences: option)
        assert groups == %{}
      end
    end

    test "tagged lines decode" do
      assert {[%{msg_type: 9, timestamp: ~U[2026-06-25 15:11:38Z]}], %{}, _} = decode([@tagged])
    end
  end

  describe "with bare_sentences: true" do
    test "a bare sentence is decoded and stamped with the receive time" do
      {[decoded], groups, latest} = decode([@bare], bare_sentences: true)

      assert decoded.msg_type == 9
      assert decoded.mmsi == "111232019"
      assert recent?(decoded.timestamp)

      assert decoded.c ==
               decoded.timestamp |> DateTime.to_unix(:microsecond) |> Integer.to_string()

      refute Map.has_key?(decoded, :s)
      assert groups == %{}
      assert recent?(latest)
    end

    test "every bare line in one read gets its own, strictly later, timestamp" do
      {decoded, _, _} = decode(List.duplicate(@bare, 50), bare_sentences: true)

      times = Enum.map(decoded, & &1.timestamp)
      assert length(times) == 50
      assert times == Enum.sort(times, DateTime)
      assert length(Enum.uniq(times)) == 50
      assert Enum.all?(decoded, &(byte_size(&1.c) == 16))
    end

    test "a bare line between tagged lines keeps the tagged lines' own times" do
      {[first, middle, last], _, _} =
        decode([@tagged, @bare, @tagged], bare_sentences: true)

      assert first.timestamp == ~U[2026-06-25 15:11:38Z]
      assert recent?(middle.timestamp)
      assert last.timestamp == ~U[2026-06-25 15:11:38Z]
    end

    test "a bare multi-sentence message is reassembled under the unknown provider" do
      {[decoded], groups, _} = decode([@first, @second], bare_sentences: true)

      assert decoded.msg_type == 5
      assert groups == %{"unknown" => %{}}
    end

    test "tagged lines decode exactly as without the option" do
      assert decode([@tagged], bare_sentences: true) == decode([@tagged])
    end

    test "bare and tagged lines can be mixed in one batch" do
      {decoded, _groups, _} = decode([@tagged, @bare, @tagged], bare_sentences: true)

      assert [%{c: "1782400298"}, %{msg_type: 9}, %{c: "1782400298"}] = decoded
    end

    test "invalid bare lines are dropped without raising" do
      lines = [
        String.replace(@bare, "*65", "*66"),
        "!AIVDM",
        "!AIVDM,1,1,,B,*00",
        "!",
        "!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65\\garbage",
        "!AIVDM,1,1,,B,91b544h70Lwp\\nTKnM0ghE0:P245pd,0*65",
        "garbage",
        "",
        @bare
      ]

      assert {[%{msg_type: 9}], _groups, _} = decode(lines, bare_sentences: true)
    end

    test "lines that are not bare VDM or VDO sentences are left alone" do
      lines = ["", "garbage", "$GPGLL,5133.81,N,00042.25,W*75", "!FOO,1,1,,B,xx,0*00"]

      assert {[], groups, _} = decode(lines, bare_sentences: true)
      assert groups == %{}
    end

    test "a trailing LF is accepted, as it is for tagged lines" do
      assert {[%{msg_type: 9}], _groups, _} = decode([@bare <> "\n"], bare_sentences: true)
    end
  end

  describe "Decoder.stamp_bare_sentences/2" do
    test "continues after the last time of the previous read" do
      far_future = System.os_time(:microsecond) + 5_000_000

      {[stamped], last} = Decoder.stamp_bare_sentences([@bare], far_future)

      assert last == far_future + 1
      assert stamped == "\\c:#{far_future + 1}*00\\" <> @bare
    end

    test "follows the clock when the last time is more than 10 seconds ahead of it" do
      # A clock stepped back would otherwise freeze the stamps until it caught up.
      ahead = System.os_time(:microsecond) + 60_000_000

      {[stamped], last} = Decoder.stamp_bare_sentences([@bare], ahead)

      assert last < ahead
      assert stamped == "\\c:#{last}*00\\" <> @bare
    end

    test "leaves lines that are not bare sentences, and the counter, alone" do
      assert {[@tagged, "junk"], 7} == Decoder.stamp_bare_sentences([@tagged, "junk"], 7)
    end
  end

  describe "the Decoder process" do
    defmodule Collector do
      @moduledoc false
      use GenServer

      def start_link(test_pid), do: GenServer.start_link(__MODULE__, test_pid)
      def init(test_pid), do: {:ok, test_pid}

      def handle_call({:decoded, decoded}, _from, test_pid) do
        send(test_pid, {:batch, decoded})
        {:reply, :ok, test_pid}
      end
    end

    setup do
      {:ok, collector} = Collector.start_link(self())
      {:ok, supervisor} = Task.Supervisor.start_link()

      {:ok, pid} =
        Decoder.start_link(%{
          name: :"bare_ts_#{System.unique_integer([:positive])}",
          batch_size: 0,
          processor: collector,
          supervisor: supervisor,
          bare_sentences: true
        })

      %{decoder: pid}
    end

    for {name, send_read} <- [
          {"cast", quote(do: &GenServer.cast(&1, {:decode, &2}))},
          {"call", quote(do: &GenServer.call(&1, {:decode, &2}))}
        ] do
      test "a #{name} is stamped after the last time the decoder used", %{decoder: pid} do
        far_future = System.os_time(:microsecond) + 5_000_000
        :sys.replace_state(pid, &%{&1 | last_stamp: far_future})

        send_read = unquote(send_read)
        send_read.(pid, [@bare, @bare])

        assert_receive {:batch, batch}, 5_000
        times = Enum.map(batch, &DateTime.to_unix(&1.timestamp, :microsecond))
        assert times == [far_future + 1, far_future + 2]
        assert :sys.get_state(pid).last_stamp == far_future + 2
      end
    end

    test "a decoder started with a hand-built state, without last_stamp, still stamps" do
      {:ok, collector} = Collector.start_link(self())
      {:ok, supervisor} = Task.Supervisor.start_link()

      {:ok, pid} =
        GenServer.start(Decoder, %{
          batch_size: 0,
          processor: collector,
          supervisor: supervisor,
          bare_sentences: true,
          decoded: [],
          groups: %{},
          count: 0,
          latest: DateTime.from_unix!(0)
        })

      GenServer.cast(pid, {:decode, [@bare]})

      assert_receive {:batch, [%{timestamp: %DateTime{}}]}, 5_000
      assert Process.alive?(pid)
    end

    test "no two lines of overlapping reads share a time", %{decoder: pid} do
      for _ <- 1..20, do: GenServer.cast(pid, {:decode, [@bare, @bare]})

      times =
        for _ <- 1..20, reduce: [] do
          acc ->
            assert_receive {:batch, batch}, 5_000
            acc ++ Enum.map(batch, & &1.timestamp)
        end

      assert length(times) == 40
      assert length(Enum.uniq(times)) == 40
    end
  end
end
