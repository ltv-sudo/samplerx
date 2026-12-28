<h1 align="center">Sampler X</h1>

<p align="center">
  <b>A pure-Dart music sampler for Flutter on web, Android and iOS.</b><br>
  Load WAV or MP3 samples, map them to MIDI notes, sequence instruments and render to WAV, in memory, on every platform.
</p>

<p align="center">
  <a href="https://pub.dev/packages/sampler_x"><img src="https://img.shields.io/pub/v/sampler_x.svg" alt="pub package"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/platforms-web%20%7C%20android%20%7C%20ios%20%7C%20desktop-informational" alt="platforms">
</p>

<p align="center">
  <img src="sampler_x/doc/images/demo_play.png" alt="The example app: drum pads and a marimba keyboard" width="600">
</p>

Sampler X is meant to be driven by code: adaptive game music, practice and
ear-training apps, procedural soundtracks, or any app that builds sound at
runtime. It has no platform channels and no native code, its API is
immutable and deterministic, and it ships with a
[guide written for AI coding agents](sampler_x/doc/AGENT_GUIDE.md).

## Highlights

- **WAV and MP3 decoding** in pure Dart, including a gapless MP3 decoder.
- **Instruments** with key and velocity zones, **round robins**, **velocity
  layers**, **choke groups** and fine tuning.
- **A new take on every render**: round robins that carry over between
  renders (also with rebuilt zones and in isolates), phrase-aware picks,
  bounded **humanizing** of timing, level and tuning, attack points that
  line up variations, and a plan you can edit before rendering.
- **Pitch-shifting** to fill a keyboard from a few recorded notes, with sinc
  interpolation.
- **ADSR and ADR envelopes** and **seamless crossfaded sample loops**.
- **Multi-instrument sequencing** in beats, rendered at **any tempo** as a
  one-shot or a **gapless loop**.
- **Processing and preparation**: fades, trims, resampling, and
  **peak, RMS or LUFS** normalization; recipes that trim, level and retune
  raw recordings; a CLI that turns WAVs into compact MP3s.
- **Save and load** instruments and sequences as **JSON**, with samples
  referred to by name or embedded.
- **Output** as float buffers or WAV bytes for `just_audio`, `audioplayers`
  or any player.

## Quick start

```bash
flutter pub add sampler_x
```

```dart
import 'package:sampler_x/sampler_x.dart';

final drums = Instrument(
  name: 'Drums',
  envelope: Envelope.none,
  zones: KeyMapper.drumKit({
    GmDrums.kick: [Sample(AudioDecoder.decode(kickBytes))],
    GmDrums.snare: [Sample(AudioDecoder.decode(snareBytes))],
  }),
);

final song = Sequence(tempoBpm: 120, lengthBeats: 4, tracks: [
  Track(instrument: drums, events: [
    ...StepPattern.parse('x...x...x...x...', note: GmDrums.kick),
    ...StepPattern.parse('....x.......x...', note: GmDrums.snare),
  ]),
]);

final wav = const SequenceRenderer()
    .render(song, const RenderOptions(mode: RenderMode.loop))
    .toWav(); // play it with just_audio, audioplayers, ...
```

More recipes are in the [package README](sampler_x/README.md), and the full
contract is in the [agent guide](sampler_x/doc/AGENT_GUIDE.md).

## Repository layout

| Folder | What it is |
|---|---|
| [`sampler_x/`](sampler_x) | The Dart package published on pub.dev: library, tests, docs, the `encode_mp3` tool. |
| [`sampler_x_demo/`](sampler_x_demo) | The example Flutter app (web, Android, iOS) with CC0 drum and marimba samples and 20 self tests. |
| [`SPEC.md`](SPEC.md) | The technical specification. |
| [`PLAN.md`](PLAN.md) | Milestones and status. |
| [`AGENTS.md`](AGENTS.md) | Rules for coding agents working in this repository. |

## Run the example app

```bash
git clone https://github.com/ltv-sudo/samplerx.git
cd samplerx/sampler_x_demo
flutter run -d chrome          # or an Android / iOS device
```

## Credits

- MP3 decoding is a port of [minimp3](https://github.com/lieff/minimp3) by
  lieff (CC0).
- The example app's samples and the test fixtures come from the
  [Versilian Community Sample Library](https://github.com/sgossner/VCSL) by
  Versilian Studios, released under
  [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). The
  [sample list](sampler_x_demo/assets/samples/README.md) names the source of
  every file.

## License

[MIT](LICENSE). Use it for anything; keep the copyright notice.
