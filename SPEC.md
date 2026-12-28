# Sampler X — Technical Specification

Version: 0.3.1
Package name: `sampler_x`
Language: pure Dart (SDK ≥ 3.5), no Flutter dependency, no native code.

---

## 1. Purpose

`sampler_x` is an **offline (non-realtime) music sampler** library. It lets an
application:

1. load audio samples (WAV or MP3 bytes),
2. prepare and process them (onset and tail trims, length limits, downmixing,
   level and tuning correction as reusable `SamplePrep` recipes; fades,
   normalization by peak / RMS / LUFS, seamless loop crossfades),
3. bind them to MIDI notes and velocity ranges, organised into **instruments**,
   with **round robins** and **pitch-shifting** to fill a MIDI range,
4. shape notes with **ADR / ADSR** envelopes,
5. describe multi-instrument **sequences** in beats,
6. **render** a sequence at any tempo into an audio buffer, optionally as a
   **seamless loop**,
7. return raw PCM/float data and **encode WAV files** readable by any player,
   ready for `just_audio`, `audioplayers` or saving to disk.

The primary consumers are **AI coding agents** integrating audio features into
Flutter apps. The API therefore favours: explicit units in names (`Seconds`,
`Beats`, `Db`, `Frames`), immutable value objects, no hidden global state,
deterministic output, and thorough dartdoc.

### 1.1 Out of scope

- Real-time playback (use `just_audio`, `audioplayers`, etc. on the rendered bytes).
- Music notation.
- Any UI.
- Compressed codecs other than MP3 decoding (§5.2.1): no MP3 encoding, no
  AAC/OGG/FLAC. Only WAV (RIFF/RF64-free) is written.

---

## 2. Platform constraints

| Rule | Reason |
|---|---|
| Core library (`package:sampler_x/sampler_x.dart`) imports only `dart:core`, `dart:math`, `dart:typed_data`, `dart:convert`, `dart:collection`. | Works identically on Flutter web (JS & Wasm), Android, iOS, desktop and the Dart VM. |
| No `dart:io`, `dart:ffi`, `dart:html`, `dart:isolate` in the core. | These break at least one target. |
| File saving lives in a separate entry point `package:sampler_x/sampler_x_io.dart` that uses **conditional imports** (`dart:io` on native, `package:web` on browsers). | Core stays universal; file I/O is opt-in. |
| Only runtime dependency: `web` (official Dart team package, used only on the web branch of the conditional import). | Safe on all platforms. |
| Integer math must not rely on 64-bit integers beyond 2^53. | JavaScript numbers. |
| All sample data stored as `Float32List`, nominal range −1.0…+1.0. | Compact, fast, typed; works on web. |

Rendering is CPU-bound and synchronous. On native, callers can wrap calls in
`Isolate.run` / Flutter `compute`; every input type is plain data and
isolate-sendable. On web, rendering runs on the main thread (documented).

---

## 3. Units and conventions

| Quantity | Type | Unit / range |
|---|---|---|
| Time in audio | `int` frames, or `double` seconds | a *frame* = one sample per channel |
| Time in sequences | `double` beats | 1 beat = 1 quarter note |
| Tempo | `double` | beats per minute (BPM), > 0 |
| Gain | `double` dB | 0 dB = unity; `double.negativeInfinity` = silence |
| Loudness | `double` LUFS | ITU-R BS.1770-4 integrated |
| Pan | `double` | −1.0 (left) … 0 (centre) … +1.0 (right) |
| MIDI note | `int` | 0…127 (60 = C4, A4 = 69 = 440 Hz) |
| Velocity | `int` | 1…127 (0 is invalid for note events) |
| Tuning | `double` cents | 100 cents = 1 semitone |

Every class validates arguments in its constructor and throws `ArgumentError`
(or `RangeError`) with a descriptive message. Invalid audio data throws
`FormatException`.

---

## 4. Module overview

```
lib/
  sampler_x.dart            // core barrel export (pure Dart)
  sampler_x_io.dart         // optional: save/load files (conditional imports)
  src/
    audio_buffer.dart       // AudioBuffer
    wav/wav_codec.dart      // WavCodec, WavInfo, WavEncoding, smpl loops
    mp3/mp3_codec.dart      // Mp3Codec (public)
    mp3/mp3_decoder.dart    // Layer III decoder, ported from minimp3 (internal)
    mp3/mp3_tables.dart     // its tables, generated from minimp3.h (internal)
    audio_decoder.dart      // AudioDecoder: WAV or MP3, whichever the bytes are
    sample_prep.dart        // SamplePrep and its stages: recipes for recordings
    dsp/util.dart           // dB conversion, note↔frequency helpers
    dsp/processing.dart     // AudioProcessor: fades, gain, trims, length, mono/stereo, levels
    dsp/analysis.dart       // AudioAnalysis: onset, end, channel correlation, pitch offset
    dsp/loudness.dart       // LoudnessMeter: peak, RMS, LUFS (BS.1770-4)
    dsp/resampler.dart      // windowed-sinc / cubic / linear interpolation
    dsp/loop_tools.dart     // LoopTools: crossfade loops, zero crossings
    envelope.dart           // Envelope (ADSR, ADR), EnvelopeCurve
    sample.dart             // Sample, SampleLoop, SampleLoopMode
    zone.dart               // SampleZone, RoundRobinMode, TriggerMode
    instrument.dart         // Instrument, KeyMapper, VelocityCurve
    sequence.dart           // Sequence, Track, NoteEvent, StepPattern
    render/voice.dart       // Voice (internal)
    render/renderer.dart    // SequenceRenderer, RenderOptions, RenderResult
    json/sampler_json.dart  // SamplerJson: instruments and sequences as JSON
    io/…                    // file save/load implementations
```

