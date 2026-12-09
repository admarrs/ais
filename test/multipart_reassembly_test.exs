defmodule ExAIS.MultipartReassemblyTest do
  @moduledoc """
  Reassembly of standard NMEA multi-sentence AIS messages (no `g:` tag-block grouping).

  Fixtures are real type 5 payloads re-split into 2 or 3 sentences with freshly computed
  checksums, so every reassembled message can be compared with the same payload decoded
  as a single unfragmented message.
  """
  use ExUnit.Case, async: true

  import Bitwise

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder

  @epoch DateTime.from_unix!(0)

  # Type 5 payloads (424 bits + 2 fill bits) from the existing decode fixtures.
  @payload_a "538ak0825hmSD8DsJ21<D50U0E:222222222220Q1R7BB5eT0@hiC52@p0kkSQ@m3l`8880"
  @payload_b "56:0WB82>6Cl909J221PTr1LDV0P4V2222222217H96G95ec0LkS4U3H888888888888880"
  @payload_c "5815>I`2CDP=KL5WF20`4N11848QF2222222221@BhQ9G5e<0CkS0CDp888888888888880"
  @fill "2"

  describe "complete messages" do
    test "two fragments in order" do
      {[decoded], groups} = feed(fragments(@payload_a, 2, seq: "5"))

      assert_decodes_as(decoded, @payload_a)
      assert groups == %{"poole" => %{}}
    end

    test "three fragments in order" do
      {[decoded], _groups} = feed(fragments(@payload_a, 3, seq: "5"))

      assert_decodes_as(decoded, @payload_a)
    end

    test "tags come from the first fragment" do
      [first, second] = fragments(@payload_a, 2, seq: "5")

      {[decoded], _groups} =
        feed([
          tagged(first.sentence, c: 1_782_400_000),
          tagged(second.sentence, c: 1_782_400_009)
        ])

      assert decoded.timestamp == DateTime.from_unix!(1_782_400_000)
      assert decoded.s == "poole"
    end

    test "fragments after the first may arrive in any order" do
      [f1, f2, f3] = fragments(@payload_a, 3, seq: "5")

      {[decoded], groups} = feed([f1, f3, f2])

      assert_decodes_as(decoded, @payload_a)
      assert groups == %{"poole" => %{}}
    end

    test "fill bits come from the final fragment even when it arrives early" do
      [f1, f2, f3] = fragments(@payload_a, 3, seq: "5")
      assert f3.padding == @fill

      {[decoded], _groups} = feed([f1, f3, f2])

      assert decoded.padding == @fill
      assert_decodes_as(decoded, @payload_a)
    end

    test "an empty sequential identifier is accepted for in-order fragments" do
      {[decoded], _groups} = feed(fragments(@payload_a, 2, seq: ""))

      assert_decodes_as(decoded, @payload_a)
    end

    test "the key can be reused once a message has completed" do
      first = fragments(@payload_a, 2, seq: "5")
      second = fragments(@payload_b, 2, seq: "5")

      {decoded, _groups} = feed(first ++ second)

      assert [a, b] = decoded
      assert_decodes_as(a, @payload_a)
      assert_decodes_as(b, @payload_b)
    end
  end

  describe "duplicates and retransmission" do
    test "a duplicated middle fragment is not appended twice" do
      [f1, f2, f3] = fragments(@payload_a, 3, seq: "5")

      {decoded, groups} = feed([f1, f2, f2, f3])

      assert [message] = decoded
      assert_decodes_as(message, @payload_a)
      assert groups == %{"poole" => %{}}
    end

    test "a duplicated final fragment does not produce a second message" do
      [f1, f2] = fragments(@payload_a, 2, seq: "5")

      {decoded, groups} = feed([f1, f2, f2])

      assert [message] = decoded
      assert_decodes_as(message, @payload_a)
      assert groups == %{"poole" => %{}}
    end

    test "retransmission of fragment 1 keeps the fragments already received" do
      [f1, f2, f3] = fragments(@payload_a, 3, seq: "5")

      {decoded, _groups} = feed([f1, f2, f1, f3])

      assert [message] = decoded
      assert_decodes_as(message, @payload_a)
    end

    test "a different fragment 1 restarts the group (sequential identifier reuse)" do
      [a1, _a2] = fragments(@payload_a, 2, seq: "5")
      [b1, b2] = fragments(@payload_b, 2, seq: "5")

      {decoded, _groups} = feed([a1, b1, b2])

      assert [message] = decoded
      assert_decodes_as(message, @payload_b)
    end

    test "a conflicting copy of a later fragment discards the ambiguous group" do
      [a1, a2, a3] = fragments(@payload_a, 3, seq: "5")
      [_b1, b2, _b3] = fragments(@payload_b, 3, seq: "5")

      {decoded, groups} = feed([a1, a2, b2, a3])

      assert decoded == []
      assert groups == %{"poole" => %{}}
    end
  end

  describe "group metadata" do
    test "a restarted group takes its tags from the new fragment 1" do
      [a1, _a2] = fragments(@payload_a, 2, seq: "5")
      [b1, b2] = fragments(@payload_b, 2, seq: "5")

      {[decoded], _groups} =
        feed([
          tagged(a1.sentence, c: 1_782_400_000),
          tagged(b1.sentence, c: 1_782_400_100),
          tagged(b2.sentence, c: 1_782_400_101)
        ])

      assert decoded.timestamp == DateTime.from_unix!(1_782_400_100)
    end

    test "fragments without an s: tag are grouped under the unknown provider" do
      [f1, f2] = fragments(@payload_a, 2, seq: "5")
      untagged = fn f -> "\\c:1782400298*00\\" <> f.sentence end

      {[decoded], _groups} = feed([untagged.(f1), untagged.(f2)])

      assert_decodes_as(decoded, @payload_a)
    end

    test "a duplicate that differs only in fill bits discards the group" do
      [f1, f2, f3] = fragments(@payload_a, 3, seq: "5")
      other_fill = %{f2 | padding: "1"}
      other_fill = %{other_fill | tagged: tagged(resentence(other_fill))}

      {decoded, groups} = feed([f1, f2, other_fill, f3])

      assert decoded == []
      assert groups == %{"poole" => %{}}
    end
  end

  describe "isolation between groups" do
    test "interleaved messages on one channel with different sequential identifiers" do
      [a1, a2] = fragments(@payload_a, 2, seq: "5")
      [b1, b2] = fragments(@payload_b, 2, seq: "6")

      {decoded, _groups} = feed([a1, b1, a2, b2])

      assert [a, b] = decoded
      assert_decodes_as(a, @payload_a)
      assert_decodes_as(b, @payload_b)
    end

    test "the same sequential identifier on different channels" do
      [a1, a2] = fragments(@payload_a, 2, seq: "5", channel: "A")
      [b1, b2] = fragments(@payload_b, 2, seq: "5", channel: "B")

      {decoded, _groups} = feed([a1, b1, b2, a2])

      assert [b, a] = decoded
      assert_decodes_as(a, @payload_a)
      assert_decodes_as(b, @payload_b)
    end

    test "the same key from different providers" do
      [a1, a2] = fragments(@payload_a, 2, seq: "5", provider: "one")
      [b1, b2] = fragments(@payload_b, 2, seq: "5", provider: "two")

      {decoded, _groups} = feed([a1, b1, a2, b2])

      assert [a, b] = decoded
      assert_decodes_as(a, @payload_a)
      assert_decodes_as(b, @payload_b)
    end

    test "the same key from different talkers" do
      [a1, a2] = fragments(@payload_a, 2, seq: "5", talker: "AI")
      [b1, b2] = fragments(@payload_b, 2, seq: "5", talker: "AB")

      {decoded, _groups} = feed([a1, b1, a2, b2])

      assert [a, b] = decoded
      assert_decodes_as(a, @payload_a)
      assert_decodes_as(b, @payload_b)
    end

    test "an interleaved single-sentence message does not disturb an open group" do
      [a1, a2] = fragments(@payload_a, 2, seq: "5")
      single = tagged(sentence(1, 1, "", "B", "91b544h70LwpTKnM0ghE0:P245pd", "0"))

      {decoded, _groups} = feed([a1, single, a2])

      assert [%{msg_type: 9}, %{msg_type: 5}] = decoded
    end
  end

  describe "incomplete and orphaned fragments" do
    test "a missing fragment leaves the group open and decodes nothing" do
      [f1, _f2, f3] = fragments(@payload_a, 3, seq: "5")

      {decoded, groups} = feed([f1, f3])

      assert decoded == []
      assert map_size(groups["poole"]) == 1
    end

    test "a late fragment completes the group across batches" do
      [f1, f2, f3] = fragments(@payload_a, 3, seq: "5")

      {[], groups} = feed([f1, f3])
      {[decoded], groups} = feed([f2], groups)

      assert_decodes_as(decoded, @payload_a)
      assert groups == %{"poole" => %{}}
    end

    test "a fragment received before fragment 1 is dropped, not buffered" do
      [_f1, f2] = fragments(@payload_a, 2, seq: "5")

      {decoded, groups} = feed([f2])

      assert decoded == []
      assert groups == %{}
    end

    test "an orphaned fragment cannot corrupt a later message that reuses the identifier" do
      [_a1, a2] = fragments(@payload_a, 2, seq: "5")
      [b1, b2] = fragments(@payload_b, 2, seq: "5")

      {decoded, _groups} = feed([a2, b1, b2])

      assert [message] = decoded
      assert_decodes_as(message, @payload_b)
    end

    test "a fragment whose total differs from the open group discards it" do
      [a1, _a2, a3] = fragments(@payload_a, 3, seq: "5")
      [_c1, c2] = fragments(@payload_c, 2, seq: "5")

      {decoded, groups} = feed([a1, c2, a3])

      assert decoded == []
      assert groups == %{"poole" => %{}}
    end
  end

  describe "malformed fragment fields" do
    @malformed [
      {"non-numeric total", "x", "1"},
      {"non-numeric current", "2", "x"},
      {"empty total", "", "1"},
      {"empty current", "2", ""},
      {"zero total", "0", "1"},
      {"zero current", "2", "0"},
      {"current beyond total", "2", "3"},
      {"total above nine", "10", "1"},
      {"two digit current", "9", "10"},
      {"negative total", "-2", "1"},
      {"signed current", "2", "+1"}
    ]

    for {name, total, current} <- @malformed do
      test "#{name} is dropped without crashing the batch" do
        bad = tagged(sentence(unquote(total), unquote(current), "5", "A", "5", "0"))
        valid = fragments(@payload_a, 2, seq: "6")

        {decoded, groups} = feed([bad | valid])

        assert [message] = decoded
        assert_decodes_as(message, @payload_a)
        assert groups == %{"poole" => %{}}
      end
    end

    test "a sentence with too few fields is dropped without crashing" do
      body = "AIVDM,2,1"
      truncated = tagged("!#{body}*#{checksum(body)}")
      valid = fragments(@payload_a, 2, seq: "6")

      {decoded, _groups} = feed([truncated | valid])

      assert [message] = decoded
      assert_decodes_as(message, @payload_a)
    end
  end

  describe "bounded state" do
    test "an open group expires through the existing prune" do
      [f1, _f2] = fragments(@payload_a, 2, seq: "5")
      {[], groups} = feed([f1])

      assert groups |> Decoder.prune_groups() |> get_in(["poole"]) |> map_size() == 1

      stale =
        update_in(groups, ["poole"], fn provider_groups ->
          Map.new(provider_groups, fn {key, entry} ->
            {key, %{entry | time: DateTime.add(DateTime.utc_now(), -60)}}
          end)
        end)

      assert Decoder.prune_groups(stale) == %{"poole" => %{}}
    end

    test "repeated duplicates keep a single group" do
      [f1 | rest] = fragments(@payload_a, 3, seq: "5")
      repeated = for _ <- 1..50, f <- [hd(rest)], do: f

      {decoded, groups} = feed([f1 | repeated])

      assert decoded == []
      assert map_size(groups["poole"]) == 1
    end

    test "completed and discarded groups leave no state behind" do
      [a1, a2] = fragments(@payload_a, 2, seq: "5")
      [b1, b2, _b3] = fragments(@payload_b, 3, seq: "6")
      [c1, c2] = fragments(@payload_c, 2, seq: "7")

      {_decoded, groups} = feed([a1, a2, b1, b2, c1, c2])

      assert map_size(groups["poole"]) == 1
    end
  end

  # -- helpers -----------------------------------------------------------------------------

  defp feed(items, groups \\ %{}) do
    sentences = Enum.map(items, &sentence_line/1)

    {decoded, groups, _latest} =
      Decoder.decode_messages(
        sentences,
        %{groups: groups, latest: @epoch},
        Ais.all_msg_types()
      )

    {decoded, groups}
  end

  defp sentence_line(%{tagged: line}), do: line
  defp sentence_line(line) when is_binary(line), do: line

  # Splits `payload` into `count` sentences. All but the last carry 0 fill bits.
  defp fragments(payload, count, opts) do
    seq = Keyword.fetch!(opts, :seq)
    channel = Keyword.get(opts, :channel, "B")
    talker = Keyword.get(opts, :talker, "AI")
    provider = Keyword.get(opts, :provider, "poole")

    size = div(byte_size(payload), count)

    chunks =
      for n <- 1..count do
        if n == count do
          binary_part(payload, (n - 1) * size, byte_size(payload) - (n - 1) * size)
        else
          binary_part(payload, (n - 1) * size, size)
        end
      end

    chunks
    |> Enum.with_index(1)
    |> Enum.map(fn {chunk, n} ->
      padding = if n == count, do: @fill, else: "0"
      total = Integer.to_string(count)
      current = Integer.to_string(n)
      sentence = sentence(total, current, seq, channel, chunk, padding, talker)

      %{
        tagged: tagged(sentence, s: provider),
        sentence: sentence,
        total: total,
        current: current,
        seq: seq,
        channel: channel,
        talker: talker,
        provider: provider,
        padding: padding,
        payload: chunk
      }
    end)
  end

  defp sentence(total, current, seq, channel, payload, padding, talker \\ "AI") do
    body = "#{talker}VDM,#{total},#{current},#{seq},#{channel},#{payload},#{padding}"
    "!#{body}*#{checksum(body)}"
  end

  defp resentence(f) do
    sentence(f.total, f.current, f.seq, f.channel, f.payload, f.padding, f.talker)
  end

  defp tagged(sentence, opts \\ []) do
    provider = Keyword.get(opts, :s, "poole")
    time = Keyword.get(opts, :c, 1_782_400_298)
    "\\s:#{provider},c:#{time}*00\\#{sentence}"
  end

  defp checksum(body) do
    body
    |> :binary.bin_to_list()
    |> Enum.reduce(0, &bxor/2)
    |> Integer.to_string(16)
    |> String.pad_leading(2, "0")
  end

  defp assert_decodes_as(decoded, payload) do
    {:ok, expected} = Ais.parse(payload, @fill)

    assert Map.take(decoded, Map.keys(expected)) == expected
    assert decoded.msg_type == 5
  end
end
