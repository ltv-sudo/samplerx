## 0.5.0

Every render of a phrase can now sound like a new performance.

- **`RoundRobinMemory`**, passed as `RenderOptions.roundRobinMemory`, keeps
  round robins going across renders: `randomNoRepeat` never repeats a
  variation in a row, also from one render to the next, and `cycle`
  continues where the last render stopped. It finds zones by the new
  `SampleZone.roundRobinKey` and variations by the new `Sample.id`, so it
  works when zones and samples are rebuilt for every render.
  `KeyMapper.spread` and `drumKit` take a `roundRobinKeyPrefix`.
- **Phrases**: with `RenderOptions.phraseKey`, rendering a phrase again also
  avoids the variations it used last time, even with other phrases in
  between (the phrase rule wins when both can't be met).
- The memory can be copied and restored (to drop a take rendered ahead),
  cleared, saved with `toJson` / `RoundRobinMemory.fromJson`, and sent
  through isolates. It is bounded (`maxEntries`, least recently used first).
- **`Humanize(timingMs, levelDb, tuneCents)`** on `RenderOptions.humanize`,
  `Track.humanize` and `NoteEvent.humanize`: bounded random differences per
  note, with `keepFirstNote` and `keepNoteEnds`, and the presets
  `Humanize.subtle` and `Humanize.subtleBass`. Level never changes the
  velocity layer; a start before 0 is clamped (one-shot) or wrapped (loop).
  Round robins, timing, level and tuning use separate random streams.
- **`NoteEvent.gainDb`**: a per-note gain applied after zone selection.
- **`Sample.attackFrame`**: the note's start time is when the attack is
  heard, corrected for the playback rate, so variations with different
  lead-ins line up. A lead-in that does not fit before 0 is trimmed.
- **`SequenceRenderer.plan` and `renderPlan`**: decide every variation,
  start, gain and tuning first, edit the `RenderPlan`, then render it.
  `render()` does both, and `RenderResult.plan` shows what was rendered.
- **`ResampleCache`**: keeps pitch-shifted samples between renders, with a
  byte limit. Humanized tuning goes through a short 8-tap fine step on the
  cached copy instead of a new sinc resample per note. Its error against an
  exact resample is about −86 dB on tonal material and −58 dB on a cymbal.
  Measured with `tool/bench_humanize.dart` (Dart AOT, 6 notes, 10 s, mono,
  48 kHz, warm cache): 32 ms without humanizing, 32 ms with timing and
  level, about 60–75 ms with tuning too (+85 % to +115 %). That is above
  the 20 % target. An exact resample per note would take about 345 ms.
- JSON: the new sample, zone, track and event settings are saved and loaded
  (optional keys, written only when set; the format version stays 1).
- With none of this used, output is bit-identical to 0.4.0.
- The example app's drum kit has round-robin keys and sample ids, and a
  20th self test renders takes with a shared memory and humanizing.

## 0.4.0

- `SamplerJson` saves and loads instruments and sequences as JSON. Samples
  are referred to by name and resolved by the app on load (sync or async),
  or embedded as base64 WAV for self-contained files. Sequences can also be
  saved without their instruments, referring to them by name. Round trips
  render bit-identically; loading is strict, with errors that name the JSON
  path.
- `Sequence.explicitLengthBeats`: the length given to the constructor, or
  `null` when it is derived from the notes.
- The example app has a 19th self test that saves and loads its song and
  drum kit.

## 0.3.2

First release on pub.dev.

- Package metadata for pub.dev (repository, topics, screenshot) and the MIT
  licence.
- README rewritten with a feature overview, recipes and the example app.
- The MP3 test fixtures are now CC0 recordings from the Versilian Community
  Sample Library (`cymbal_48k.mp3`, `kick_44k.mp3`).
- `tool/benchmark.dart` renders with the example app's samples by default;
  `tool/analyze_assets.dart` was removed.
- The example app (`sampler_x_demo`) now ships with CC0 samples: a drum kit
  with round robins and a marimba with three velocity layers, as MP3s, so it
  runs from a fresh clone.

## 0.3.1

- `encode_mp3`: `--sample-rate` (sinc resampling after the downmix) and
  `--max-seconds` / `--max-fade-seconds` (a `LengthLimit`). Defaults are
  unchanged, so earlier encodes reproduce byte for byte.

## 0.3.0

- Sample preparation: `SamplePrep` recipes (`MonoConversion`, `OnsetTrim`,
  `LengthLimit`, `TailTrim`, `LevelTarget`, `TuningCorrection`),
  `AudioAnalysis` (pitch offset, onset, last sounding frame, channel
  correlation) and the matching `AudioProcessor` functions.
- `AudioDecoder` decodes WAV or MP3; `Mp3Codec.decode` takes `maxSeconds`.
- `dart run sampler_x:encode_mp3` prepares WAV recordings and encodes them
  as gapless mono MP3s with LAME.

## 0.2.0

- `Mp3Codec`: a pure-Dart, gapless MPEG-1/2 Layer III decoder ported from
  minimp3, bit-identical on the VM, dart2js and dart2wasm.

## 0.1.0

- `AudioBuffer`, `WavCodec` (PCM and float, `smpl` loops and root note).
- Processing: gain, fades, trims, normalization by peak, RMS or LUFS
  (ITU-R BS.1770-4), mono/stereo, resampling, mixing, loop tools.
- Instruments: `Sample`, `SampleLoop`, `SampleZone`, round robins, velocity
  layers, choke groups, `KeyMapper`, `VelocityCurve`, ADSR/ADR `Envelope`.
- Sequencing: `NoteEvent`, `Track`, `Sequence`, `StepPattern`, and
  `SequenceRenderer` with one-shot and seamless-loop rendering at any tempo.
- `RepeatedWav` for gapless loop playback, and the optional
  `sampler_x_io.dart` file entry point.