---

## 5. Data model

### 5.1 `AudioBuffer`

Immutable-by-convention container of planar float audio.

```dart
class AudioBuffer {
  AudioBuffer(List<Float32List> channels, {required int sampleRate});
  factory AudioBuffer.silent({required int channels, required int frames, required int sampleRate});
  factory AudioBuffer.fromInterleaved(Float32List data, {required int channels, required int sampleRate});
  factory AudioBuffer.mono(Float32List data, {required int sampleRate});

  final int sampleRate;
  int get channelCount;
  int get frameCount;
  double get durationSeconds;
  Float32List channel(int index);         // live view; do not mutate shared buffers
  Float32List toInterleaved();
  Int16List toInt16Interleaved({bool dither = false, int seed = 0});
  AudioBuffer copy();
  AudioBuffer slice(int startFrame, [int? endFrame]);
  Uint8List toWavBytes({WavEncoding encoding = WavEncoding.pcm16, ...});
}
```

All channels have equal length. Supported channel counts: 1…8.

### 5.2 WAV codec

```dart
abstract final class WavCodec {
  static AudioBuffer decode(Uint8List bytes);
  static WavInfo inspect(Uint8List bytes);   // header + loops without decoding
  static Uint8List encode(AudioBuffer buffer, {
    WavEncoding encoding = WavEncoding.pcm16,
    bool dither = false, int? ditherSeed,
    List<WavLoop> loops = const [],          // written as a `smpl` chunk
    int? midiRootNote,
  });
}
enum WavEncoding { pcm8, pcm16, pcm24, pcm32, float32 }
```

Decoding supports: format tag 1 (PCM 8/16/24/32-bit), 3 (IEEE float 32/64),
0xFFFE (WAVE_FORMAT_EXTENSIBLE wrapping PCM/float); any chunk order; odd-sized
chunk padding; `smpl` loop points and MIDI unity note; truncated `data` chunks
(decode what is present). Encoding writes canonical RIFF/WAVE (44-byte header +
optional `smpl` chunk), little-endian. Float→int conversion clamps to range;
optional TPDF dither for ≤16-bit.

### 5.2.1 MP3 decoding

```dart
abstract final class Mp3Codec {
  static AudioBuffer decode(Uint8List bytes, {int? maxFrames, double? maxSeconds});
}
abstract final class AudioDecoder {   // WAV ("RIFF"…"WAVE") or MP3
  static AudioBuffer decode(Uint8List bytes, {int? maxFrames, double? maxSeconds});
}
```

A pure-Dart MPEG audio Layer III decoder, ported function by function from
[minimp3](https://github.com/lieff/minimp3) (CC0) along its scalar code paths
(`src/mp3/`; the tables in `mp3_tables.dart` are generated from
`minimp3.h`). It decodes MPEG-1, MPEG-2 and MPEG-2.5 Layer III, mono or
two-channel (stereo, joint stereo, dual channel), to floats in −1…+1 at the
file's sample rate. Layer I/II frames, and frames whose channel count or rate
differs from the first audio frame, are skipped.

- **ID3v2**: a leading tag (with or without footer) is skipped.
- **Gapless**: when the first frame is a Xing/Info frame with a LAME
  extension, its encoder delay plus the decoder delay (529 frames) is cut from
  the start, and its padding minus 529 from the end, so the result has exactly
  the encoded frames. Without the extension nothing is cut. The tag frame
  itself holds no audio.
- **`maxFrames`**: decoding stops once that many output frames exist; the
  result is exactly the first `maxFrames` frames of the full decode (or the
  whole file if it is shorter). Negative values throw `RangeError`.
  `maxSeconds` does the same with `ceil(maxSeconds × sampleRate)` frames at
  the file's rate (so a caller needn't know it); passing both throws.
- **`AudioDecoder.decode`** sends WAV to `WavCodec` (then cuts it to the
  limit) and anything else to `Mp3Codec`.
- **Errors**: no MPEG frame, or no decodable Layer III frame, throws
  `FormatException`.
- **Web**: Dart's bit operators work on unsigned 32-bit values under dart2js,
  so the port unpacks possibly negative values arithmetically. Output is
  bit-identical on the VM, dart2js and dart2wasm (tested).
- No encoder.

### 5.2.2 Preparing recordings (`AudioAnalysis`, `AudioProcessor`, `SamplePrep`)

Recorded samples need the same few steps before they sound right in a
sampler: cut what precedes the attack (or every note is late), keep a useful
length, cut an inaudible tail, set a level, correct the tuning. These came
from the Chord X Progressions app and are bit-identical to its versions.

