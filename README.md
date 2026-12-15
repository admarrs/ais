# ExAIS

[![CI](https://github.com/admarrs/ais/actions/workflows/ci.yml/badge.svg)](https://github.com/admarrs/ais/actions/workflows/ci.yml)
[![License](https://img.shields.io/hexpm/l/exais.svg)](https://github.com/admarrs/exais/main/LICENSE.md)
[![Version](https://img.shields.io/hexpm/v/exais.svg)](https://hex.pm/packages/exais)
[![Hex Docs](https://img.shields.io/badge/documentation-gray.svg)](https://hexdocs.pm/exais)

ExAIS is an Elixir library for decoding AIS (Automatic Identification System) data sent by vessels,
aids to navigation and base stations as NMEA 0183 v4.0 `!AIVDM` / `!AIVDO` sentences. It turns a
line of text into a map such as `%{msg_type: 1, mmsi: "366053209", longitude: -122.34, ...}`.

## Features

- Decodes AIS message types 1 to 27 (see [Supported message types](#supported-message-types)).
- Verifies the NMEA checksum, and drops a line that fails it instead of guessing.
- Reads the tag blocks (`\s:source,c:1682853592*54\`) used by terrestrial and satellite AIS
  providers, including their receive time.
- Puts multi-sentence messages back together, with or without `g:` group tags, even when the
  fragments arrive out of order.
- Three ways to use it: pure functions you call yourself, a `Session` you own that keeps the
  state between reads, or a `GenServer` that decodes a stream and hands the results to a processor
  of yours in batches.
- Optional strict mode that rejects malformed payloads, and an optional bare-sentence mode for
  feeds with no tag block.
- No runtime dependencies.

## Installation

Add `exais` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:exais, "~> 0.4.0"}
  ]
end
```

## Quick start

Decode one sentence:

```elixir
iex> ExAIS.Decoder.decode_nmea("!AIVDM,1,1,,B,15M67FC000G?ufbE`FepT@3n00Sa,0*5C", [1, 2, 3])
{:ok,
 %{
   msg_type: 1,
   mmsi: "366053209",
   latitude: 37.80211833333333,
   longitude: -122.34161833333333,
   sog: 0.0,
   cog: 219.3,
   true_heading: 1,
   nav_status: 3,
   time_stamp: 59,
   ...
 }}
```

The map also carries the sentence fields (`talker`, `channel`, `payload`, `checksum`, ...) next to
the decoded fields of the message type. The second argument is the list of message types you
want; `ExAIS.Data.Ais.all_msg_types/0` is every supported type.

A sentence that cannot be decoded returns `{:error, reason}`: a bad checksum, a type you did not
ask for, or a payload too short for its type. `reason` carries what was parsed, for logging.

## Usage

### Choosing an approach

| You have | Use | Why |
|---|---|---|
| One bare sentence, one tagged line, or a list you decode once | `ExAIS.Decoder.decode_nmea/3`, `decode_message/4`, `decode_messages/3` | No state to keep |
| A file, or any `Enumerable` of lines | `ExAIS.Decoder.Session.stream/2` | One line of code; multi-sentence messages are put together for you. Use a small `:chunk_size` on a source that can go quiet |
| A process of yours that reads a feed (a socket, a queue) | `ExAIS.Decoder.Session` | State between reads, in your process, in arrival order, no copy to and from another process |
| A stream to decode while other processes consume the results in batches | The `ExAIS.Decoder` process | A supervised child that hands batches to a processor |

### A session

`ExAIS.Decoder.Session` is a struct you keep in your own loop. It holds the parts of multi-sentence
messages that have not all arrived, keeps the stamps of bare sentences increasing from one read to
the next, and holds decoded messages until you take them:

```elixir
alias ExAIS.Decoder.Session

session = Session.new(bare_sentences: true)

# in your read loop, with the lines you have just read:
session = Session.decode(session, lines)
{messages, session} = Session.flush(session)   # or Session.take/1 to get messages only once :batch_size or more are held
```

For a file, or any stream of lines, there is no loop to write:

```elixir
"feed.nmea"
|> File.stream!()
|> ExAIS.Decoder.Session.stream()
|> Enum.each(&IO.inspect/1)
```

It takes the same options as the decoder (`:msg_types`, `:bare_sentences`, `:strict`,
`:text_padding`) and drops the same kinds of line. A session belongs to the process that holds it: decoding
runs in the calling process, so two feeds need two sessions. See `ExAIS.Decoder.Session` for taking
messages in batches and for a socket loop.

### Pure functions

Use these to decode a sentence or a list of lines you already have, and to keep the state of
multi-sentence messages yourself. If you read a feed in a loop of your own, a session (above) keeps
that state for you.

| Function | Input | Returns |
|---|---|---|
| `ExAIS.Decoder.decode_nmea/3` | one bare sentence, `!AIVDM,...` | `{:ok, message}` or `{:error, reason}` |
| `ExAIS.Decoder.decode_message/4` | one line with a tag block | `{message \| nil, %{groups: groups, latest: latest}}` |
| `ExAIS.Decoder.decode_messages/3` | a list of lines (bare ones too, if the state has `bare_sentences: true`) and a state map | `{messages, groups, latest}` |
| `ExAIS.Data.Ais.parse/4` | a payload and its fill bits | `{:ok, message}` or `{:invalid, %{}}` |

`decode_message/4` and `decode_messages/3` keep the state needed for multi-sentence messages.
Start with `%{groups: %{}, latest: DateTime.from_unix!(0)}` and pass the returned state back in
for the next line:

```elixir
state = %{groups: %{}, latest: DateTime.from_unix!(0)}
types = ExAIS.Data.Ais.all_msg_types()

first = "\\p:spire,g:1-2-40348012,s:terrestrial,c:1692880962*22\\!AIVDM,2,1,2,B,53M@a:H00000l5acV20T<DpV0hDLDpB22222220`0`B4467@S5S58;H1ikmi,0*52"
second = "\\p:spire,g:2-2-40348012*55\\!AIVDM,2,2,2,B,`;H35888880,2*08"

{nil, state} = ExAIS.Decoder.decode_message(first, state, types)
{message, state} = ExAIS.Decoder.decode_message(second, state, types)

message.name        #=> "ICENI LEGEND"
message.timestamp   #=> ~U[2023-08-24 12:42:42Z]
state.groups        #=> %{"spire" => %{}}
```

`nil` means "nothing to emit for this line": it is the first part of a message, a line that
failed its checksum, or a type you did not ask for. A multi-sentence message is returned when its
last part arrives. The decoder never raises on a bad line.

For a batch, `decode_messages/3` does the same over a list and returns the decoded messages in
order:

```elixir
{messages, groups, latest} = ExAIS.Decoder.decode_messages(lines, state, types)
```

### The decoder process

`ExAIS.Decoder` is a `GenServer` that decodes lines sent to it, collects the results and passes
them to a processor process of yours in batches.

```elixir
children = [
  {Task.Supervisor, name: MyApp.TaskSupervisor},
  MyApp.AisProcessor,
  {ExAIS.Decoder,
   %{
     name: :my_decoder,
     processor: MyApp.AisProcessor,
     supervisor: MyApp.TaskSupervisor,
     batch_size: 1_000
   }}
]

Supervisor.start_link(children, strategy: :one_for_one)
```

Send it lines with `cast` (do not wait) or `call` (returns `:ok` as soon as the lines are
accepted). A message is a list of lines:

```elixir
GenServer.cast(:my_decoder, {:decode, lines})
GenServer.call(:my_decoder, {:decode, lines})
```

Your processor is any `GenServer` that answers this call. It receives a list of decoded maps:

```elixir
defmodule MyApp.AisProcessor do
  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)
  def init(state), do: {:ok, state}

  def handle_call({:decoded, messages}, _from, state) do
    Enum.each(messages, &MyApp.Vessels.update/1)
    {:reply, :ok, state}
  end
end
```

#### Options

| Option | Required | Default | What it does |
|---|---|---|---|
| `:name` | yes | | Registered name of the decoder, used to send it lines |
| `:processor` | yes | | Name or pid that receives `{:decoded, messages}` by `GenServer.call` |
| `:supervisor` | yes | | A `Task.Supervisor`; each read is decoded in a task under it |
| `:batch_size` | yes | | The decoder passes the processor its messages once more than this many are waiting |
| `:msg_types` | no | all types, 1 to 27 | Only decode these message types |
| `:bare_sentences` | no | `false` | Also decode `!AIVDM` lines with no tag block, stamping them with the receive time |
| `:strict` | no | `false` | Drop payloads with characters outside the six-bit alphabet, that are too short for their type, or that match no layout |
| `:text_padding` | no | `:join` | `:end` ends names, call signs and destinations at the first `@` padding character; `:join` joins the text either side of it. Any other value raises `ArgumentError` at startup |

To run more than one decoder under one supervisor, give each its own child id:

```elixir
Supervisor.child_spec({ExAIS.Decoder, opts_a}, id: :decoder_a)
```

#### Things to know

- **No timer.** Messages are passed to the processor when a read pushes the number waiting past
  `:batch_size`. A feed that goes quiet leaves its last few messages waiting until more lines
  arrive, so keep `:batch_size` small for low-volume feeds.
- **Order.** Each read is decoded in its own task, so a small read sent after a large one can
  reach the processor first. Every message carries its own `:timestamp`; sort by it if you need
  order. The "Times" section of the `ExAIS.Decoder` documentation has the details, including how
  bare lines are stamped.
- **Bad lines.** A line that fails its checksum, is malformed, or raises while decoding is
  dropped. The rest of the read is unaffected.
- **Back pressure.** The decoder calls the processor and waits for its reply, so a slow
  processor slows the decoder, and lines sent faster than they are decoded queue in the
  decoder's mailbox.

### Tag blocks

A tag block is a prefix in backslashes: `\s:terrestrial,c:1682853592*54\!AIVDM,...`. Providers
use it to say where and when a line was received.

| Tag | Key | Meaning |
|---|---|---|
| `c` | `:c`, `:timestamp` | Receive time, Unix seconds (10 digits) or microseconds (16 digits). `:timestamp` is a `DateTime`; `:c` is the raw string |
| `s` | `:s` | Source, for example `terrestrial` or `satellite` |
| `p` | `:p` | Provider |
| `g` | `:g` | Group, `part-total-id` (`1-2-40348012`): part 1 of 2 of message 40348012. Also used to reassemble the message |
| `q`, `t`, `d`, `n`, `r` | `:q`, `:t`, `:d`, `:n`, `:r` | Raw strings: quality, text, destination, line count, relative time |

Other letters are accepted and ignored. A tag block that is not well formed (no colon, an empty
value) makes the line invalid.

A decoded message has three keys that look like times and are unrelated: `time_stamp` (the
sender's UTC second, 0 to 63), `timestamp` (when the line was received) and `c` (the raw `c:`
tag). The "Times" section of `ExAIS.Decoder` explains which to use.

### Bare sentences

By default a line must have a tag block. Set `bare_sentences: true` to accept plain
`!AIVDM,...` lines too. Each is stamped with the time the decoder received it, to the microsecond
and later than the one before (the stamp is its `:c` and `:timestamp`):

```elixir
%{name: :my_decoder, processor: MyApp.AisProcessor, supervisor: MyApp.TaskSupervisor,
  batch_size: 1_000, bare_sentences: true}
```

### Strict mode

By default a malformed payload is decoded as far as possible. Pass `strict: true` to the
decoder, or as the last argument of the pure functions, to drop it instead:

```elixir
ExAIS.Decoder.decode_nmea(sentence, types, strict: true)
ExAIS.Data.Ais.parse(payload, padding, types, strict: true)
```

In strict mode `parse/4` returns `{:invalid, %{}}` for a payload with characters outside the
six-bit armour alphabet, one shorter than its type's minimum length, or one that matches no
layout. See `ExAIS.Data.Ais.parse/4`.

## Supported message types

All types 1 to 27 of ITU-R M.1371-6 are decoded. Type 28 is not.

| Type | Message |
|---|---|
| 1, 2, 3 | Class A position report |
| 4, 11 | Base station report, UTC and date response |
| 5 | Class A static and voyage data |
| 6, 7 | Addressed binary message, binary acknowledgement |
| 8 | Binary broadcast message |
| 9 | Standard SAR aircraft position report |
| 10 | UTC and date inquiry |
| 12, 14 | Addressed and broadcast safety-related message |
| 13 | Safety-related acknowledgement |
| 15 | Interrogation |
| 16 | Assignment mode command |
| 17 | DGNSS broadcast binary message |
| 18, 19 | Class B position report, extended Class B position report |
| 20 | Data link management message |
| 21 | Aid-to-navigation report |
| 22 | Channel management |
| 23 | Group assignment command |
| 24 | Class B static data (parts A and B) |
| 25, 26 | Single and multiple slot binary message |
| 27 | Long-range position report |

Pass `msg_types: [1, 2, 3, 18]` to a decoder, or a list to the pure functions, to decode only
some. The fields of each type, the units, and the "not available" values (which are returned as
the number they encode, such as longitude `181.0`) are in the `ExAIS.Data.Ais` documentation.

## Upgrading

The [CHANGELOG](CHANGELOG.md) has every change. This section is what to check in your own code.
The public API only grew: every function that changed gained an optional trailing `opts`
argument, so no call needs to change.

### From 0.2.8 to 0.3.0

- **Types 22 and 23 coordinates change value.** `ne_lat`, `ne_lon`, `sw_lat` and `sw_lon` were
  divided as 1/10 000 minute and are now correct 1/10 minute degrees, and signed; 181 / 91
  ("not available") decode to `nil`. Re-check anything stored or compared against old values.
- **Types 20 and 22 have `mmsi`**, a string like every other type. `id` still works but is
  deprecated.
- **`decode_nmea/2` error shape.** An empty payload, or a type 6 payload that cannot be decoded,
  returns `{:error, {:invalid, sentence}}`. It returned `{:error, sentence}`. Match on both if
  you handle errors, or on `{:error, _}`.
- **Lines that used to be lost now decode, and bad lines no longer lose a batch.** CRLF-terminated
  lines decode, a `c:` tag that is not a time no longer raises (the receive time is used), and a
  line that raises is dropped on its own instead of taking its whole read with it.
- **Multi-sentence messages** are reassembled by fragment number, accept out-of-order fragments,
  and ignore duplicates. The `groups` state kept by `decode_message/4` and the decoder is not
  compatible with 0.2.x: do not carry a stored `groups` across the upgrade.
- **New options, off by default:** `strict: true` and `bare_sentences: true`.

### From 0.3.0 to 0.4.0

- **Weather report positions change value.** `latitude` and `longitude` of DAC 1 FI 31 weather
  reports were ten times too small and are now correct. Re-check anything stored or compared
  against old values.
- **New keys, nothing removed:** `rate_of_turn` (types 1-3), `name` (type 21), and
  `manufacturer_id`, `unit_model_code` and `serial_number` (type 24 part B).
- **A type 21 name extension of the full length is no longer cut short**, so `name_extension` and
  `assembled_name` can be longer than before.
- **`bare_sentences: true` stamps in microseconds:** `:c` is 16 digits (it was 10) and
  `:timestamp` has microsecond precision.
- **Messages that were lost now decode** when their fill-bit count was wrong for a payload that
  exactly fills its type.
- **Lines with other tag-block letters now decode.** A tag block with `d:`, `n:`, `r:` or any
  other letter used to drop the whole line silently. `d`, `n` and `r` are returned as raw
  strings, and a tag value containing a colon (`s:host:1`) is kept whole.
- **More lines decode.** Sentences from the talkers `AD`, `AR`, `AS`, `AT`, `AX` and `SA` (as
  well as `AI`, `AB`, `BS` and `AN`), and tagged lines with extra fields after the checksum,
  used to be dropped silently.
- **New option, off by default:** `text_padding: :end`.

## Development

```bash
mix deps.get        # install dependencies
mix test            # run the tests
mix coveralls       # run the tests with coverage
mix format          # format the code
mix credo           # static analysis
mix docs            # build the documentation
```

The Elixir and OTP versions CI uses are pinned in `.tool-versions`.

## License

MIT License - see [LICENSE](https://github.com/admarrs/ais/blob/main/LICENSE) for details.

## Contributing

Contributions are welcome. Please open an issue or a pull request. A change to decoding should
come with a test whose sentence is checked against the ITU-R M.1371-6 layout and, where
possible, against another decoder such as pyais.
