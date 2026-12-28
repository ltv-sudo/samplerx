# sampler_x — Guide for AI coding agents

This document is the **operational contract** of `sampler_x`. Follow it
literally. Every public symbol named here exists in
`package:sampler_x/sampler_x.dart` unless marked *(io)*, which lives in
`package:sampler_x/sampler_x_io.dart`.

---

## 0. Ground rules

1. **Offline only.** `sampler_x` renders audio into memory. It never plays
   sound. To hear a result, hand `RenderResult.toWav()` bytes to a player
   package (recipes in §9).
2. **Pure Dart, all platforms.** Safe in Flutter web (JS and Wasm), Android,
   iOS, desktop and plain Dart. Import `sampler_x_io.dart` only if you need
   files.
3. **Immutable values.** `AudioBuffer`, `Sample`, `SampleZone`,
   `Instrument`, `NoteEvent`, `Track`, `Sequence`, `RenderOptions`,
   `Humanize` are never modified by the library. Processing returns new
   objects. Use `copyWith` to derive variants. The exceptions are the
   caller-owned state objects `RoundRobinMemory` and `ResampleCache`, which
   a render updates, and `RenderPlan`, which you may edit (§8.1).
4. **Units are in the names.** `...Seconds`, `...Beats`, `...Frames`,
   `...Db`, `...Bpm`, `...Cents`. Beats are quarter notes. Gains are dB
   (0 = unity). Pan is −1 (left) … +1 (right). MIDI note 60 = C4.
5. **Deterministic.** The same inputs, `RenderOptions.seed` and
   `RoundRobinMemory` state produce bit-identical output.
6. **Validation is eager.** Constructors throw `ArgumentError`/`RangeError`
   with a message naming the bad parameter. WAV parsing throws
   `FormatException`. Rendering valid objects never throws.
7. **No name clashes with player packages.** Loop behaviour is
   `SampleLoopMode` (not `LoopMode`), so `sampler_x` and `just_audio` can be
   imported together without prefixes.
8. **Rendering is synchronous** and CPU-heavy. In Flutter on Android/iOS run
   it with `await Isolate.run(() => ...)` (or `compute`). On web it runs on
   the main thread; keep renders short or show a progress indicator.

### Installing

```bash
flutter pub add sampler_x     # Flutter app (web, Android, iOS, desktop)
dart pub add sampler_x        # plain Dart
```

Then `import 'package:sampler_x/sampler_x.dart';`. No platform setup is
needed for the core library; playback and file saving are the app's job
(§9).

---

## 1. Pipeline at a glance

```
WAV bytes ──WavCodec.decode──▶ AudioBuffer ──AudioProcessor.*──▶ AudioBuffer
  (or MP3 bytes ──Mp3Codec.decode──▶)                               │
                                                                    │
                                                         Sample(buffer, rootNote, loop)
                                                                    │
                                 SampleZone(samples: [...round robins], key/vel range)
                                                                    │
                                     Instrument(zones, envelope, polyphony, ...)
                                                                    │
                       Track(instrument, events: [NoteEvent ...]) × N
                                                                    │
                                     Sequence(tracks, tempoBpm, lengthBeats)
                                                                    │
                       SequenceRenderer().render(sequence, RenderOptions(...))
                        (= renderPlan(plan(sequence, options)), §8.1)
                                                                    │
                     RenderResult ── .buffer (AudioBuffer) / .toWav() (Uint8List)
```

Instruments and sequences save to and load from JSON with `SamplerJson`
(§13).

---

## 2. Loading audio

```dart
import 'package:flutter/services.dart' show rootBundle;
import 'package:sampler_x/sampler_x.dart';

Future<Uint8List> asset(String path) async =>
    (await rootBundle.load(path)).buffer.asUint8List();

final AudioBuffer buffer = WavCodec.decode(await asset('assets/kick.wav'));
final Sample kick = Sample.fromWav(await asset('assets/kick.wav'), name: 'kick', rootNote: 36);
```

- Supported input: WAV PCM 8/16/24/32-bit, float 32/64-bit, mono…8 channels,
  any sample rate; and MP3 (MPEG-1/2/2.5 Layer III, mono or stereo) through
  `Mp3Codec.decode(bytes)`, which returns an `AudioBuffer`.
  `AudioDecoder.decode(bytes)` takes either.
- `maxFrames` or `maxSeconds` decode only the start (a WAV is decoded whole,
  then cut). AAC/OGG/FLAC are
  **not** supported; convert first.
- MP3 decoding is gapless: files with a LAME tag (LAME and encoders built on
  it) decode to exactly the frames that were encoded, without the encoder
  delay and padding. Pass `maxFrames` to decode only the start of a long
  file (the result equals the start of the full decode). Output is
  bit-identical on the VM, dart2js and dart2wasm.
- `WavCodec.inspect(bytes)` returns `WavInfo` (rate, channels, bit depth,
  frames, `smpl` loops, MIDI root) without decoding.
