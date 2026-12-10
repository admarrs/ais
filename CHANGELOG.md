# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.0] - 2026-12-10

### Breaking changes

- **Type 22 and 23 coordinates are now decoded correctly.** They are 1/10 minute
  values and were previously divided as 1/10000 minute, so values change for
  any caller that used them. Type 22 broadcast and type 23 coordinates are now
  signed, and the 181°/91° "not available" values decode to `nil`
  (ITU-R M.1371-6 Tables 73 and 74). (#18)
- `ExAIS.Decoder.decode_nmea/2` returns `{:error, {:invalid, sentence}}`
  (rather than `{:error, sentence}`) for an empty payload or a type 6 payload
  whose sub-decoder fails, matching the shape already used for other short
  payloads. These cases now log at debug rather than error level. (#40)

### Added

- `Ais.parse/4` with an opt-in `:strict` option. In strict mode a payload
  returns `{:invalid, %{}}` if it contains characters outside the six-bit armour
  alphabet, is shorter than its message type's minimum length, or matches no
  message layout. The default stays lenient. (#40)
- `strict: true` decoder option to pass strict mode through `ExAIS.Decoder`.
  `decode_message/3`, `decode_nmea/2` and `process_group/3` each take an
  optional trailing `opts` argument. (#42)
- `bare_sentences: true` decoder option to decode `!AIVDM`/`!AIVDO` lines that
  have no tag block, using the receive time as the timestamp. Off by
  default. (#41)
- `mmsi` (string) on type 20 and 22 messages, like every other type. (#24)
- `destination_a_id` and `destination_b_id` on addressed type 22 messages. (#18)
- Units and special-values table in the `Ais` moduledoc. (#26)

### Fixed

- Multi-sentence messages are reassembled by fragment number rather than
  arrival order. Fragment counters are validated, out-of-order fragments are
  accepted, duplicates are ignored, and orphan fragments received before
  fragment 1 are dropped. The group key now includes talker and
  formatter. (#28)
- A malformed `c:` tag-block timestamp no longer raises; the receive time is
  used instead. (#36)
- A malformed `g:` tag-block group no longer raises and is ignored, so the
  sentence is decoded from its NMEA fields. A `g:1-1-ID` group is decoded as a
  single-sentence message instead of waiting forever for more fragments. (#37)
- An exception while decoding one line no longer loses the whole decode batch.
  The line is dropped and logged. (#38)
- CRLF-terminated lines are now decoded. Previously only LF was
  accepted. (#39)
- `Ais.parse/3` no longer raises on an empty payload, a type 6 payload its
  sub-decoder cannot handle, or a short charlist payload, and returns
  `{:invalid, %{}}` instead. (#40)

### Deprecated

- `id` on type 20 and 22 messages; use `mmsi`. (#24)

### Internal

- Elixir and OTP versions pinned in `.tool-versions` and CI. (#20)
- Test fixtures for types 2, 11, 13 and 15 (#22) and characterisation tests
  for units, special values and position sentinels. (#26)
- `mix bump X.Y.Z` alias to update the version, commit and tag a release.

## [0.2.8] - 2026-09-24

### Fixed

- Decoding of types 17, 21, 26 and 27, and fill bits are now stripped from
  payloads. (#16)

## [0.2.7] - 2026-09-24

### Fixed

- `decode_message/3` accepts base-station talker IDs. (#15)

### Internal

- CI checks that the release tag matches the `mix.exs` version before
  publishing.

## [0.2.6] - 2026-06-30

### Added

- Multi-sentence NMEA messages without `g:` tags are reassembled. (#14)

## [0.2.5] - 2026-05-22

No code changes; version bump only.

## [0.2.4] - 2026-05-22

### Added

- Zeni decoding module and support for the `ANVDM` talker. (#12)

### Changed

- **Breaking:** type 8 weather report struct fields renamed, and they now hold
  raw values (per IMO Circ. 289) instead of decoded values. (#8)
- Type 6 electrical decoder moved to GLA (#10), and type 6/8 message parsing
  refactored. (#11)

### Fixed

- Type 25 decoding. (#13)
- Latitude and longitude units in type 8 weather reports are
  normalised. (#9)

### Internal

- CI publishes to Hex and creates a GitHub release on version tags.

## [0.2.2] - 2025-10-30

### Added

- Type 6 electrical (GLA) decoding. (#7)

### Changed

- License changed to MIT.

## [0.2.0] - 2025-10-30

### Changed

- **Breaking:** the library is now decoding only. Message state, the vessel
  state modules and the quad-key tree have been removed. (#5)
- Decoder message types and batch sizes are configurable.
- `telemetry_metrics` dependency removed.

### Added

- Type 8 weather report decoding. (#1, #2, #6)
- VDO (own-vessel) message decoding. (#3)

### Fixed

- Handling of corrupt messages (#4), nil timestamps and tag decoding.

## 0.1.x and earlier

See the git history.

[0.3.0]: https://github.com/admarrs/ais/compare/v0.2.8...v0.3.0
[0.2.8]: https://github.com/admarrs/ais/compare/v0.2.7...v0.2.8
[0.2.7]: https://github.com/admarrs/ais/compare/v0.2.6...v0.2.7
[0.2.6]: https://github.com/admarrs/ais/compare/v0.2.5...v0.2.6
[0.2.5]: https://github.com/admarrs/ais/compare/v0.2.4...v0.2.5
[0.2.4]: https://github.com/admarrs/ais/compare/v0.2.2...v0.2.4
[0.2.2]: https://github.com/admarrs/ais/compare/v0.2.0...v0.2.2
[0.2.0]: https://github.com/admarrs/ais/compare/v0.1.12...v0.2.0
