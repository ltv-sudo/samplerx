# Sampler X — Implementation Plan

Each milestone ends with passing tests (where applicable) and a local git commit.

| # | Milestone | Contents | Done when |
|---|---|---|---|
| M1 | Specification | `SPEC.md`, this plan, repo scaffold | Spec committed |
| M2 | Foundations | package scaffold, `AudioBuffer`, `WavCodec` (decode/encode, smpl), dB & note utilities | WAV round-trip tests pass for all encodings |
| M3 | Processing | `AudioProcessor` (gain, fades, trim, normalize, mono/stereo, resample, mix), `LoudnessMeter` (peak/RMS/LUFS), `LoopTools`, interpolation kernels | LUFS matches EBU 3341 case; fade/normalize/loop-seam tests pass |
| M4 | Instruments | `Envelope` (ADSR/ADR), `Sample`/`SampleLoop`, `SampleZone`, round robins, `KeyMapper`, `VelocityCurve`, `Instrument` | Envelope shape, mapping and RR tests pass |
| M5 | Sequencing & rendering | `NoteEvent`, `Track`, `Sequence`, `StepPattern`, voice engine, `SequenceRenderer` (oneShot + seamless loop), choke, polyphony, `RenderResult` | Timing, tempo, loop-wrap, pitch accuracy and artifact tests pass |
| M6 | I/O & docs | `sampler_x_io.dart` (conditional imports), README, `doc/AGENT_GUIDE.md`, dartdoc on all public API, `example/` | `dart analyze` clean, `dart doc` builds, web test run passes |
| M7 | Flutter demo app | `sampler_x_demo/` for web/Android/iOS: drums + pitched instruments from `assets/`, feature screens, self-test, playback via `just_audio`, WAV save | App runs on web |
| M8 | Verification | builds for web, Android, iOS; performance check | All three builds succeed |
| M10 | Sample preparation (0.3.0) | `AudioAnalysis`, the preparing `AudioProcessor` functions, `SamplePrep`, `AudioDecoder`, `Mp3Codec` `maxSeconds`, `bin/encode_mp3.dart`, moved from Chord X Progressions | Tests pass on the VM, dart2js and dart2wasm; the app's prepared samples and renders are bit-identical; `encode_mp3` reproduces its MP3s byte for byte |
| M11 | Publishing (0.3.2) | pub.dev metadata, MIT licence, CHANGELOG, READMEs, CC0 test fixtures and CC0 demo samples, the GitHub repository | `dart pub publish --dry-run` passes; tests pass; the demo's 18 self tests pass on the CC0 samples |
| M12 | JSON (0.4.0) | `SamplerJson`: instruments and sequences to and from JSON, audio by reference or embedded, strict loading; `Sequence.explicitLengthBeats`; a demo self test | Round trips render bit-identically on the VM, dart2js and dart2wasm; the demo's 19 self tests pass |
| M13 | Takes (0.5.0) | `RoundRobinMemory` (stable keys, phrases, JSON, isolates), `Humanize`, `NoteEvent.gainDb`, `Sample.attackFrame`/`id`, `plan()`/`renderPlan()`, `ResampleCache` and the fine tuning step | 1,000-render acceptance tests pass on the VM, dart2js and dart2wasm; renders without the new features are bit-identical to 0.4.0; the demo's 20 self tests pass |
| M9 | MP3 decoding (0.2.0) | `Mp3Codec`: the pure-Dart Layer III decoder moved here from the Chord X Progressions app, its tests and embedded fixtures | Tests pass on the VM, dart2js and dart2wasm, bit-identical output |

## Status (2026-10-12)

All milestones complete. Package: 79 unit tests passing on the Dart VM, Chrome
(dart2js) and Chrome (dart2wasm). Demo app: 18/18 self tests pass on web
(headless Chrome), Android 16 emulator (profile) and iOS 17.5 simulator
(debug); release builds succeed for web, Android (APK) and iOS (unsigned).

## Status (2026-10-13)

M9 complete: `Mp3Codec` (version 0.2.0), moved from the Chord X Progressions
app. 88 unit tests pass on the VM; the MP3 tests also pass under dart2js and
dart2wasm (Node.js) with bit-identical output.

## Status (2026-10-14)

M10 complete: sample preparation (version 0.3.0), moved from Chord X
Progressions. 118 unit tests pass on the VM and the browser-safe ones under
dart2js and dart2wasm (Node.js). The app's golden test (every prepared
sample and two renders) passes unchanged on 0.3.0, and `encode_mp3` with
LAME 4.0 reproduces its 75 drum and block MP3s byte for byte.

## Status (2026-10-17)

0.3.1: `encode_mp3` gains `--sample-rate` (sinc resampling after the
downmix) and `--max-seconds` / `--max-fade-seconds` (a `LengthLimit`), for
Chord X Progressions' new drum kits, piano and crunch guitar. 119 unit tests
pass on the VM, 114 under dart2js and dart2wasm (Node.js). Defaults are
unchanged, so earlier encodes reproduce byte for byte.

## Status (2026-12-23)

M11: 0.3.2 is ready for pub.dev and pushed to
https://github.com/ltv-sudo/samplerx. The MP3 test fixtures and the demo
app's samples are now CC0 recordings from the Versilian Community Sample
Library (the demo uses a drum kit and a marimba with three velocity layers,
2.2 MB of MP3s made with `encode_mp3`). 119 unit tests pass on the VM; the
demo's 18 self tests pass on web.

## Status (2026-12-23, 0.4.0)

M12 complete: `SamplerJson` saves and loads instruments and sequences as
JSON, with audio by reference or embedded. 133 unit tests pass on the VM;
the JSON tests also pass under dart2js and dart2wasm (Chrome). The demo's
19 self tests pass on web (headless Chromium). 0.4.0 is prepared but not
published.

## Status (2026-12-28, 0.5.0)

M13: round robins continue across renders through a caller-owned
`RoundRobinMemory`, and `Humanize` varies timing, level and tuning per note.
173 unit tests pass on the VM and the 168 browser-safe ones under dart2js
and dart2wasm (Chromium). Renders that use
none of the new features match hashes recorded with 0.4.0. Humanized tuning
costs more than the 20 % target (about +100 % on a render that only plays
cached samples, measured with `tool/bench_humanize.dart`); see the
changelog. The demo's 20 self tests pass on web (headless Chromium). 0.5.0
is prepared but not published.