- `Sample.fromWav` uses an embedded `smpl` loop and root note when present
  (unless you pass `loop`/`rootNote` or `useEmbeddedLoop: false`).
- Native file paths *(io)*: `await readAudioFile('/abs/path.wav')`
  (throws `UnsupportedError` on web).

`AudioBuffer` essentials: `sampleRate`, `channelCount`, `frameCount`,
`durationSeconds`, `channel(i)` (live `Float32List`), `toInterleaved()`,
`toInt16Interleaved()`, `slice(start, end)`, `copy()`,
`toWavBytes(encoding: ...)`, constructors `AudioBuffer(channels, sampleRate:)`,
`.mono`, `.silent`, `.fromInterleaved`.

---

## 3. Processing samples

All in `AudioProcessor` (static, pure):

| Task | Call |
|---|---|
| Fade in 5 ms | `AudioProcessor.fadeIn(b, 0.005)` |
| Fade out 200 ms, natural curve | `AudioProcessor.fadeOut(b, 0.2, curve: FadeCurve.exponential)` |
| Peak normalize to −1 dBFS | `AudioProcessor.normalize(b, mode: NormalizationMode.peak, targetDb: -1)` |
| RMS normalize to −18 dBFS | `AudioProcessor.normalize(b, mode: NormalizationMode.rms, targetDb: -18)` |
| LUFS normalize to −16 LUFS without exceeding −1 dBFS | `AudioProcessor.normalize(b, mode: NormalizationMode.lufs, targetDb: -16, peakCeilingDb: -1)` |
| Gain change | `AudioProcessor.applyGain(b, -6)` |
| Cut silence | `AudioProcessor.trimSilence(b, thresholdDb: -60)` |
| Cut range | `AudioProcessor.trim(b, startFrame: 0, endFrame: 44100)` |
| Mono / stereo | `AudioProcessor.toMono(b)`, `AudioProcessor.toStereo(b)` |
| Sample-rate conversion | `AudioProcessor.resample(b, 48000)` |
| Sum buffers | `AudioProcessor.mix([a, b])` |
| Reverse | `AudioProcessor.reverse(b)` |

### Preparing recorded samples

Recordings start before their attack (every note would be late), run on
after they fade, and sit at different levels and slightly off pitch. Say
how to prepare each kind once, as a `SamplePrep`, and use it everywhere:

```dart
const kick = SamplePrep(
  onset: OnsetTrim(),                                    // cut to 1 ms before the attack
  length: LengthLimit(maxSeconds: 0.8, fadeOutSeconds: 0.8 / 3),
);
const pitched = SamplePrep(
  onset: OnsetTrim(),
  length: LengthLimit(maxSeconds: 3.5, fadeOutSeconds: 1.2, fadeOnlyIfCut: false),
  level: LevelTarget(targetDb: -20, measureSeconds: 0.4), // level the attack
  tuning: TuningCorrection(),                             // sets Sample.tuneCents
);
final k = kick.decode(kickBytes, name: 'kick', rootNote: 36);     // WAV or MP3
final c3 = pitched.decode(c3Bytes, name: 'C3', rootNote: 48);
final strum = const SamplePrep(onset: OnsetTrim())
    .decode(strumBytes, minSeconds: 2);                   // decode only the first 2 s
```

The pieces work alone too: `AudioProcessor.trimLeadingSilence`,
`trimTrailingSilence`, `limitLength`, `downmixToMono`, `normalize(...,
measureEndFrame:)`, `sharedNormalizationGainDb` (one gain for an intro and a
loop), `fitLength`, `concat`; and `AudioAnalysis.onsetFrame`,
`lastSoundingFrame`, `channelCorrelation`, `pitchOffsetCents`. Their
thresholds are relative to the buffer's peak. To turn WAV recordings into
gapless mono MP3s: `dart run sampler_x:encode_mp3 <wav files or folders>`
(needs LAME; `--sample-rate <hz>` resamples, `--max-seconds <s>` limits the
length).

Measurements in `LoudnessMeter`: `peakDb(b)`, `peak(b)` (linear), `rmsDb(b)`,
`integratedLufs(b)` (ITU-R BS.1770-4, gated). Silence returns
`double.negativeInfinity`. `AudioProcessor.measure(b, mode)` and
`AudioProcessor.normalizationGainDb(...)` expose the numbers used by
`normalize`.

`FadeCurve`: `linear`, `equalPower` (default), `exponential` (t²),
`sCurve`. Fades always reach exactly 0 at the outer edge.

Conversions: `dbToGain`, `gainToDb`, `midiNoteToFrequency`,
`frequencyToMidiNote`, `semitonesToRatio`, `NoteNames.parse('F#3')`,
`NoteNames.name(66)`. `NoteNames.parse` accepts `#`, `s` (sharp) and `b`
(flat): `'Cs4' == 'C#4' == 'Db4' == 61`.

---

## 4. Samples and seamless loops

