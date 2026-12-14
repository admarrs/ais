defmodule ExAIS.Decoder.SessionTest do
  @moduledoc """
  `ExAIS.Decoder.Session`: the state a caller-owned decode loop carries between reads.
  """
  use ExUnit.Case, async: true

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder.Core
  alias ExAIS.Decoder.Session
  alias ExAIS.Test.AisBits

  @bare "!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*65"
  @first "!AIVDM,2,1,5,B,538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kk,0*2D"
  @second "!AIVDM,2,2,5,B,SQ@m3l`8880,2*0A"

  defp tagged(sentence, time), do: "\\s:x,c:#{time}*00\\" <> sentence

  # Position reports (type 9) that differ only in the time of the tag block.
  defp line(n), do: tagged(@bare, 1_782_400_000 + n)

  defp times(messages), do: Enum.map(messages, &DateTime.to_unix(&1.timestamp))

  describe "new/1" do
    test "starts empty, with the decoder's defaults" do
      session = Session.new()

      assert session.msg_types == Ais.all_msg_types()
      assert session.batch_size == 1_000
      assert session.groups == %{}
      assert session.latest == DateTime.from_unix!(0)
      assert session.held == []
      assert session.count == 0
      refute Session.ready?(session)
      assert {[], ^session} = Session.flush(session)
    end

    test "takes a keyword list or a map" do
      assert %Session{batch_size: 5, strict: true} = Session.new(batch_size: 5, strict: true)
      assert %Session{batch_size: 5, strict: true} = Session.new(%{batch_size: 5, strict: true})
    end

    test "a bare struct is as usable as new/1" do
      assert {[%{msg_type: 9}], _} = %Session{} |> Session.decode([line(1)]) |> Session.flush()
    end

    test "an unknown option raises instead of being ignored" do
      assert_raise ArgumentError, ~r/unknown session options \[:batchsize\]/, fn ->
        Session.new(batchsize: 5)
      end

      assert_raise ArgumentError, ~r/:name, :processor|:processor, :name/, fn ->
        Session.new(%{name: :feed, processor: self()})
      end

      # State is not an option.
      assert_raise ArgumentError, fn -> Session.new(count: 5) end
      assert_raise ArgumentError, fn -> Session.new(held: [%{}]) end
    end

    test "a value of the wrong kind raises" do
      for opts <- [
            [batch_size: nil],
            [batch_size: 0],
            [batch_size: -1],
            [batch_size: 1.5],
            [msg_types: []],
            [msg_types: [:one]],
            [msg_types: 5],
            [strict: "true"],
            [bare_sentences: nil],
            [text_padding: :bogus]
          ] do
        assert_raise ArgumentError, ~r/invalid value for session option/, fn ->
          Session.new(opts)
        end
      end
    end
  end

  describe "decode/2" do
    test "holds the messages and does not hand them out by itself" do
      session = Session.new() |> Session.decode([line(1), line(2)])

      assert session.count == 2
      assert length(session.held) == 2
    end

    test "keeps arrival order within a read and across reads" do
      session =
        Session.new()
        |> Session.decode([line(1), line(2)])
        |> Session.decode([line(3)])
        |> Session.decode([line(4), line(5)])

      {messages, _} = Session.flush(session)
      assert times(messages) == Enum.map(1..5, &(1_782_400_000 + &1))
    end

    test "an empty read changes nothing" do
      session = Session.new() |> Session.decode([line(1)])
      assert Session.decode(session, []) == session
    end

    test "lines that decode to nothing are not counted" do
      junk = ["", "not an AIS line", tagged("!AIVDM,1,1,,B,91b544h70LwpTKnM0ghE0:P245pd,0*00", 1)]
      assert Session.new() |> Session.decode(junk) |> Map.fetch!(:count) == 0
    end

    test "carries the latest time forward" do
      session = Session.new() |> Session.decode([line(2), line(1)])
      assert DateTime.to_unix(session.latest) == 1_782_400_002

      session = Session.decode(session, [line(1)])
      assert DateTime.to_unix(session.latest) == 1_782_400_002
    end

    test "a multi-sentence message is held back until its last part, even across reads" do
      session = Session.new() |> Session.decode([tagged(@first, 1_782_400_000)])

      assert session.count == 0
      assert %{"x" => pending} = session.groups
      assert map_size(pending) == 1

      session = Session.decode(session, [tagged(@second, 1_782_400_001)])

      assert Enum.all?(Map.values(session.groups), &(&1 == %{}))
      assert [%{msg_type: 5, timestamp: first_time}] = session.held
      # The message carries the tags of its first sentence.
      assert DateTime.to_unix(first_time) == 1_782_400_000
    end

    test "a line between the parts comes out before the message" do
      session =
        Session.new()
        |> Session.decode([tagged(@first, 1_782_400_000), line(1)])
        |> Session.decode([tagged(@second, 1_782_400_002)])

      {messages, _} = Session.flush(session)
      assert Enum.map(messages, & &1.msg_type) == [9, 5]
    end

    test "gives the messages Core.decode_messages/3 gives" do
      lines = [line(1), tagged(@first, 1_782_400_005), line(2), tagged(@second, 1_782_400_006)]
      state = %{groups: %{}, latest: DateTime.from_unix!(0)}
      {expected, _, _} = Core.decode_messages(lines, state, Ais.all_msg_types())

      {messages, _} = Session.new() |> Session.decode(lines) |> Session.flush()
      assert messages == expected
      assert length(messages) == 3
    end

    test "only decodes the message types asked for" do
      session = Session.new(msg_types: [5]) |> Session.decode([line(1)])
      assert session.count == 0
    end

    test "strict drops a payload with a character outside the six-bit alphabet" do
      body = "AIVDM,1,1,,B,91b544h70Lwp~KnM0ghE0:P245pd,0"
      checksum = for(<<c <- body>>, reduce: 0, do: (acc -> Bitwise.bxor(acc, c)))

      line =
        tagged("!#{body}*#{checksum |> Integer.to_string(16) |> String.pad_leading(2, "0")}", 1)

      assert Session.new() |> Session.decode([line]) |> Map.fetch!(:count) == 1
      assert Session.new(strict: true) |> Session.decode([line]) |> Map.fetch!(:count) == 0
    end
  end

  describe "text_padding" do
    # A type 24 part A whose name has an `@` in the middle: `SEA@STAR`.
    defp padded_name_line do
      six = fn c -> if c >= 64, do: c - 64, else: c end
      name = for c <- String.to_charlist("SEA@STAR") ++ List.duplicate(?@, 12), do: {6, six.(c)}
      {payload, fill} = AisBits.build([{6, 24}, {2, 0}, {30, 227_006_920}, {2, 0}] ++ name)
      body = "AIVDM,1,1,,B,#{payload},#{fill}"
      checksum = for(<<c <- body>>, reduce: 0, do: (acc -> Bitwise.bxor(acc, c)))
      hex = checksum |> Integer.to_string(16) |> String.pad_leading(2, "0")
      tagged("!#{body}*#{hex}", 1_782_400_000)
    end

    test "reaches the decoder, and :join is the default" do
      for {opts, name} <- [
            {[], "SEASTAR"},
            {[text_padding: :join], "SEASTAR"},
            {[text_padding: :end], "SEA"}
          ] do
        {[%{name: ^name}], _} =
          opts |> Session.new() |> Session.decode([padded_name_line()]) |> Session.flush()
      end
    end

    test "does not leak into the calling process" do
      Session.new(text_padding: :end) |> Session.decode([padded_name_line()])

      {[%{name: "SEASTAR"}], _} =
        Session.new() |> Session.decode([padded_name_line()]) |> Session.flush()
    end
  end

  describe "bare sentences" do
    test "are ignored unless asked for" do
      assert Session.new() |> Session.decode([@bare]) |> Map.fetch!(:count) == 0
    end

    test "are decoded and stamped, strictly later each time, across reads" do
      session =
        Session.new(bare_sentences: true)
        |> Session.decode([@bare, @bare])
        |> Session.decode([@bare])
        |> Session.decode([@bare, @bare])

      {messages, session} = Session.flush(session)
      stamps = Enum.map(messages, &String.to_integer(&1.c))

      assert length(stamps) == 5
      assert stamps == Enum.sort(Enum.uniq(stamps))
      assert session.last_stamp == List.last(stamps)
    end

    test "a tagged line keeps its own time and is not stamped" do
      session = Session.new(bare_sentences: true) |> Session.decode([line(7)])
      assert [%{c: "1782400007", timestamp: time}] = session.held
      assert DateTime.to_unix(time) == 1_782_400_007
      assert session.last_stamp == 0
    end

    test "a bare multi-sentence message completes across reads" do
      session =
        Session.new(bare_sentences: true)
        |> Session.decode([@first])
        |> Session.decode([@second])

      assert [%{msg_type: 5}] = session.held
    end
  end

  describe "ready?/1, take/1 and flush/1" do
    test "ready? once batch_size messages are held" do
      session = Session.new(batch_size: 3)
      refute session |> Session.decode([line(1), line(2)]) |> Session.ready?()
      assert session |> Session.decode([line(1), line(2), line(3)]) |> Session.ready?()

      assert session
             |> Session.decode([line(1)])
             |> Session.decode([line(2), line(3)])
             |> Session.ready?()
    end

    test "take hands out nothing below batch_size and everything at it" do
      session = Session.new(batch_size: 3) |> Session.decode([line(1), line(2)])
      assert {[], ^session} = Session.take(session)

      session = Session.decode(session, [line(3), line(4)])
      assert {messages, emptied} = Session.take(session)
      assert times(messages) == Enum.map(1..4, &(1_782_400_000 + &1))
      assert emptied.held == []
      assert emptied.count == 0
      refute Session.ready?(emptied)
    end

    test "flush hands out whatever is held, oldest first, and empties the session" do
      session = Session.new(batch_size: 100) |> Session.decode([line(1), line(2)])
      assert {messages, emptied} = Session.flush(session)

      assert times(messages) == [1_782_400_001, 1_782_400_002]
      assert emptied.held == []
      assert emptied.count == 0
    end

    test "keeps the groups, the latest time and the stamp clock when messages are taken" do
      session =
        Session.new(batch_size: 1, bare_sentences: true)
        |> Session.decode([@bare, tagged(@first, 1_782_400_000)])

      {[_], taken} = Session.take(session)
      assert taken.groups == session.groups
      assert taken.latest == session.latest
      assert taken.last_stamp == session.last_stamp
      assert map_size(taken.groups) == 1
    end

    test "a loop of decode and take delivers every message once, in order" do
      lines = Enum.map(1..25, &line/1)

      {batches, rest} =
        lines
        |> Enum.chunk_every(4)
        |> Enum.reduce({[], Session.new(batch_size: 10)}, fn chunk, {batches, session} ->
          {messages, session} = session |> Session.decode(chunk) |> Session.take()
          {[messages | batches], session}
        end)

      {last, _} = Session.flush(rest)
      delivered = Enum.flat_map(Enum.reverse([last | batches]), & &1)

      assert times(delivered) == Enum.map(1..25, &(1_782_400_000 + &1))
      # take only hands out full batches; the rest came from flush.
      assert Enum.all?(batches, &(&1 == [] or length(&1) >= 10))
    end
  end
end