```dart
abstract final class AudioAnalysis {
  static int? onsetFrame(AudioBuffer b, {double thresholdDbRelativeToPeak = -40});
  static int? lastSoundingFrame(AudioBuffer b, {double thresholdDbRelativeToPeak = -70});
  static double channelCorrelation(AudioBuffer b);            // channels 0 and 1
  static double? pitchOffsetCents(AudioBuffer b, {required int midiNote,
      int channel = 0, int fromFrame = 0, int windowFrames = 4096,
      double searchRatio = 1.06, double minCorrelation = 0.8,
      double maxCents = 50, double a4Hz = 440});
}
// AudioProcessor, in addition to §5.3:
static AudioBuffer trimLeadingSilence(AudioBuffer b, {double thresholdDbRelativeToPeak = -40,
    double preRollSeconds = 0.001, double maxFadeInSeconds = 0.001, double minFadeInSeconds = 0.0001});
static AudioBuffer trimTrailingSilence(AudioBuffer b, {double thresholdDbRelativeToPeak = -70,
    double marginSeconds = 0.02, double fadeOutSeconds = 0.05, FadeCurve curve = FadeCurve.equalPower});
static AudioBuffer limitLength(AudioBuffer b, double maxSeconds, {double fadeOutSeconds = 0,
    FadeCurve curve = FadeCurve.exponential, bool fadeOnlyIfCut = true});
static ({AudioBuffer buffer, MonoDownmix downmix}) downmixToMono(AudioBuffer b,
    {double averageMinCorrelation = 0.5});
static double sharedNormalizationGainDb(List<AudioBuffer> buffers, {required int referenceIndex,
    required NormalizationMode mode, required double targetDb, double? peakCeilingDb});
static AudioBuffer fitLength(AudioBuffer b, int frames);
static AudioBuffer concat(List<AudioBuffer> parts, {double gainDb = 0});
// normalize / normalizationGainDb gain {int measureStartFrame = 0, int? measureEndFrame}.
```

- **Thresholds relative to the peak.** `onsetFrame` is the first frame where
  any channel exceeds `peak · dbToGain(threshold)`; `lastSoundingFrame` scans
  back while every channel is at or under it. A threshold must be below 0 dB.
  Unlike `trimSilence` (absolute dBFS), ghost notes and loud hits are treated
  alike. Empty or silent buffers give null.
- **`trimLeadingSilence`**: keeps `preRollSeconds` before the onset and fades
  it in over `clamp(lead-in, minFadeIn, maxFadeIn)`, so the sample starts at
  zero, attacks stay untouched, and a sample that starts at its attack gets
  only the shortest fade. **`trimTrailingSilence`**: cuts `marginSeconds`
  after the last sounding frame, then fades out. Both return a silent or
  empty buffer itself.
- **`limitLength`**: a longer buffer is cut to `round(maxSeconds × rate)`
  frames and faded out; a shorter one is returned as is, or faded when
  `fadeOnlyIfCut` is false.
- **`downmixToMono`**: mono stays; two channels correlating at
  `averageMinCorrelation` or more are averaged, otherwise the louder (by RMS,
  left on a tie) is kept, since averaging slightly anti-correlated recordings
  (stereo cymbals) comb-filters them; more than two are averaged.
  `channelCorrelation` is `Σlr / √(Σll·Σrr)`, 1 when a channel is silent.
- **`pitchOffsetCents`**: autocorrelation over `windowFrames` from
  `fromFrame`, at lags within `searchRatio` of the note's period, refined by
  a parabola; null with too little audio, a peak at the range's edge, a
  correlation under `minCorrelation` or more than `maxCents` off.
- **`normalize` with a window** measures `[measureStartFrame,
  measureEndFrame)` (clamped) and scales the whole buffer: level an attack.
  **`sharedNormalizationGainDb`** gives one gain for buffers that play
  together: target minus the reference's measurement (0 if silent), lowered
  so the loudest peak of all stays under the ceiling (even with a silent
  reference). `fitLength` pads or cuts; `concat` joins with one gain.

```dart
final class SamplePrep {
  const SamplePrep({MonoConversion? mono, OnsetTrim? onset, LengthLimit? length,
      TailTrim? tail, LevelTarget? level, TuningCorrection? tuning});
  AudioBuffer apply(AudioBuffer buffer);
  Sample toSample(AudioBuffer buffer, {String? name, int rootNote = 60});
  Sample decode(Uint8List bytes, {String? name, int rootNote = 60, double? minSeconds});
}
```

A recipe as data: each stage is optional, const and compares by value.
`apply` runs the stages that are set in a fixed order: mono, onset, length,
tail, level (measured over the first `LevelTarget.measureSeconds`); a silent
or empty buffer comes back unchanged. `toSample` also measures the prepared
sample against `rootNote` (from `TuningCorrection.fromSeconds`) and sets
`tuneCents` to the opposite (0 when unclear). `decode` decodes through
`AudioDecoder`; with `minSeconds` only `minSeconds + OnsetTrim.decodeMarginSeconds`
is decoded, so the sample still lasts `minSeconds` after its onset is cut.

**`bin/encode_mp3.dart`** (`dart run sampler_x:encode_mp3 [options] <wav file or folder>...`;
`dart:io`, not part of the library): reduces each WAV to mono
(`downmixToMono`), optionally resamples it (`--sample-rate`, sinc) and limits
its length (`--max-seconds`, a `LengthLimit` faded over `--max-fade-seconds`,
default 0.5 s), cuts its tail (`TailTrim`), writes it as 16-bit PCM with
TPDF dither and encodes it with LAME (`--quiet -m m -V 0 -q 0
--noreplaygain`), next to the source or into `--out-dir`. Other options:
`--lame`, `--average-min-correlation`, `--tail-threshold-db`,
`--tail-margin-seconds`, `--tail-fade-seconds`. It prints a line per file
and exits 1 if LAME is missing or fails, 64 on bad arguments.

### 5.3 Processing (`AudioProcessor`, `LoudnessMeter`, `LoopTools`)

All functions are **pure**: they return new buffers and never modify input.

