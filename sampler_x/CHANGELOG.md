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
