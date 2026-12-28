# sampler_x

[![pub package](https://img.shields.io/pub/v/sampler_x.svg)](https://pub.dev/packages/sampler_x)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/ltv-sudo/samplerx/blob/main/sampler_x/LICENSE)
![platforms](https://img.shields.io/badge/platforms-web%20%7C%20android%20%7C%20ios%20%7C%20desktop-informational)

**A pure-Dart music sampler.** Load WAV or MP3 samples, map them to MIDI
notes, shape them with envelopes, sequence several instruments and render the
result to WAV, in memory, on every platform Flutter runs on.

Built to be driven by code: games with adaptive music, practice and
ear-training apps, procedural soundtracks, or anything that needs to put
sounds together at runtime. The API is small, immutable and deterministic,
and it comes with an [operational guide for AI coding agents](doc/AGENT_GUIDE.md).

<img src="https://raw.githubusercontent.com/ltv-sudo/samplerx/main/sampler_x/doc/images/demo_play.png" alt="The example app: drum pads with round robins and a pitched marimba keyboard" width="600">

## Features

| | |
|---|---|
| **Decoding** | WAV (8/16/24/32-bit PCM, 32-bit float, `smpl` loop points) and **MP3** through a pure-Dart, gapless Layer III decoder (ported from [minimp3](https://github.com/lieff/minimp3)). |
| **Instruments** | Zones by key and velocity, **round robins** (cycle, random, random without repeats), **velocity layers**, **choke groups**, per-sample fine tuning. |
| **New take every render** | A caller-owned `RoundRobinMemory` carries round robins across renders (by stable keys, so rebuilt zones and isolates work), with a **phrase** rule; `Humanize` adds bounded random **timing, level and tuning**; `Sample.attackFrame` lines up variations with different lead-ins; `plan()` / `renderPlan()` let you edit every decision before audio is rendered. |
| **Pitch-shifting** | Fill a whole keyboard from a few recorded notes with `KeyMapper.spread`; linear, cubic or band-limited **sinc** interpolation. |
| **Envelopes** | **ADSR** and **ADR**, per instrument or per zone, with a velocity curve. |
| **Seamless loops** | Sample loops with baked crossfades, continuous or sustain mode; sequences render as a one-shot or as a **gapless loop** whose tails wrap to the start. |
| **Sequencing** | Several instruments on tracks, events in beats, rendered at **any tempo**; `StepPattern` builds drum grids, melodies and chords from strings and lists. |
| **Processing** | Gain, fades, trims, mono/stereo, resampling, mixing; normalization by **peak, RMS or LUFS** (ITU-R BS.1770-4) with a peak ceiling. |
| **Sample preparation** | `SamplePrep` recipes cut the silence before the attack and after the tail, limit the length, downmix, level and correct the tuning. `dart run sampler_x:encode_mp3` turns WAV recordings into small, gapless MP3s (needs [LAME](https://lame.sourceforge.io)). |
| **Save and load** | Instruments and sequences as **JSON**: samples are referred to by name (your app supplies the audio on load) or embedded as base64 WAV for self-contained files. Strict loading with errors that name the JSON path. |
| **Output** | Float buffers, **WAV bytes** that `just_audio`, `audioplayers` and every player read, and optional file saving. |

No playback, notation or UI: sampler_x renders, and the audio package of your
choice plays the result.

## Platforms

Pure Dart with no platform channels: Flutter **web** (JS and Wasm),
**Android**, **iOS**, desktop, and the Dart VM. The core library has no
platform-specific imports. The only dependency, `package:web`, is used by the
optional `sampler_x_io.dart` entry point to download files in a browser.

## Install

```bash
flutter pub add sampler_x     # or: dart pub add sampler_x
```

```dart
import 'package:sampler_x/sampler_x.dart';
```

## Quick start

A drum loop and a chord, rendered to a WAV you can hand to any player:

```dart
import 'dart:typed_data';
import 'package:sampler_x/sampler_x.dart';

Uint8List renderGroove(Uint8List kickBytes, Uint8List snareBytes, Uint8List c4Bytes) {
  final drums = Instrument(
    name: 'Drums',
    envelope: Envelope.none,
    zones: KeyMapper.drumKit({
      GmDrums.kick: [Sample(AudioDecoder.decode(kickBytes))],   // WAV or MP3
      GmDrums.snare: [Sample(AudioDecoder.decode(snareBytes))],
    }),
  );

  final keys = Instrument(
    name: 'Keys',
    // One recording at C4, pitch-shifted over C3..C6.
    zones: KeyMapper.spread({60: [Sample(AudioDecoder.decode(c4Bytes), rootNote: 60)]},
        lowNote: 48, highNote: 84),
    envelope: const Envelope.adsr(attackSeconds: 0.01, releaseSeconds: 0.5),
  );

  final song = Sequence(tempoBpm: 120, lengthBeats: 8, tracks: [
    Track(instrument: drums, events: [
      ...StepPattern.parse('x...x...x...x...|x...x...x...x...', note: GmDrums.kick),
      ...StepPattern.parse('....x.......x...|....x.......x...', note: GmDrums.snare),
    ]),
    Track(instrument: keys, events: StepPattern.chord([60, 64, 67], startBeat: 0, durationBeats: 8)),
  ]);

  final result = const SequenceRenderer().render(
    song,
    const RenderOptions(
      tempoBpm: 100,                         // any tempo, independent of the sequence's
      mode: RenderMode.loop,                 // tails wrap around: a seamless loop
      normalizeMode: NormalizationMode.lufs,
      normalizeTargetDb: -14,
      peakCeilingDb: -1,
    ),
  );
  return result.toWav();
}
```

## More recipes

**One note, for a UI pad or a sound effect:**

```dart
final AudioBuffer note = const SequenceRenderer().renderNote(keys,
    note: NoteNames.parse('E4'), velocity: 100, durationSeconds: 0.5);
final Uint8List wav = note.toWavBytes();
```

**Round robins, a ghost-note velocity layer and a hi-hat choke:**

```dart
SampleZone hits(List<Sample> s, int note, {int lowVel = 1, int highVel = 127, int? choke}) =>
    SampleZone(samples: s, lowNote: note, highNote: note, rootNote: note,
        lowVelocity: lowVel, highVelocity: highVel, pitchTracking: 0,
        triggerMode: TriggerMode.oneShot, roundRobinMode: RoundRobinMode.randomNoRepeat,
        chokeGroup: choke);

final kit = Instrument(name: 'Kit', envelope: Envelope.none, zones: [
  hits(snares, GmDrums.snare, lowVel: 41),
  hits(ghostSnares, GmDrums.snare, highVel: 40),
  hits(closedHats, GmDrums.closedHiHat, choke: 1),
  hits(openHats, GmDrums.openHiHat, choke: 1),
]);
```

**A new performance on every render** (strummed chord, round robins that
never repeat in a row, subtle humanizing, a steady bass):

```dart
final memory = RoundRobinMemory();            // keep it; save with toJson()
final cache = ResampleCache();                // pitch-shifted samples, reused

Uint8List strum(List<NoteEvent> notes) {
  final guitar = Instrument(name: 'Guitar', zones: KeyMapper.spread(
      {for (final e in recordings.entries)        // root -> variations
        e.key: [for (final (i, b) in e.value.indexed)
            Sample(b, rootNote: e.key, id: '${e.key}-$i', attackFrame: attacks[b])]},
      roundRobinMode: RoundRobinMode.randomNoRepeat, roundRobinKeyPrefix: 'gtr'));
  final song = Sequence(tempoBpm: 120, tracks: [Track(instrument: guitar, events: notes)]);
  final plan = const SequenceRenderer().plan(song, RenderOptions(
      roundRobinMemory: memory, phraseKey: 'Em', resampleCache: cache,
      humanize: const Humanize.subtle(noteSpacingMs: 25, keepFirstNote: true)));
  // Your own rules after the dice: keep the top string the loudest.
  final top = plan.notes.last;
  top.gainDb = plan.notes.map((n) => n.gainDb).reduce(math.max) + 1;
  return const SequenceRenderer().renderPlan(plan).toWav();
}
```

**Prepare raw recordings** (trim, limit, level, retune) before mapping them:

```dart
const prep = SamplePrep(
  onset: OnsetTrim(),                               // cut what precedes the attack
  length: LengthLimit(maxSeconds: 3, fadeOutSeconds: 0.3),
  tail: TailTrim(),                                 // cut the inaudible tail
  level: LevelTarget(targetDb: -20, mode: NormalizationMode.lufs),
  tuning: TuningCorrection(),                       // measure and fix the pitch
);
final Sample a3 = prep.decode(bytes, name: 'A3', rootNote: 57);
```

**A sustained note from a decaying sample** with a crossfaded loop:

```dart
final pad = sample.copyWith(
  loop: SampleLoop.fromSeconds(startSeconds: 0.6, endSeconds: 1.6,
      crossfadeSeconds: 0.15, sampleRate: sample.sampleRate),
);
```

**Save and load as JSON**, for user projects or presets:

```dart
// Samples are referred to by Sample.name; nothing but settings is written.
final String text = SamplerJson.encode(SamplerJson.sequenceToJson(song));

// On load, map each reference back to audio you have decoded…
final Sequence song2 = SamplerJson.sequenceFromJson(SamplerJson.decode(text),
    resolveAudio: (ref) => buffers[ref]!);

// …or store the audio inside the file (base64 WAV, lossless by default).
final kitJson = SamplerJson.instrumentToJson(kit, embedAudio: true);
final Instrument kit2 = SamplerJson.instrumentFromJson(kitJson);
```

**Render off the UI thread** on Android and iOS:

```dart
final result = await Isolate.run(() => const SequenceRenderer().render(song));
```

Playback with `just_audio` or `audioplayers`, gapless loop playback, and
saving files are covered step by step in the
[agent guide, section 9](doc/AGENT_GUIDE.md#9-output-recipes).

## Example app

[`sampler_x_demo`](https://github.com/ltv-sudo/samplerx/tree/main/sampler_x_demo)
is a Flutter app for web, Android and iOS that exercises every feature with
real recordings: drum pads with round robins, ghost notes and a hi-hat choke,
a marimba with three velocity layers pitch-shifted over five octaves, a
processing lab (fades, peak/RMS/LUFS), an envelope and loop editor, an 8-bar
multi-track song rendered at any tempo and played back gaplessly, and 20
automated self tests. It runs from a fresh clone:

```bash
git clone https://github.com/ltv-sudo/samplerx.git
cd samplerx/sampler_x_demo
flutter run -d chrome
```

A smaller, file-free tour is in [example/sampler_x_example.dart](example/sampler_x_example.dart)
(`dart run example/sampler_x_example.dart`).

## Documentation

- **[doc/AGENT_GUIDE.md](doc/AGENT_GUIDE.md)**: the complete usage contract,
  with ground rules, units, recipes and troubleshooting. Start here,
  especially if you are an AI agent.
- [API reference](https://pub.dev/documentation/sampler_x/latest/): every
  public symbol is documented, with units in the names
  (`...Seconds`, `...Beats`, `...Db`, `...Cents`).
- [SPEC.md](https://github.com/ltv-sudo/samplerx/blob/main/SPEC.md): the
  technical specification.

## Development

```bash
dart test                                  # VM
dart test -p chrome                        # web (dart2js)
dart test -p chrome --compiler dart2wasm   # web (Wasm)
dart run tool/embed_test_fixtures.dart     # after changing test/fixtures/
dart run tool/benchmark.dart               # renders with the example app's samples
dart compile exe tool/bench_humanize.dart -o /tmp/bench && /tmp/bench  # cost of humanizing
```

## Credits

- The MP3 decoder is a port of [minimp3](https://github.com/lieff/minimp3)
  by lieff, released under CC0.
- The test fixtures and the example app's samples come from the
  [Versilian Community Sample Library](https://github.com/sgossner/VCSL) by
  Versilian Studios, released under
  [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).

## License

[MIT](LICENSE)