```dart
abstract final class AudioProcessor {
  static AudioBuffer applyGain(AudioBuffer b, double gainDb);
  static AudioBuffer fadeIn(AudioBuffer b, double durationSeconds, {FadeCurve curve = FadeCurve.equalPower});
  static AudioBuffer fadeOut(AudioBuffer b, double durationSeconds, {FadeCurve curve = FadeCurve.equalPower});
  static AudioBuffer normalize(AudioBuffer b, {required NormalizationMode mode, required double targetDb, double? peakCeilingDb});
  static AudioBuffer trim(AudioBuffer b, {int startFrame = 0, int? endFrame});
  static AudioBuffer trimSilence(AudioBuffer b, {double thresholdDb = -60, double paddingSeconds = 0.002});
  static AudioBuffer toMono(AudioBuffer b);
  static AudioBuffer toStereo(AudioBuffer b);
  static AudioBuffer resample(AudioBuffer b, int targetSampleRate, {Interpolation quality = Interpolation.sinc});
  static AudioBuffer mix(List<AudioBuffer> buffers);
}
enum FadeCurve { linear, equalPower, exponential, sCurve }
enum NormalizationMode { peak, rms, lufs }

abstract final class LoudnessMeter {
  static double peakDb(AudioBuffer b);        // max |sample| over all channels, dBFS
  static double rmsDb(AudioBuffer b);         // RMS over all channels & frames, dBFS
  static double integratedLufs(AudioBuffer b); // ITU-R BS.1770-4
}
```

**Peak** = 20·log10(max |x|). **RMS** = 20·log10(sqrt(mean(x²))) over all
samples of all channels (a full-scale sine reads −3.01 dB).
**LUFS** (BS.1770-4): K-weighting (high-shelf + high-pass biquads, coefficients
derived for any sample rate from the analog prototype as in libebur128), 400 ms
blocks with 75 % overlap, absolute gate −70 LUFS, relative gate −10 LU, channel
weights 1.0 for channels 0–2 and 1.41 for channels 3–4 of a 5-channel layout
(and channels 4–5 of 6-channel 5.1, LFE ignored). Signals shorter than one block
are measured as a single block. Silent signals return `double.negativeInfinity`.
Normalization of silence returns the input unchanged. `peakCeilingDb`
optionally limits the applied gain so the result's peak never exceeds the
ceiling.

```dart
abstract final class LoopTools {
  static int nearestZeroCrossing(AudioBuffer b, int frame, {int searchRadius = 2048}); // on the channel sum
  static double seamJump(AudioBuffer b, int loopStart, int loopEnd);
  static double maxStepInside(AudioBuffer b, int start, int end);
  static AudioBuffer crossfadeLoop(AudioBuffer b, {required int loopStart, required int loopEnd,
      required int crossfadeFrames, FadeCurve curve = FadeCurve.equalPower});
}
```

`crossfadeLoop` makes the transition `loopEnd−1 → loopStart` continuous by
blending the `crossfadeFrames` before `loopEnd` with the frames before
`loopStart` (requires `crossfadeFrames ≤ loopStart` and `≤ loopEnd − loopStart`).
After blending, frame `loopEnd − 1` equals frame `loopStart − 1` of the original,
so the wrap is sample-continuous.

### 5.4 Envelopes

```dart
sealed class Envelope {
  const factory Envelope.adsr({double attackSeconds, double decaySeconds, double sustainLevel, double releaseSeconds, EnvelopeCurve curve});
  const factory Envelope.adr({double attackSeconds, double decaySeconds, double releaseSeconds, EnvelopeCurve curve});
  static const Envelope none; // instant on, short declick release
}
final class AdsrEnvelope extends Envelope { ... }
final class AdrEnvelope extends Envelope { ... }
enum EnvelopeCurve { linear, exponential }
```

- **ADSR**: 0 → 1 over attack; 1 → sustainLevel over decay; holds sustainLevel
  while the note is held; on note-off falls from the *current* level to 0 over
  release.
- **ADR**: 0 → 1 over attack; 1 → 0 over decay (no sustain stage; the voice ends
  when decay completes); a note-off before the decay ends falls from the current
  level to 0 over release.
- Attack is always linear (avoids a perceived delay). `exponential` shapes decay
  and release with a constant-time-ratio curve that reaches exactly 0 at the end
  of the stage (no denormal tails).
- Time values are ≥ 0. A release of 0 is internally raised to the renderer's
  declick time (default 2 ms) to avoid clicks.
- `Envelope.levelAt(...)` exposes the curve for testing/plotting.

### 5.5 Samples

```dart
enum SampleLoopMode { none, continuous, sustain }

class SampleLoop {
  const SampleLoop({required int startFrame, required int endFrame,
      int crossfadeFrames = 0, SampleLoopMode mode = SampleLoopMode.continuous});
}

class Sample {
  Sample(AudioBuffer buffer, {
    String? name,
    int rootNote = 60,          // MIDI note at which the sample plays at original pitch
    double tuneCents = 0,       // fine tune of this sample
    double gainDb = 0,
    int startFrame = 0,         // playback start offset
    int? endFrame,              // playback end (exclusive)
    SampleLoop? loop,
    String? id,                 // stable name (round-robin memory, resample cache)
    int? attackFrame,           // frame where the attack is heard (default startFrame)
  });
  factory Sample.fromWav(Uint8List bytes, {...}); // uses `smpl` loop/root when present & not overridden
}
```

- `SampleLoopMode.continuous`: loops until the voice ends via envelope release.
- `SampleLoopMode.sustain`: loops while the note is held; after note-off playback
  continues past `endFrame` of the loop to the sample end.
- When `crossfadeFrames > 0` the loop crossfade is **baked once** at
  construction (via `LoopTools.crossfadeLoop`), so rendering is cheap and the
  loop seam is sample-continuous.
- `attackFrame` (within the playback range): a note's start time is when
  this frame is heard. The voice starts `round(leadInFrames / rate)` output
  frames earlier, where `rate` includes every pitch change of the note. A
  lead-in that does not fit before time 0 is trimmed (the voice starts at
  0, later in the sample, with a declick ramp) in `oneShot` mode and
  wrapped to the end in `loop` mode.