```dart
final sample = Sample(
  buffer,
  name: 'pad C3',
  rootNote: 48,           // pitch of the recording
  tuneCents: -7,          // recording is 7 cents sharp → correct it
  gainDb: 0,
  startFrame: 0,          // playback range (end exclusive)
  endFrame: null,
  id: 'pad-C3-1',         // stable name for round-robin memory and caches
  attackFrame: null,      // frame where the attack is heard (null = startFrame)
  loop: SampleLoop.fromSeconds(
    startSeconds: 1.20, endSeconds: 3.80, crossfadeSeconds: 0.08,
    sampleRate: buffer.sampleRate,
    mode: SampleLoopMode.continuous,      // or SampleLoopMode.sustain
  ),
);
```

- `SampleLoopMode.continuous`: loops until the envelope release ends the voice.
- `SampleLoopMode.sustain`: loops while the key is held, then plays the rest of the
  sample after the loop end (good for recorded releases).
- `crossfadeFrames > 0` bakes an equal-power crossfade into
  `sample.playbackBuffer` once; the seam becomes sample-continuous.
  Requirements: `crossfadeFrames ≤ loop.startFrame` and `≤ loop length`.
- Choose loop points with `LoopTools.nearestZeroCrossing(buffer, frame)`
  and verify with `LoopTools.seamJump(...)` vs `LoopTools.maxStepInside(...)`.
- `id`: a stable name for the recording. `RoundRobinMemory` and
  `ResampleCache` use it, so they keep working when samples are rebuilt.
  Samples with the same id must hold the same audio.
- `attackFrame`: where the attack is heard (after a breath, pick noise or
  swell). A note's start time then means *when the attack is heard*:
  playback starts earlier by the lead-in (`leadInFrames`), corrected for the
  playback rate, so variations with different lead-ins land together. A
  lead-in that does not fit before time 0 is trimmed (one-shot) or wrapped
  to the end (loop).
- Looping requires a gated note: a looping sample in a `TriggerMode.oneShot`
  zone is played as `gate` (otherwise it would never stop).

---

## 5. Zones, round robins, key ranges

```dart
SampleZone(
  samples: [hit1, hit2, hit3],          // >1 = round-robin variations
  lowNote: 38, highNote: 38,            // inclusive key range
  lowVelocity: 1, highVelocity: 127,    // inclusive velocity range (layers)
  rootNote: 38,                         // overrides Sample.rootNote
  pitchTracking: 0,                     // 0 = no pitch change across keys
  triggerMode: TriggerMode.oneShot,     // ignore note-off (drums)
  roundRobinMode: RoundRobinMode.randomNoRepeat,
  chokeGroup: 1,                        // same group = cut each other
  envelope: null,                       // null = instrument envelope
  gainDb: 0, pan: 0,
)
```

- Pitch for MIDI note *n*: `(n − root) × pitchTracking` semitones
  `+ sample.tuneCents/100 + event.detuneCents/100`.
- **Round robin modes**: `cycle` (in order), `random`, `randomNoRepeat`.
  History is kept per zone (shared by tracks using the same zone); random
  choices use `RenderOptions.seed`. Without a `RoundRobinMemory` it lasts
  one render; with one it carries over between renders (§8.1). Give zones a
  `roundRobinKey` (and samples an `id`) so the memory recognises them when
  they are rebuilt; `KeyMapper.spread`/`drumKit` take
  `roundRobinKeyPrefix: 'gtr'` and name the zones `'gtr:<root>'`.
- **Velocity layers**: give zones disjoint velocity ranges on the same keys.
  Overlapping zones all sound (layering).
- **Fill a MIDI range by pitch-shifting**:
  `KeyMapper.spread({48: [c3a, c3b], 52: [e3], 55: [g3]}, lowNote: 36, highNote: 96)`
  gives one zone per root covering the nearest keys; ties go to the lower
  root. `maxShiftSemitones: 6` leaves keys further away unmapped.
- **Drum kit**: `KeyMapper.drumKit({GmDrums.kick: [...], GmDrums.snare: [...]},
  chokeGroups: {GmDrums.closedHiHat: 1, GmDrums.openHiHat: 1})` → one-shot,
  fixed-pitch zones. `GmDrums` holds General MIDI note numbers. For velocity
  layers in a kit, build extra `SampleZone`s yourself (see §10).

---

## 6. Envelopes

```dart
const Envelope.adsr(attackSeconds: 0.01, decaySeconds: 0.2, sustainLevel: 0.6,
    releaseSeconds: 0.5, curve: EnvelopeCurve.exponential);
const Envelope.adr(attackSeconds: 0.0, decaySeconds: 1.2, releaseSeconds: 0.1);
Envelope.none; // as recorded, 2 ms declick release
```

- ADSR: linear attack 0→1, decay 1→sustain, hold sustain while the note is
  held, release from the current level to 0 after note-off.
- ADR: linear attack, decay 1→0 **even while held** (voice ends when decay
  ends); note-off earlier triggers release from the current level.
