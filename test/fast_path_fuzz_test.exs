defmodule ExAIS.FastPathFuzzTest do
  @moduledoc """
  A seeded differential fuzz: `Core.decode_message/4` must give exactly what the general path
  `Core.decode_message_general/5` gives for every line, including broken ones.

  Real lines are mutated (cut, a byte dropped or injected, another talker or formatter, a wrong
  fragment count or padding or checksum, a doubled or upper-cased line, a non-ASCII byte) and given
  tag blocks that are well formed, malformed, repeated or carrying a group. Any difference, or a
  line that makes either path raise, fails the test. The seed is fixed, so a failure repeats.
  """
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias ExAIS.Data.Ais
  alias ExAIS.Decoder.Core
  alias ExAIS.MessageFixtures

  @all Ais.all_msg_types()
  # `FUZZ_ROUNDS=2000 mix test test/fast_path_fuzz_test.exs` for a long run.
  @rounds String.to_integer(System.get_env("FUZZ_ROUNDS", "40"))

  @tags [
    "c:1700000000",
    "c:1700000000123456",
    "c:17000",
    "c:abcdefghij",
    "s:rx1,c:1700000000",
    "c:1700000000,s:a",
    "s:host:1,c:1700000000",
    "p:x,c:1700000000",
    "q:u,t:txt,c:1700000000",
    "g:1-2-3,c:1700000000",
    "c:1700000000,g:1-2-3",
    "s:,c:1700000000",
    "x:1,c:1700000000",
    "d:a,n:1,r:2,c:1700000000",
    "c:1700000000,c:1700000001",
    "s:!AIVDM,c:1700000000",
    "s:x!BSVDO,c:1700000000",
    "t:a!ANVDMb,c:1700000000",
    "s:a,s:b,c:1700000000",
    "",
    "c:",
    ",",
    "c:1700000000,"
  ]

  # The lines mutated: the fixture lines as they are, and again with the tag block removed.
  defp base do
    lines = MessageFixtures.messages()
    bare = Enum.map(lines, &String.replace(&1, ~r/^\\.*?\\/, ""))
    lines ++ bare
  end

  defp xor_hex(text) do
    sum = text |> :binary.bin_to_list() |> Enum.reduce(0, &Bitwise.bxor/2)
    sum |> Integer.to_string(16) |> String.pad_leading(2, "0")
  end

  # Recompute the checksum of the sentence at the end of the line, so a mutation that would only
  # have been rejected for its checksum is judged on the rest of the line.
  defp fix_checksum(line) do
    with [before, rest] <- :binary.split(line, "!"),
         [body, _old] <- String.split(rest, "*", parts: 2) do
      before <> "!" <> body <> "*" <> xor_hex(body)
    else
      _ -> line
    end
  end

  defp tag_line(line) do
    tags = Enum.random(@tags)
    hex = Enum.random([xor_hex(tags), xor_hex(tags), String.downcase(xor_hex(tags)), "zz", "0"])
    "\\" <> tags <> "*" <> hex <> "\\" <> line
  end

  defp mutate(line) do
    size = byte_size(line)
    pos = :rand.uniform(max(size, 1)) - 1
    mutation(:rand.uniform(12), line, pos, size)
  end

  defp mutation(1, line, pos, _size), do: binary_part(line, 0, pos)

  defp mutation(2, line, pos, size),
    do: binary_part(line, 0, pos) <> binary_part(line, min(pos + 1, size), max(size - pos - 1, 0))

  defp mutation(3, line, pos, size) do
    byte = Enum.random(~c",*\\\n!:" ++ [0, 200, 255])
    binary_part(line, 0, pos) <> <<byte>> <> binary_part(line, pos, size - pos)
  end

  defp mutation(4, line, _pos, _size),
    do: line <> Enum.random(["\r", "\n", "\r\n", " ", "\t", "\\"])

  defp mutation(5, line, _pos, _size) do
    other = Enum.random(["AIVDO", "ABVDM", "BSVDO", "ANVDM", "GPVDM", "AIVDX"])
    String.replace(line, "AIVDM", other, global: false)
  end

  defp mutation(6, line, _pos, _size) do
    counts = Enum.random([",2,1,", ",1,2,", ",0,0,", ",1,1,3,", ",1,", ",,,"])
    String.replace(line, ",1,1,", counts, global: false)
  end

  defp mutation(7, line, _pos, _size) do
    String.replace(line, ~r/\*[0-9A-F]{2}$/, "*" <> Enum.random(["00", "zz", "5", "", "abc"]))
  end

  defp mutation(8, line, _pos, _size) do
    padding = Enum.random(["1", "5", "6", "x", ""])
    String.replace(line, ",0*", "," <> padding <> "*", global: false)
  end

  defp mutation(9, line, _pos, _size), do: line <> line
  defp mutation(10, line, _pos, _size), do: String.upcase(line)

  defp mutation(12, line, pos, size),
    do: binary_part(line, 0, pos) <> " " <> binary_part(line, pos, size - pos)

  defp mutation(11, line, pos, size),
    do: binary_part(line, 0, pos) <> "é" <> binary_part(line, pos, size - pos)

  # The time of a tag block that cannot be used is the moment of the call, so two runs differ in it.
  defp comparable({decoded, %{groups: groups, latest: latest}}) do
    # A tag block that cannot be used makes `:timestamp`, and so `latest`, the time of the call.
    deterministic? =
      is_nil(decoded) or
        (decoded[:c] && byte_size(decoded.c) in [10, 16] &&
           match?({_, ""}, Integer.parse(decoded.c)))

    {decoded, latest} =
      if deterministic?, do: {decoded, latest}, else: {Map.delete(decoded, :timestamp), nil}

    groups =
      Map.new(groups, fn {provider, entries} ->
        {provider,
         Map.new(entries, fn {id, entry} ->
           {id, entry |> Map.delete(:time) |> Map.update(:tag, nil, &Map.delete(&1, :timestamp))}
         end)}
      end)

    {decoded, groups, latest}
  end

  test "agrees with the general path on mutated real lines" do
    :rand.seed(:exsss, {1, 2, 3})
    state = %{groups: %{}, latest: DateTime.from_unix!(0)}
    base = base()

    capture_log(fn ->
      differences =
        for _ <- 1..@rounds,
            line <- base,
            opts <- [[strict: false], [strict: true], [text_padding: :end]],
            types <- [@all, [1, 5, 18]],
            reduce: [] do
          acc ->
            candidate =
              line
              |> mutate()
              |> then(&if(:rand.uniform() < 0.5, do: fix_checksum(&1), else: &1))
              |> then(&if(:rand.uniform() < 0.85, do: tag_line(&1), else: &1))
              |> mutate()

            got = comparable(Core.decode_message(candidate, state, types, opts))

            want =
              comparable(
                Core.decode_message_general(
                  Regex.replace(~r/[\r\n]+\z/, candidate, ""),
                  %{},
                  state.latest,
                  types,
                  opts
                )
              )

            if got == want, do: acc, else: [{candidate, got, want} | acc]
        end

      if differences != [] do
        flunk("#{length(differences)} differences, first: #{inspect(hd(differences), limit: 40)}")
      end
    end)
  end

  test "decode_messages/3 agrees with decoding the lines one at a time" do
    :rand.seed(:exsss, {4, 5, 6})
    lines = for _ <- 1..3, line <- base(), do: line |> mutate() |> tag_line()
    state = %{groups: %{}, latest: DateTime.from_unix!(0)}
    opts = [strict: false, text_padding: :join]

    capture_log(fn ->
      {batch, groups, _latest} = Core.decode_messages(lines, state, @all)

      {singles, final} =
        Enum.map_reduce(lines, state, fn line, acc ->
          Core.decode_message_general(line, acc.groups, acc.latest, @all, opts)
        end)

      # A tag block that cannot be used gets the time of the call, which differs between runs.
      strip = fn messages ->
        messages |> Enum.reject(&is_nil/1) |> Enum.map(&Map.delete(&1, :timestamp))
      end

      assert strip.(batch) == strip.(singles)
      assert Map.keys(groups) == Map.keys(final.groups)
    end)
  end
end