- `id`: samples with the same id hold the same audio.

### 5.6 Zones, round robins and key mapping

```dart
enum RoundRobinMode { cycle, random, randomNoRepeat }
enum TriggerMode { gate, oneShot }

class SampleZone {
  SampleZone({
    required List<Sample> samples,      // ≥1; >1 = round-robin variations
    int lowNote = 0, int highNote = 127,
    int lowVelocity = 1, int highVelocity = 127,
    int? rootNote,                      // overrides each Sample.rootNote
    double pitchTracking = 1.0,         // 1 = chromatic, 0 = fixed pitch (drums)
    double gainDb = 0, double pan = 0,
    Envelope? envelope,                 // overrides the instrument's envelope
    TriggerMode triggerMode = TriggerMode.gate,
    RoundRobinMode roundRobinMode = RoundRobinMode.cycle,
    int? chokeGroup,                    // voices in the same group cut each other
    String? roundRobinKey,              // stable key for RoundRobinMemory
  });
}
```

Playback rate for a note:
`rate = 2^((note − root)·pitchTracking/12 + (tuneCents + noteDetune)/1200) · sampleRate_src / sampleRate_out`.

**Round robins**: each zone remembers its last variation. `cycle` plays
variations in order; `random` picks uniformly; `randomNoRepeat` never repeats
the previous variation (when > 1). Random choices come from a seeded PRNG
(`RenderOptions.seed`) so renders are deterministic. Without a
`RoundRobinMemory` the history lasts one render (keyed by zone identity,
as in 0.4.0); with one it carries over between renders (§5.9.2).

**Trigger modes**: `oneShot` ignores note-off — the voice plays to the sample
end (or until an ADR decay finishes). `gate` starts the release at note-off.
Looping samples in `oneShot` zones are treated as `gate`.

**Choke groups**: a new note in group *g* fades out all sounding voices of the
same instrument in group *g* over `Instrument.chokeFadeSeconds` (e.g. closed
hi-hat chokes open hi-hat).

**Key mapping helpers** (`KeyMapper`):

```dart
abstract final class KeyMapper {
  /// One zone per root; key ranges split at midpoints between neighbouring
  /// roots and extended to [lowNote, highNote] at the ends. Fills a MIDI range
  /// by pitch-shifting each sample to its neighbouring notes.
  static List<SampleZone> spread(Map<int, List<Sample>> samplesByRoot,
      {int lowNote = 0, int highNote = 127, int? maxShiftSemitones,
       String? roundRobinKeyPrefix,   // zones get roundRobinKey '<prefix>:<root>'
       ...zone options});
  /// One fixed-pitch, one-shot zone per note (drum kits).
  static List<SampleZone> drumKit(Map<int, List<Sample>> samplesByNote, {...});
}
```

Note-name parsing helpers: `NoteNames.parse('C#4') == 61`, `NoteNames.name(60) == 'C4'`.

### 5.7 Instruments

```dart
class Instrument {
  Instrument({
    required String name,
    required List<SampleZone> zones,
    Envelope envelope = const Envelope.adsr(),  // default 0/0/1/0.05 s
    double gainDb = 0, double pan = 0,
    int maxPolyphony = 64,
    VelocityCurve velocityCurve = const VelocityCurve(),
    double chokeFadeSeconds = 0.01,
    Interpolation interpolation = Interpolation.sinc,
  });
  List<SampleZone> zonesFor(int note, int velocity);
  ({int low, int high})? get noteRange;
}
class VelocityCurve { const VelocityCurve({double sensitivity = 1.0}); double gainFor(int velocity); }
```

- All zones matching (note, velocity) sound simultaneously (layering).
- Velocity → amplitude: `lerp(1, (v/127)², sensitivity)`.
- Polyphony (per track): when exceeded, the oldest non-releasing voice is faded out
  over the declick time (voice stealing without clicks).
- Pan law: constant-power with unity at centre, `gL = min(1, √2·cos θ)`,
  `gR = min(1, √2·sin θ)`, `θ = (pan+1)·π/4`. Mono sources are panned, stereo
  sources balanced. Zone + instrument + track pans are summed and clamped.
- `GmDrums` provides General MIDI percussion note constants.

### 5.8 Sequences

```dart
class NoteEvent {
  const NoteEvent({required int note, required double startBeat,
      required double durationBeats, int velocity = 100, double detuneCents = 0,
      double gainDb = 0,          // gain after zone selection (never switches layers)
      Humanize? humanize});       // per-note maximums
}
class Track {
  Track({required Instrument instrument, List<NoteEvent> events = const [],
      String? name, double gainDb = 0, double pan = 0, bool muted = false,
      Humanize? humanize});       // overrides RenderOptions.humanize
}
class Sequence {
  Sequence({required List<Track> tracks, double tempoBpm = 120,
      double? lengthBeats, int beatsPerBar = 4});
  double get lengthBeats; // explicit, or end of last note rounded up to a bar
  double? get explicitLengthBeats; // the constructor's lengthBeats, or null
  double beatsToSeconds(double beats, {double? tempoBpm});
}
class StepPattern {
  /// 'x' = hit (velocity 100), 'X' = accent (127), 'o' = ghost (45),
  /// '.' or '-' = rest; whitespace and '|' ignored.
  static List<NoteEvent> parse(String steps, {required int note,
      double stepBeats = 0.25, double startBeat = 0, double? gateBeats, ...});
}
```

A sequence can contain any number of tracks, each with its own instrument
(multiple tracks may share an instrument). Events may overlap.

### 5.9 Rendering