- `EnvelopeCurve.exponential` (default) or `linear` shapes decay/release;
  both reach exactly 0 at the end of the stage.
- Release < `RenderOptions.declickSeconds` (2 ms) is raised to it and made
  linear, so notes never click.
- One-shot zones ignore note-off: the envelope runs attack/decay(/sustain)
  until the sample ends (ADR may end it earlier).
- `envelope.levelAt(seconds, noteOffSeconds: x)` returns the curve for plots.

---

## 7. Instruments

```dart
final inst = Instrument(
  name: 'Blocks',
  zones: zones,
  envelope: const Envelope.adsr(releaseSeconds: 0.6),
  gainDb: 0, pan: 0,
  maxPolyphony: 64,                       // per track; oldest voice is faded out
  velocityCurve: const VelocityCurve(sensitivity: 1.0), // gain = lerp(1, (v/127)², s)
  chokeFadeSeconds: 0.01,
  interpolation: Interpolation.sinc,      // linear | cubic | sinc (default)
);
inst.zonesFor(60, 100); inst.noteRange; inst.playableNotes;
```

Velocity 127 → gain 1.0; velocity 64 → 0.25 (−12 dB) at sensitivity 1.
Use `sensitivity: 0` to ignore velocity.

Pan law: constant-power with **unity at centre** (a centred mono sample has
the same level in both channels as the original; hard-panned sides are at
unity and the other side silent). Stereo samples are balanced, not
re-panned. Pans of zone + instrument + track are added, then clamped.

---

## 8. Sequences and rendering

```dart
final seq = Sequence(
  tempoBpm: 120,             // default tempo (overridable at render time)
  lengthBeats: 16,           // loop/musical length; null = last note rounded up to a bar
  beatsPerBar: 4,
  tracks: [
    Track(instrument: drums, events: [
      ...StepPattern.parse('x...x...x...x...', note: GmDrums.kick),       // 16ths
      ...StepPattern.parse('....X.......X...', note: GmDrums.snare),
    ]),
    Track(instrument: keys, gainDb: -3, pan: 0.2, events: [
      ...StepPattern.chord([48, 52, 55], startBeat: 0, durationBeats: 4),
      ...StepPattern.melody([72, 74, null, 76], stepBeats: 0.5, startBeat: 4),
      const NoteEvent(note: 79, startBeat: 8, durationBeats: 2, velocity: 90,
          detuneCents: 0, gainDb: 0),   // gainDb: level after zone selection
    ]),
  ],
);

const renderer = SequenceRenderer();
final RenderResult result = renderer.render(seq, const RenderOptions(
  sampleRate: 44100, channels: 2,
  tempoBpm: 96,                      // render tempo (overrides seq.tempoBpm)
  mode: RenderMode.loop,             // or RenderMode.oneShot (default)
  maxTailSeconds: 10,
  masterGainDb: 0,
  normalizeMode: NormalizationMode.lufs, normalizeTargetDb: -14, peakCeilingDb: -1,
  declickSeconds: 0.002,
  seed: 0,
  // humanize: Humanize(...), roundRobinMemory: memory, phraseKey: 'intro',
  // resampleCache: cache   (§8.1)
));
```

`StepPattern.parse` characters: `x` hit (velocity 100), `X` accent (127),
`o` ghost (45), `.`/`-` rest; spaces, `|`, newlines ignored. Defaults:
`stepBeats: 0.25`, gate = one step. Also `StepPattern.melody`,
`StepPattern.chord`, `StepPattern.repeat(events, times:, everyBeats:)`,
`NoteEvent.shifted(beats)`.

Rules:
- Event frame = `round(startBeat × 60 / tempo × sampleRate)` (sample
  accurate). Events starting at or after `lengthBeats` are skipped and
  counted in `result.skippedEvents` (as are notes no zone covers).
- `RenderMode.oneShot`: output = musical length + natural tail
  (≤ `maxTailSeconds`, faded if cut).
- `RenderMode.loop`: output is **exactly** the musical length; anything
  ringing past the end is mixed back into the start, so looping the file is
  seamless. `result.toWav()` adds a `smpl` loop chunk.
- Muted tracks (`muted: true`) are skipped.
- `result.buffer`, `result.toWav(encoding: WavEncoding.pcm16 | pcm24 | float32 ...)`,
  `result.durationSeconds`, `result.tempoBpm`, `result.voiceCount`,
  `result.peakDb`, `result.clipped` (true if any |sample| > 1.0 — fix with
  `normalizeMode` or `masterGainDb`), `result.loopStartFrame`,
  `result.loopEndFrame`, `result.musicalLengthFrames`, `result.appliedGainDb`.
- One note preview: `renderer.renderNote(inst, note: 60, velocity: 100,
  durationSeconds: 1, tailSeconds: 2)` → `AudioBuffer`.
- `result.plan` is the `RenderPlan` that was rendered (§8.1).

### 8.1 A new take on every render: memory, humanizing, plans

Rendering the same phrase again (a strummed chord, a drum fill) should sound
like a new performance. Four pieces work together:

```dart
final memory = RoundRobinMemory();    // keep for the app's lifetime; toJson() to save
final cache = ResampleCache();        // pitch-shifted samples, reused (one per isolate)

RenderResult take(Sequence strum) => const SequenceRenderer().render(strum, RenderOptions(
  roundRobinMemory: memory,           // round robins continue across renders
  phraseKey: 'Em-strum',              // this phrase avoids its own last picks
  resampleCache: cache,
  humanize: const Humanize.subtle(noteSpacingMs: 25, keepFirstNote: true),
));
```

**`RoundRobinMemory`** (caller-owned, updated by every render):
- `randomNoRepeat` never plays the same variation twice in a row for a zone,
  within a render or from one render to the next. `cycle` continues where
  the last render stopped. One variation: always played.
- `phraseKey`: rendering the phrase again also avoids the variation it used
  last time at each position (the k-th note of the phrase in a zone), even
  with other phrases rendered in between. If both rules can't be met, the
  phrase rule wins.
- Keys: zones by `SampleZone.roundRobinKey`, variations by `Sample.id`.
  Without them: object identity and index (lost when rebuilt, not saved).
- `copy()` / `restore(snapshot)` to drop a take rendered ahead but never
  played; `clear()`; `toJson()` / `RoundRobinMemory.fromJson(json)`;
  `takes` counts renders. Bounded by `maxEntries` (least recently used go
  first). The take counter is mixed into the random seeds, so renders with
  the same `seed` differ, and the same seed + memory state repeat exactly.
- Isolates: the memory is copied in and out like any object. Return it:
  `final (wav, mem) = await Isolate.run(() { final r = renderer.render(seq,
  RenderOptions(roundRobinMemory: m)); return (r.toWav(), m); });` then keep
  `mem` (or `memory.restore(mem)`).

**`Humanize(timingMs:, levelDb:, tuneCents:, keepFirstNote:, keepNoteEnds:)`**:
- Each value is a hard maximum either way (triangular distribution, mean 0).
  `Humanize.subtle(noteSpacingMs: s)` = ±(2 ms + 6 % of s), ±2 dB, ±4 cents;
  `Humanize.subtleBass(...)` = ±0.5 dB, ±1.5 cents. Default: off.
- Where: `RenderOptions.humanize` (all tracks) < `Track.humanize` <
  `NoteEvent.humanize` (per note maximums only; the two flags come from the
  track or render setting).
- Level is a gain after zone selection: it never changes the velocity or
  the velocity layer. `NoteEvent.gainDb` is the fixed counterpart.
- Tuning adds to `detuneCents`, `Sample.tuneCents` and the zone's shift.
- Timing moves the start (the moment the attack is heard).
  `keepFirstNote`: each track's earliest note stays exactly in place.
  `keepNoteEnds`: note-offs stay where written. A start before 0 is clamped
  (one-shot) or wrapped to the end (loop).
- Notes that start together get independent values. Round robins, timing,
  level and tuning use separate random streams: turning one on never
  changes the others.

**Plan, edit, render.** `renderer.plan(sequence, options)` returns a
`RenderPlan` without rendering: `plan.notes` lists every `PlannedNote` with
`track`, `event`, `note`, `velocity`, `layers` (`PlannedLayer.zone`,
`PlannedLayer.sample`: indices into `Instrument.zones` / `SampleZone.samples`),
`startFrame` (attack time, output frames), `endFrame` (note-off), `gainDb`
(note gain + humanized level), `cents` (detune + humanized tuning), and the
drawn values `timingOffsetFrames`, `humanizeLevelDb`, `humanizeCents`. The
editable fields are `startFrame`, `endFrame`, `gainDb`, `cents` and a
layer's `sample`. Then `renderer.renderPlan(plan)`. `plan()` already updates
the memory.

```dart
final plan = renderer.plan(strum, options);
final top = plan.notes.last;                                  // keep one note on top
top.gainDb = plan.notes.map((n) => n.gainDb).reduce(math.max) + 1;
final result = renderer.renderPlan(plan);
```

**`ResampleCache(maxBytes: 64 << 20)`**: pitch-shifted samples kept between
renders, keyed by `Sample.id` (else the `AudioBuffer` object), range and
rate; least recently used entries are dropped after a render. Humanized
tuning plays the cached copy through a short fine-tuning filter (12-tap… see
§11) instead of a new sinc resample per note.

With none of these used, output is bit-identical to 0.4.0.

---

## 9. Output recipes

### Raw data
```dart
final AudioBuffer b = result.buffer;           // planar Float32List per channel
final Float32List interleaved = b.toInterleaved();
final Int16List pcm16 = b.toInt16Interleaved(dither: true);
```

### WAV bytes (any player)
```dart
final Uint8List wav = result.toWav();          // 16-bit PCM, dithered, audio/wav
```