```dart
enum RenderMode { oneShot, loop }
enum Interpolation { linear, cubic, sinc }

class RenderOptions {
  const RenderOptions({
    int sampleRate = 44100, int channels = 2,
    double? tempoBpm,               // overrides Sequence.tempoBpm
    RenderMode mode = RenderMode.oneShot,
    double maxTailSeconds = 10,     // oneShot: max release/ring time after the end
    double masterGainDb = 0,
    NormalizationMode? normalizeMode, double normalizeTargetDb = -1,
    double declickSeconds = 0.002,
    int seed = 0,
    Humanize humanize = Humanize.off,
    RoundRobinMemory? roundRobinMemory,  // caller-owned, updated by the render
    String? phraseKey,
    ResampleCache? resampleCache,        // caller-owned, kept between renders
  });
}

class RenderResult {
  final AudioBuffer buffer;
  final double tempoBpm;
  final int loopStartFrame, loopEndFrame;   // loop mode: 0 / frameCount
  final double peakDb;
  final bool clipped;                       // any |sample| > 1 before encoding
  final RenderPlan? plan;                   // what was rendered (§5.9.2)
  Uint8List toWav({WavEncoding encoding = WavEncoding.pcm16, bool dither = true});
}

class SequenceRenderer {
  const SequenceRenderer();
  RenderResult render(Sequence sequence, [RenderOptions options = const RenderOptions()]);
  RenderPlan plan(Sequence sequence, [RenderOptions options = const RenderOptions()]);
  RenderResult renderPlan(RenderPlan plan);   // render == renderPlan(plan(...))
  AudioBuffer renderNote(Instrument instrument, {required int note, int velocity = 100,
      required double durationSeconds, double tailSeconds = 2, RenderOptions options = ...});
}
```

**oneShot**: output length = sequence length + tail until all voices finish
(capped at `maxTailSeconds`); the end is faded over `declickSeconds` if a voice
was still sounding at the cap.

**loop**: output length is exactly `lengthBeats` at the render tempo (rounded
to the nearest frame). Audio that rings past the loop end (release tails,
cymbals) is **wrapped around and mixed into the beginning**, so that playing the
file back to back is seamless: the start
contains the previous cycle's tail exactly as continuous playback would.
`loopStartFrame = 0`, `loopEndFrame = frameCount`; WAV output includes a
`smpl` loop chunk.

**Interpolation**: `sinc` is a Kaiser-windowed sinc (β = 9), 16 zero
crossings per side (32 taps), cutoff 0.94 × Nyquist; for rates > 1 the cutoff
is lowered to `0.94/rate` (anti-aliasing) and the kernel widened accordingly
(up to rate 4). Weights come from precomputed, DC-normalized banks of 256
phases with linear interpolation between phases. Within one render each
(sample, rate) pair of a non-looping sample is resampled once, lazily, and
shared by all voices (identical output, much lower cost). `cubic` is 4-point
Catmull-Rom; `linear` is 2-point. A fast path copies samples verbatim when
the rate is exactly 1.

**Artifact-free guarantees**:
1. no hard starts on non-zero data at offset > 0 (declick ramp),
2. no hard stops: every voice ends by envelope, sample end, or a declick fade,
3. loop seams are crossfaded when requested and wrapped without discontinuity,
4. pitch-shifted playback is band-limited (sinc),
5. integer encoding uses TPDF dither by default for 16-bit,
6. `RenderResult.clipped` reports overs; `normalizeMode` can prevent them.

**Timing**: event start frames are `round(startBeat · 60/tempo · sampleRate)`;
note-off frames likewise from `startBeat + durationBeats`. Timing is
sample-accurate and independent of block size.

### 5.9.2 Takes: round-robin memory, humanizing, plans (0.5.0)

**`RoundRobinMemory`** (caller-owned). Entries: per zone key the last
variation; per (phrase, zone key) the list of variations the phrase played
there, in order. Zone key = `SampleZone.roundRobinKey`, else the zone object
(identity; not saved). Variation token = `'id:' + Sample.id`, else
`'#' + index`. A token that no longer resolves imposes no constraint. Picks:
`cycle` = last + 1; `random` = uniform; `randomNoRepeat` = uniform over the
variations that are neither the zone's last nor the phrase's previous pick
at this position; if none is left, only the phrase rule applies. Phrase
lists are stored when the plan is complete. LRU eviction beyond
`maxEntries`. `takes` counts plans; random streams are seeded with
`mixSeed(seed, stream, takes)` (streams 0 round robins, 1 timing, 2 level,
3 tuning; a 32-bit xorshift mix, identical on VM, JS and Wasm). Without a
memory, round robins use `Random(seed)` as in 0.4.0. JSON:
`{"format": "sampler_x_round_robin", "version": 1, "maxEntries", "takes",
"entries": [{"zone", "last"} | {"phrase", "zone", "picks": [...]}]}`,
least recently used first.

**`Humanize`** `(timingMs, levelDb, tuneCents, keepFirstNote, keepNoteEnds)`.
Per note, one value `u = r₁ + r₂ − 1` (triangular on (−1, 1)) is drawn from
each stream, whether or not that dimension is enabled. Maximums come from
`NoteEvent.humanize ?? Track.humanize ?? RenderOptions.humanize`; the flags
from `Track.humanize ?? RenderOptions.humanize`. Timing offset =
`clamp(round(u·timingMs·sr/1000), ±floor(timingMs·sr/1000))` frames (0 for
each track's first note with `keepFirstNote`); level = `u·levelDb` dB added
to the note gain; tuning = `u·tuneCents` cents added to the detune. Note-off
moves with the start unless `keepNoteEnds`. A start < 0 becomes 0
(`oneShot`) or start + k·length (`loop`, the note-off moves with it).

**`RenderPlan`**: `sequence`, `options`, `tempoBpm`, `musicalLengthFrames`,
`skippedEvents`, and `notes` (modifiable) of `PlannedNote(track, event, note,
velocity, writtenStartFrame, writtenEndFrame, startFrame*, endFrame*,
gainDb*, cents*, layers: [PlannedLayer(zone, sample*)], timingOffsetFrames,
humanizeLevelDb, humanizeCents)`; `*` = editable. Notes are in the order of
0.4.0's trigger sort (start frame, then track), which is also the pick
order. `renderPlan` sorts the voices of all layers stably by their start
frame (attack minus lead-in).

**Tuning path.** Let `fine = cents − NoteEvent.detuneCents`. If
`0 < |fine| ≤ 25`, the sample is non-looping and the instrument uses `sinc`,
the voice reads the cached sinc resample at the note's other pitch (or the
raw sample when that rate is exactly 1) through a fine step at rate
`2^(fine/1200)`: an 8-tap Kaiser-windowed sinc (β = 7) with 4096 nearest
phases, computed in blocks of 256 frames. Otherwise `fine` goes into the
exact playback rate.

**`ResampleCache(maxBytes)`**: `ResampledSource`s keyed by
`(Sample.id + buffer shape, or the AudioBuffer object), startFrame,
endFrame, rate)`, LRU, trimmed after each render while the bytes held exceed
`maxBytes`. Output is identical with or without a cache.

**Compatibility.** With no memory, no humanizing, no `gainDb`, no
`attackFrame`, output is bit-identical to 0.4.0.

### 5.9.1 `RepeatedWav`

```dart
class RepeatedWav {
  factory RepeatedWav(AudioBuffer loop, {int? repeats, double targetSeconds = 3600, int ditherSeed = 0});
  int get length;                       // virtual file size in bytes (< 4 GiB)
  Uint8List read(int start, [int? end]); // any byte range
  Stream<List<int>> stream(int start, [int? end, int chunkSize]);
  int get repeats; double get durationSeconds; String get contentType;
}
```

16-bit PCM WAV of the loop repeated back to back, generated lazily per byte
range, for gapless loop playback through streaming players.

### 5.10 Optional I/O (`package:sampler_x/sampler_x_io.dart`)

```dart
Future<void> saveAudioFile(String path, Uint8List bytes);  // native: writes file; web: browser download named basename(path)
Future<Uint8List> readAudioFile(String path);              // native only; throws UnsupportedError on web
bool get canAccessFileSystem;
```

### 5.11 JSON (`SamplerJson`)

```dart
typedef AudioResolver = AudioBuffer Function(String ref);
typedef AsyncAudioLoader = Future<AudioBuffer> Function(String ref);
abstract final class SamplerJson {
  static const int formatVersion = 1;            // written; newest read
  static Map<String, Object?> instrumentToJson(Instrument i, {bool embedAudio = false,
      String Function(Sample)? audioRef, WavEncoding embedEncoding = WavEncoding.float32});
  static Map<String, Object?> sequenceToJson(Sequence s, {bool includeInstruments = true,
      bool embedAudio = false, String Function(Sample)? audioRef, WavEncoding embedEncoding});
  static Instrument instrumentFromJson(Map<String, Object?> json, {AudioResolver? resolveAudio});
  static Sequence sequenceFromJson(Map<String, Object?> json, {AudioResolver? resolveAudio,
      Map<String, Instrument> instruments = const {}});
  static Future<Instrument> instrumentFromJsonAsync(json, {required AsyncAudioLoader loadAudio});
  static Future<Sequence> sequenceFromJsonAsync(json, {required AsyncAudioLoader loadAudio,
      Map<String, Instrument> instruments});
  static Set<String> audioRefs(Map<String, Object?> json); // non-embedded references
  static String encode(Map<String, Object?> json, {bool pretty = true});
  static Map<String, Object?> decode(String text);
}
```

- A document is an object with `format: "sampler_x"`, `version`, `kind`
  (`instrument` or `sequence`), the `instrument` or the `sequence` plus its
  `instruments` list, and optionally `embeddedAudio`. Keys mirror the
  constructor parameter names (`VelocityCurve.sensitivity` is
  `velocitySensitivity`); enums are written by name; −∞ dB is
  `"-Infinity"`. The full schema is in `doc/AGENT_GUIDE.md` §13.
- 0.5.0 adds optional keys, written only when set: sample `id`,
  `attackFrame`; zone `roundRobinKey`; track `humanize`; event `gainDb`
  (when ≠ 0) and `humanize` (`{timingMs, levelDb, tuneCents, keepFirstNote,
  keepNoteEnds}`). The format version stays 1; 0.4.0 readers reject
  documents that use these keys (unknown key). `RoundRobinMemory` has its
  own document (§5.9.2).
- **Audio** is never written inline in a sample. Each sample has a string
  reference (`Sample.name` or `audioRef`); samples sharing an
  `AudioBuffer` (by identity) share a reference. The loader resolves a
  reference from `embeddedAudio` (base64 WAV in `embedEncoding`) first,
  then through `resolveAudio`, once per reference, so shared buffers stay
  shared. Different buffers with one reference throw `ArgumentError` on
  save unless embedding, which suffixes `_2`, `_3`, ….
- A sequence writes each distinct instrument (by identity) once and tracks
  refer to it by index. With `includeInstruments: false` tracks refer to
  `Instrument.name`, resolved from the loader's `instruments` map. On load
  a string reference is looked up there first, then by unique name in the
  document. `Sequence.explicitLengthBeats` keeps an implicit length
  implicit.