### just_audio (Android, iOS, web)
```dart
class WavBytesSource extends StreamAudioSource {
  WavBytesSource(this.bytes);
  final Uint8List bytes;
  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    start ??= 0;
    end ??= bytes.length;
    return StreamAudioResponse(
      sourceLength: bytes.length, contentLength: end - start, offset: start,
      stream: Stream.value(bytes.sublist(start, end)), contentType: 'audio/wav');
  }
}
final player = AudioPlayer();
await player.setAudioSource(WavBytesSource(result.toWav()));
await player.play();                      // one-shot playback
```

### Gapless loop playback (RenderMode.loop renders)

**Do not use a player's own repeat mode for seamless loops.** just_audio's
`LoopMode.one` (and `audioplayers`' `ReleaseMode.loop`) restart the file by
seeking back to the start when it ends, which leaves an audible gap (always
on web, often on iOS). The rendered file itself loops perfectly; play it one
of these ways instead:

**Android / iOS: one continuous stream with `RepeatedWav`.** It serves a
virtual WAV of the loop repeated back to back (about an hour by default,
generated lazily, so no extra memory), so the player never restarts:
```dart
class RepeatedWavSource extends StreamAudioSource {
  RepeatedWavSource(this.wav);
  final RepeatedWav wav;
  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    start ??= 0;
    end ??= wav.length;
    return StreamAudioResponse(
      sourceLength: wav.length, contentLength: end - start, offset: start,
      stream: wav.stream(start, end), contentType: wav.contentType);
  }
}
await player.setAudioSource(RepeatedWavSource(RepeatedWav(result.buffer)));
await player.play();
```
Do not use `RepeatedWav` with just_audio on web: there just_audio reads the
whole stream into memory.

**Web: Web Audio API** (`package:web`, sample-accurate `loop = true`):
```dart
import 'dart:js_interop';
import 'package:web/web.dart' as web;

final ctx = web.AudioContext();            // create/resume from a user gesture
final b = result.buffer;
final wb = ctx.createBuffer(b.channelCount, b.frameCount, b.sampleRate);
for (var c = 0; c < b.channelCount; c++) {
  wb.copyToChannel(b.channel(c).toJS, c);
}
final src = ctx.createBufferSource()..buffer = wb..loop = true;
src.connect(ctx.destination);
src.start();                               // src.stop() to end
```
Put the two variants behind a conditional import
(`if (dart.library.js_interop)`) as the demo app does in
`sampler_x_demo/lib/src/loop_player*.dart`.

Platform setup required by `StreamAudioSource` (just_audio serves the bytes
through a localhost proxy on Android/iOS):
- Android `AndroidManifest.xml`: `<uses-permission android:name="android.permission.INTERNET"/>`
  and `android:usesCleartextTraffic="true"` on `<application>`.
- iOS `Info.plist`: `NSAppTransportSecurity` → `NSAllowsLocalNetworking` = `true`.
- Web: nothing (just_audio turns the bytes into a data URL).

### audioplayers
```dart
await AudioPlayer().play(BytesSource(result.toWav(), mimeType: 'audio/wav'));
```
If a platform lacks `BytesSource` support, save to a temp file and use
`DeviceFileSource(path)`.

### Save to a file *(io)*
```dart
import 'package:sampler_x/sampler_x_io.dart';
await saveAudioFile('${docsDir.path}/loop.wav', result.toWav()); // web: downloads "loop.wav"
```

---

## 10. Complete recipes

### Drum kit with round robins, velocity layers and hi-hat choke
```dart
Future<List<Sample>> load(List<String> paths) async =>
    [for (final p in paths) Sample.fromWav(await asset(p), name: p)];

final drums = Instrument(
  name: 'Drums',
  envelope: Envelope.none,
  zones: [
    ...KeyMapper.drumKit({
      GmDrums.kick: await load(['kick1.wav', 'kick2.wav']),
      GmDrums.closedHiHat: await load(['hhc1.wav', 'hhc2.wav', 'hhc3.wav']),
      GmDrums.openHiHat: await load(['hho1.wav', 'hho2.wav']),
    }, chokeGroups: {GmDrums.closedHiHat: 1, GmDrums.openHiHat: 1}),
    // Snare: loud hits above velocity 60, ghost notes below.
    SampleZone(samples: await load(['sd1.wav', 'sd2.wav']), lowNote: 38, highNote: 38,
        lowVelocity: 61, rootNote: 38, pitchTracking: 0,
        triggerMode: TriggerMode.oneShot, roundRobinMode: RoundRobinMode.randomNoRepeat),
    SampleZone(samples: await load(['ghost1.wav', 'ghost2.wav']), lowNote: 38, highNote: 38,
        highVelocity: 60, rootNote: 38, pitchTracking: 0,
        triggerMode: TriggerMode.oneShot, roundRobinMode: RoundRobinMode.randomNoRepeat),
  ],
);
```

### Chromatic instrument from a few notes, with sustain loops
```dart
Sample looped(AudioBuffer b, int root) {
  final start = LoopTools.nearestZeroCrossing(b, (0.5 * b.sampleRate).round());
  final end = LoopTools.nearestZeroCrossing(b, (2.5 * b.sampleRate).round());
  return Sample(b, rootNote: root, loop: SampleLoop(
      startFrame: start, endFrame: end, crossfadeFrames: (0.1 * b.sampleRate).round()));
}
final keys = Instrument(
  name: 'Keys',
  zones: KeyMapper.spread({48: [looped(c3, 48)], 55: [looped(g3, 55)], 60: [looped(c4, 60)]},
      lowNote: 36, highNote: 84),
  envelope: const Envelope.adsr(attackSeconds: 0.01, releaseSeconds: 0.4),
);
```

### Render off the UI thread (Android/iOS)
```dart
final wav = await Isolate.run(() => const SequenceRenderer().render(seq).toWav());

// With a RoundRobinMemory, hand the updated copy back:
final (bytes, updated) = await Isolate.run(() {
  final r = const SequenceRenderer().render(seq, RenderOptions(roundRobinMemory: memory));
  return (r.toWav(), memory);
});
memory.restore(updated);
```

---

## 11. Quality and performance notes

- Pitch-shifting is resampling (duration changes with pitch, like any
  classic sampler). `Interpolation.sinc` is band-limited: 32-tap
  Kaiser-windowed sinc, widened up to 4× for upward shifts to prevent
  aliasing. Shifts beyond ±12 semitones from a root sound increasingly
  unnatural; add more roots instead.
- Within one render, each (sample, playback rate) pair is resampled once and
  shared by all notes, so repeated notes are cheap. A `ResampleCache` keeps
  them between renders.
- Humanized tuning (up to ±25 cents beyond the written detune) is applied by
  an 8-tap windowed-sinc fine step on top of the cached resample, not by a
  new sinc resample per note. Its error against an exact sinc resample is
  about −86 dB on tonal material and −58 dB on a cymbal recording; it costs
  about 10–15 ns per voice and output frame (Dart AOT), roughly doubling the
  time of a render that only plays cached samples. Larger offsets are
  resampled exactly.
- Typical cost (Dart VM, laptop): a 32 s, 2-track loop with ~400 voices
  renders in ~1.3 s with `sinc`, ~0.3–0.7 s with `cubic`/`linear`.
  Phones are a few times slower; web (JS) slower again. Use `cubic` for
  quick previews and `sinc` for final renders.
- Memory: rendering allocates `channels × (length + maxTail) × 4 bytes`
  plus resampled sample caches. Lower `maxTailSeconds` for long sequences.

---

## 12. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `FormatException: Not a RIFF/WAVE file` | Input is not WAV. For MP3 use `Mp3Codec.decode`; convert other formats. |
| A note is silent | No zone covers that note/velocity (`inst.zonesFor(n, v)` is empty) or it starts at/after `lengthBeats`; check `result.skippedEvents`. |
| Output too loud / `clipped == true` | Use `normalizeMode` + `peakCeilingDb`, or lower `masterGainDb`/track `gainDb`. |
| Gap or click when a loop restarts | Render with `RenderMode.loop` and play it as in §9 "Gapless loop playback" (`RepeatedWav` on Android/iOS, Web Audio on web), never with the player's own repeat mode. |
| Sample loop clicks | Add `crossfadeFrames`, pick loop points with `LoopTools.nearestZeroCrossing`. |
| Drum hit cut short | It is in a choke group, or `maxPolyphony` is too low. |
| `FormatException: $.… : unknown key` when loading JSON | A misspelt or unsupported key; the message lists the allowed keys (§13). |
| `ArgumentError: … no audio reference` when saving JSON | Give the samples names, pass `audioRef`, or use `embedAudio: true` (§13). |
| A round robin repeats across renders | Pass the same `RoundRobinMemory` every time; give rebuilt zones a `roundRobinKey` and samples an `id`; after `Isolate.run`, keep the memory it returns. |
| Variations with a breath or pick noise sound late | Set `Sample.attackFrame` on each variation. |
| UI freezes during render | Run in `Isolate.run`; on web keep renders short. |

---

## 13. Saving and loading (JSON)

`SamplerJson` turns an `Instrument` or a `Sequence` into a JSON document
(a `Map<String, Object?>`) and back. Use it to store user projects,
presets or generated songs.

```dart
// Save. Every sample's audio is written as a reference: its Sample.name.
final Map<String, Object?> doc = SamplerJson.sequenceToJson(song);
final String text = SamplerJson.encode(doc);          // pretty-printed JSON

// Load. resolveAudio turns each reference back into an AudioBuffer.
final Sequence song2 = SamplerJson.sequenceFromJson(SamplerJson.decode(text),
    resolveAudio: (ref) => buffers[ref]!);

// Self-contained: the audio is embedded as base64 WAV (float32 = lossless).
final kitDoc = SamplerJson.instrumentToJson(kit, embedAudio: true);
final Instrument kit2 = SamplerJson.instrumentFromJson(kitDoc);

// Only the notes: tracks refer to instruments by name, which you supply.
final notes = SamplerJson.sequenceToJson(song, includeInstruments: false);
final song3 = SamplerJson.sequenceFromJson(notes,
    instruments: {'Drums': drums, 'Keys': keys});
```

Loading audio asynchronously (Flutter assets, HTTP):

```dart
final Instrument inst = await SamplerJson.instrumentFromJsonAsync(doc,
    loadAudio: (ref) async => AudioDecoder.decode(
        (await rootBundle.load('assets/samples/$ref')).buffer.asUint8List()));
// SamplerJson.audioRefs(doc) lists the references a loader must provide.
```

Rules:
- **References.** By reference (the default), each sample's reference is
  `Sample.name`, or what `audioRef: (sample) => ...` returns. A sample
  without one, or two *different* buffers with the same reference, throw
  `ArgumentError` on save. With `embedAudio: true` references are made
  unique instead (`snare`, `snare_2`). Samples that share one
  `AudioBuffer` share one reference and, after loading, one buffer.
- **Exact.** A loaded object renders bit-identically to the original when
  the resolver returns the same audio, or with `embedAudio` and the default
  `embedEncoding: WavEncoding.float32`. `WavEncoding.pcm16` halves the size
  but quantizes the audio. The resolver is called once per reference.
- **Strict.** Unknown keys, wrong types, unknown enum names and values the
  constructors reject throw `FormatException` whose message starts with the
  JSON path, e.g. `$.instrument.zones[0].lowNote: expected an integer`.
  Missing optional keys take the constructor defaults.
- Prepared samples are saved as the audio they hold; `SamplePrep` recipes
  are not stored. Render settings (`RenderOptions`) are not part of a
  sequence.

Document schema (version 1; every key below is written on save, optional
ones marked `?` are written only when set; on load only the keys marked
**required** must be present):

```jsonc
{
  "format": "sampler_x",           // required
  "version": 1,                    // required; SamplerJson.formatVersion
  "kind": "instrument",            // required: "instrument" | "sequence"
  "instrument": {                  // kind "instrument"
    "name": "Keys",                // required
    "envelope": {"type": "adsr", "attackSeconds": 0, "decaySeconds": 0,
                 "sustainLevel": 1, "releaseSeconds": 0.05, "curve": "exponential"},
                 // or {"type": "adr", "attackSeconds", "decaySeconds", "releaseSeconds", "curve"}
    "gainDb": 0, "pan": 0, "maxPolyphony": 64, "velocitySensitivity": 1,
    "chokeFadeSeconds": 0.01, "interpolation": "sinc",   // linear | cubic | sinc
    "zones": [{                    // required, at least one
      "name"?: "C4", "lowNote": 0, "highNote": 127, "lowVelocity": 1, "highVelocity": 127,
      "rootNote"?: 60, "pitchTracking": 1, "gainDb": 0, "pan": 0,
      "envelope"?: {...},          // as above; overrides the instrument's
      "triggerMode": "gate",       // gate | oneShot
      "roundRobinMode": "cycle",   // cycle | random | randomNoRepeat
      "chokeGroup"?: 1, "roundRobinKey"?: "gtr:64",
      "samples": [{                // required, at least one (round robins)
        "audio": "c4.wav",         // required: reference or embeddedAudio key
        "name"?: "c4.wav", "rootNote": 60, "tuneCents": 0, "gainDb": 0,
        "startFrame": 0, "endFrame": 44100,   // endFrame defaults to the buffer end
        "id"?: "c4-1", "attackFrame"?: 120,
        "loop"?: {"startFrame": 4410, "endFrame": 22050, "crossfadeFrames": 0,
                  "mode": "continuous",       // none | continuous | sustain
                  "crossfadeCurve": "equalPower"} // linear | equalPower | exponential | sCurve
      }]
    }]
  },
  "sequence": {                    // kind "sequence"
    "tempoBpm": 120, "lengthBeats"?: 16, "beatsPerBar": 4,
    "tracks": [{                   // required
      "instrument": 0,             // required: index into "instruments", or a name
      "name": "Drums", "gainDb": 0, "pan": 0, "muted": false,
      "humanize"?: {"timingMs": 3, "levelDb": 2, "tuneCents": 4,
                    "keepFirstNote": false, "keepNoteEnds": false},
      "events": [{"note": 36, "startBeat": 0, "durationBeats": 0.25,  // note, startBeat,
                  "velocity": 100, "detuneCents": 0,                  // durationBeats required
                  "gainDb"?: 0, "humanize"?: {...}}]
    }]
  },
  "instruments"?: [ {...} ],       // kind "sequence": instrument objects as above
  "embeddedAudio"?: {"c4.wav": {"wav": "<base64 WAV>"}}
}
```

A gain of −∞ dB is written as the string `"-Infinity"`. A track's
`"instrument"` name is looked up first in `instruments:` passed to the
loader, then among the document's instruments (it must be unique there).