- Round trips are exact: a loaded object renders bit-identically (float32
  embedding or the same buffers from the resolver).
- Loading is strict and reports `FormatException('<JSON path>: <reason>')`
  for unknown keys, wrong types, unknown enum names, unsupported versions,
  missing audio and values the constructors reject. Missing optional keys
  take constructor defaults. Errors thrown by `resolveAudio` propagate.
- `dart:convert` only; works on every platform.

---

## 6. Interoperability recipes (documented in README)

- **just_audio**: wrap `result.toWav()` bytes in a `StreamAudioSource`
  subclass returning `StreamAudioResponse(contentType: 'audio/wav', ...)`;
  for one-shot playback. Seamless loops must not use the player's repeat
  mode (it seeks back with a gap): on Android/iOS serve `RepeatedWav`
  (a lazily generated virtual WAV of the loop repeated back to back) from a
  `StreamAudioSource`; on web use a Web Audio `AudioBufferSourceNode` with
  `loop = true`.
- **audioplayers**: `player.play(BytesSource(bytes, mimeType: 'audio/wav'))`
  (or write to a temp file on platforms without BytesSource support).
- **Flutter assets**: `WavCodec.decode((await rootBundle.load(path)).buffer.asUint8List())`.

---

## 7. Errors

| Situation | Exception |
|---|---|
| Malformed WAV / unsupported encoding | `FormatException` |
| Invalid JSON document (message starts with the JSON path) | `FormatException` |
| Sample without an audio reference, or a clashing reference, when saving JSON | `ArgumentError` |
| Out-of-range argument (note, velocity, pan, times, frames) | `ArgumentError` / `RangeError` |
| Channel/sample-rate mismatch where not supported | `ArgumentError` |
| File system on web | `UnsupportedError` |

Rendering never throws for valid inputs; notes outside every zone are silently
skipped (reported in `RenderResult.skippedEvents`).

---

## 8. Testing strategy

- Unit tests (`dart test`, VM and `-p chrome`) for: WAV round-trip of every
  encoding, smpl chunk, fades, peak/RMS/LUFS against analytic signals and the
  EBU Tech 3341 reference (stereo 1 kHz sine at −23 dBFS reads −23.0 LUFS ± 0.1),
  envelopes, resampling accuracy (pitch of shifted sine), loop
  seam continuity, round-robin order and determinism, choke groups, sequence
  timing at multiple tempos, loop-wrap render, and the artifact checks
  (maximum sample-to-sample jump bounds).
- MP3 decoding (`test/mp3_codec_test.dart`, on the VM, dart2js and
  dart2wasm): a 48 kHz LAME 3.100 file matches minimp3 reference values
  (±1e-6) and decodes to exactly its 1 200 000 encoded frames; a 44.1 kHz
  LAME 4.0 file decodes to exactly the frames of the WAV it was made from;
  bit fingerprints measured on the VM hold under dart2js and dart2wasm;
  `maxFrames` returns exactly the start of the full decode; ID3v2 tags are
  skipped; non-MP3 data is rejected. The fixtures live in `test/fixtures/`
  and are embedded as base64 in `fixtures.g.dart`
  (`dart run tool/embed_test_fixtures.dart`), so no test needs `dart:io`.
- Sample preparation (`test/analysis_test.dart`, `test/sample_prep_test.dart`,
  VM, dart2js and dart2wasm): pitch offsets within ±0.5 cents and null for
  noise, silence or too little audio; onsets and last sounding frames
  relative to the peak on any channel; channel correlation; the leading
  trim's pre-roll, fade and untouched attack; the trailing trim; both length
  modes; every downmix; a measuring window; shared gains with a ceiling;
  `fitLength` and `concat`; a block recipe (length, onset, level); recipes
  equal to their calls; tuning; partial decodes; `AudioDecoder`.
  `test/encode_mp3_test.dart` (VM, skipped without LAME): an encoded WAV
  decodes to exactly its prepared frames; resampling and the length limit
  apply when asked.
- JSON (`test/json_test.dart`, VM, dart2js and dart2wasm): sequences and
  instruments saved by reference and embedded render bit-identically after
  loading; every setting survives; shared buffers stay shared; references
  are checked and made unique; the async loader loads each reference once;
  hand-written minimal documents take defaults; errors name the JSON path.
- Takes (`test/round_robin_test.dart`, `test/humanize_test.dart`, VM,
  dart2js and dart2wasm; `test/vm_only_test.dart`, VM): 1,000 renders with
  rebuilt zones and 2, 3, 5 variations never repeat in a row and use every
  variation within 10 % of evenly; phrases never repeat their own last
  picks; JSON, copy/restore and isolate round trips continue identically;
  1,000 humanized renders stay within the maximums, average near 0 and all
  differ; the same seed and memory repeat exactly; streams are independent;
  attacks land within 1 frame of the plan at three pitches; level never
  switches a velocity layer; the fine step is within −70 dB of an exact
  resample; a cache never changes the output; renders without the new
  features match hashes recorded with 0.4.0.
- A Flutter demo app (`sampler_x_demo/`, web/Android/iOS) using CC0 drum and
  marimba samples from the Versilian Community Sample Library (bundled as
  MP3s), exercising every feature, with an automated self-test screen and
  playback through `just_audio`.

---

## 9. Non-functional targets

- Render a 16-bar, 4-track sequence at 44.1 kHz stereo in < 2 s on a modern
  phone (VM/AOT); web (dart2js) within ~3× of that.
- Zero runtime dependencies in the core besides `web` (only used by the I/O entry point).
- 100 % of public API documented with dartdoc, including units and examples.
