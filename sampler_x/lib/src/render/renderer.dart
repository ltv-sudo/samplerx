import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import '../audio_buffer.dart';
import '../dsp/loudness.dart';
import '../dsp/processing.dart';
import '../dsp/resampler.dart';
import '../dsp/util.dart';
import '../humanize.dart';
import '../instrument.dart';
import '../round_robin.dart';
import '../sample.dart';
import '../sequence.dart';
import '../wav/wav_codec.dart';
import '../zone.dart';
import 'voice.dart';

/// How a sequence is rendered.
enum RenderMode {
  /// Render the sequence once, followed by the natural tail (releases,
  /// ringing cymbals) up to `RenderOptions.maxTailSeconds`.
  oneShot,

  /// Render exactly `Sequence.lengthBeats` and wrap everything that rings
  /// past the end back onto the beginning, so the result loops seamlessly
  /// when played back to back. Play it with [RepeatedWav] (Android/iOS) or
  /// Web Audio looping (web), not a player's repeat mode, which restarts
  /// with a gap (see doc/AGENT_GUIDE.md §9).
  loop,
}

/// Settings for [SequenceRenderer.render].
class RenderOptions {
  /// Creates render options. All parameters are optional.
  ///
  /// * [sampleRate]: output rate in Hz (samples are resampled as needed).
  /// * [channels]: 1 (mono) or 2 (stereo).
  /// * [tempoBpm]: overrides `Sequence.tempoBpm`.
  /// * [mode]: [RenderMode.oneShot] or [RenderMode.loop].
  /// * [maxTailSeconds]: cap on audio rendered after the sequence end (and,
  ///   in loop mode, on the length of tails that get wrapped).
  /// * [masterGainDb]: gain applied to the mix before normalization.
  /// * [normalizeMode] / [normalizeTargetDb] / [peakCeilingDb]: optional
  ///   normalization of the final mix (see `AudioProcessor.normalize`).
  /// * [declickSeconds]: shortest fade used for forced stops (default 2 ms).
  /// * [seed]: seeds random round robins and humanizing; same seed (and
  ///   same [roundRobinMemory] state) = identical output.
  /// * [humanize]: random timing, level and tuning differences for every
  ///   track (default off); `Track.humanize` and `NoteEvent.humanize`
  ///   override it.
  /// * [roundRobinMemory]: caller-owned memory of the last variations played,
  ///   so round robins continue across renders. Updated by the render.
  /// * [phraseKey]: names the phrase being rendered, so that rendering it
  ///   again avoids the variations it used last time (needs
  ///   [roundRobinMemory]).
  /// * [resampleCache]: caller-owned cache of pitch-shifted samples kept
  ///   between renders (see [ResampleCache]).
  const RenderOptions({
    this.sampleRate = 44100,
    this.channels = 2,
    this.tempoBpm,
    this.mode = RenderMode.oneShot,
    this.maxTailSeconds = 10,
    this.masterGainDb = 0,
    this.normalizeMode,
    this.normalizeTargetDb = -1,
    this.peakCeilingDb,
    this.declickSeconds = 0.002,
    this.seed = 0,
    this.humanize = Humanize.off,
    this.roundRobinMemory,
    this.phraseKey,
    this.resampleCache,
  });

  /// Output sample rate in Hz.
  final int sampleRate;

  /// Output channels (1 or 2).
  final int channels;

  /// Tempo override in BPM, or `null` to use the sequence tempo.
  final double? tempoBpm;

  /// One-shot or seamless loop.
  final RenderMode mode;

  /// Maximum tail length in seconds.
  final double maxTailSeconds;

  /// Master gain in dB.
  final double masterGainDb;

  /// Normalization of the final mix, or `null` for none.
  final NormalizationMode? normalizeMode;

  /// Target for [normalizeMode] (dBFS for peak/RMS, LUFS for lufs).
  final double normalizeTargetDb;

  /// Optional peak ceiling (dBFS) applied together with [normalizeMode].
  final double? peakCeilingDb;

  /// Declick fade length in seconds.
  final double declickSeconds;

  /// Random seed for round robins and humanizing.
  final int seed;

  /// Humanizing for every track (overridden by `Track.humanize`).
  final Humanize humanize;

  /// Round-robin memory shared between renders, or `null` for none.
  final RoundRobinMemory? roundRobinMemory;

  /// Name of the phrase being rendered, or `null`.
  final String? phraseKey;

  /// Cache of pitch-shifted samples shared between renders, or `null`.
  final ResampleCache? resampleCache;

  /// Copy with some fields replaced.
  RenderOptions copyWith({
    int? sampleRate,
    int? channels,
    double? tempoBpm,
    RenderMode? mode,
    double? maxTailSeconds,
    double? masterGainDb,
    NormalizationMode? normalizeMode,
    double? normalizeTargetDb,
    double? peakCeilingDb,
    double? declickSeconds,
    int? seed,
    Humanize? humanize,
    RoundRobinMemory? roundRobinMemory,
    String? phraseKey,
    ResampleCache? resampleCache,
  }) =>
      RenderOptions(
        sampleRate: sampleRate ?? this.sampleRate,
        channels: channels ?? this.channels,
        tempoBpm: tempoBpm ?? this.tempoBpm,
        mode: mode ?? this.mode,
        maxTailSeconds: maxTailSeconds ?? this.maxTailSeconds,
        masterGainDb: masterGainDb ?? this.masterGainDb,
        normalizeMode: normalizeMode ?? this.normalizeMode,
        normalizeTargetDb: normalizeTargetDb ?? this.normalizeTargetDb,
        peakCeilingDb: peakCeilingDb ?? this.peakCeilingDb,
        declickSeconds: declickSeconds ?? this.declickSeconds,
        seed: seed ?? this.seed,
        humanize: humanize ?? this.humanize,
        roundRobinMemory: roundRobinMemory ?? this.roundRobinMemory,
        phraseKey: phraseKey ?? this.phraseKey,
        resampleCache: resampleCache ?? this.resampleCache,
      );

  void _validate() {
    if (sampleRate < 8000 || sampleRate > 192000) {
      throw ArgumentError.value(
          sampleRate, 'sampleRate', 'must be 8000..192000');
    }
    if (channels != 1 && channels != 2) {
      throw ArgumentError.value(channels, 'channels', 'must be 1 or 2');
    }
    if (tempoBpm != null) Sequence.checkTempo(tempoBpm!);
    checkNonNegative(maxTailSeconds, 'maxTailSeconds');
    checkDb(masterGainDb, 'masterGainDb');
    checkNonNegative(declickSeconds, 'declickSeconds');
    humanize.validate();
  }
}

/// Output of [SequenceRenderer.render].
class RenderResult {
  /// Creates a result (normally only the renderer does this).
  RenderResult({
    required this.buffer,
    required this.tempoBpm,
    required this.mode,
    required this.musicalLengthFrames,
    required this.voiceCount,
    required this.skippedEvents,
    required this.peakDb,
    required this.clipped,
    required this.appliedGainDb,
    this.plan,
  });

  /// The rendered audio.
  final AudioBuffer buffer;

  /// Tempo used.
  final double tempoBpm;

  /// Render mode used.
  final RenderMode mode;

  /// Frames covered by `Sequence.lengthBeats` (the loop length in loop
  /// mode; in one-shot mode the buffer may be longer because of the tail).
  final int musicalLengthFrames;

  /// Number of voices (sample playbacks) rendered.
  final int voiceCount;

  /// Events not rendered: starting at/after the sequence end, or matching no
  /// zone of their instrument.
  final int skippedEvents;

  /// Peak of [buffer] in dBFS.
  final double peakDb;

  /// Whether any sample of [buffer] exceeds ±1.0 (would clip in integer
  /// formats). Use `RenderOptions.normalizeMode` or `masterGainDb` to fix.
  final bool clipped;

  /// Total gain applied by master gain and normalization (dB).
  final double appliedGainDb;

  /// The plan that was rendered: the variation, start, gain and tuning of
  /// every note (see [SequenceRenderer.plan]).
  final RenderPlan? plan;

  /// Loop start frame (always 0).
  int get loopStartFrame => 0;

  /// Loop end frame (exclusive): the buffer length in loop mode, the musical
  /// length in one-shot mode.
  int get loopEndFrame =>
      mode == RenderMode.loop ? buffer.frameCount : musicalLengthFrames;

  /// Duration in seconds.
  double get durationSeconds => buffer.durationSeconds;

  /// Encodes [buffer] as WAV bytes (`audio/wav`).
  ///
  /// Loop renders include a `smpl` loop chunk covering the whole file.
  /// 16-bit output is TPDF-dithered by default.
  Uint8List toWav(
          {WavEncoding encoding = WavEncoding.pcm16, bool dither = true}) =>
      WavCodec.encode(
        buffer,
        encoding: encoding,
        dither: dither,
        loops: mode == RenderMode.loop
            ? [WavLoop(startFrame: 0, endFrame: buffer.frameCount)]
            : const [],
      );
}

/// One zone of a [PlannedNote] and the variation it plays.
final class PlannedLayer {
  /// Creates a layer.
  PlannedLayer({required this.zone, required this.sample});

  /// Index of the zone in `Instrument.zones`.
  final int zone;

  /// Index of the variation in `SampleZone.samples`. May be edited.
  int sample;

  @override
  String toString() => 'PlannedLayer(zone $zone, sample $sample)';
}

/// One note of a [RenderPlan]: which variations play, when, how loud and at
/// what tuning. Plain data: edit [startFrame], [endFrame], [gainDb],
/// [cents] or a layer's sample before calling [SequenceRenderer.renderPlan].
final class PlannedNote {
  /// Creates a planned note (normally only [SequenceRenderer.plan] does).
  PlannedNote({
    required this.track,
    required this.event,
    required this.note,
    required this.velocity,
    required this.writtenStartFrame,
    required this.writtenEndFrame,
    required this.startFrame,
    required this.endFrame,
    required this.gainDb,
    required this.cents,
    required this.layers,
    this.timingOffsetFrames = 0,
    this.humanizeLevelDb = 0,
    this.humanizeCents = 0,
  });

  /// Index of the track in `Sequence.tracks`.
  final int track;

  /// Index of the event in `Track.events`.
  final int event;

  /// MIDI note (from the event).
  final int note;

  /// Velocity (from the event; chose the zones).
  final int velocity;

  /// Output frame of the written start, before humanizing.
  final int writtenStartFrame;

  /// Output frame of the written note-off, before humanizing.
  final int writtenEndFrame;

  /// Output frame at which the note's attack is heard. With a
  /// `Sample.attackFrame`, playback starts earlier by the lead-in. In
  /// `RenderMode.oneShot` values below 0 are clamped to 0; in
  /// `RenderMode.loop` they wrap to the end.
  int startFrame;

  /// Output frame of the note-off (ignored by one-shot zones).
  int endFrame;

  /// Gain added to the note in dB: `NoteEvent.gainDb` plus humanized level.
  double gainDb;

  /// Pitch offset in cents: `NoteEvent.detuneCents` plus humanized tuning.
  double cents;

  /// The zones that sound and the variation each plays.
  final List<PlannedLayer> layers;

  /// Humanized start offset that was drawn, in frames (informational).
  final int timingOffsetFrames;

  /// Humanized level that was drawn, in dB (informational).
  final double humanizeLevelDb;

  /// Humanized tuning that was drawn, in cents (informational).
  final double humanizeCents;

  @override
  String toString() => 'PlannedNote(track $track, event $event, '
      '${NoteNames.name(note)}, start $startFrame, end $endFrame, '
      '${gainDb.toStringAsFixed(2)} dB, ${cents.toStringAsFixed(2)} ct, '
      '$layers)';
}

/// Everything decided before audio is rendered: per note the chosen
/// variations, start, gain and tuning. Returned by [SequenceRenderer.plan]
/// and by [RenderResult.plan].
///
/// Edit [notes] (their fields, or the list itself) to enforce your own rules
/// after the random values are drawn, then call
/// [SequenceRenderer.renderPlan]:
///
/// ```dart
/// final plan = renderer.plan(strum, options);
/// final bass = plan.notes.firstWhere((n) => n.note == 40);
/// bass.gainDb = math.max(bass.gainDb, 1.5); // keep the bass on top
/// final result = renderer.renderPlan(plan);
/// ```
final class RenderPlan {
  /// Creates a plan (normally only [SequenceRenderer.plan] does).
  RenderPlan({
    required this.sequence,
    required this.options,
    required this.tempoBpm,
    required this.musicalLengthFrames,
    required List<PlannedNote> notes,
    required this.skippedEvents,
  }) : notes = List.of(notes);

  /// The sequence the plan was made for.
  final Sequence sequence;

  /// The options the plan was made with (also used by `renderPlan`).
  final RenderOptions options;

  /// Tempo used.
  final double tempoBpm;

  /// Frames covered by `Sequence.lengthBeats`.
  final int musicalLengthFrames;

  /// The notes, in the order the round robins were picked. Modifiable.
  final List<PlannedNote> notes;

  /// Events not planned: starting at/after the sequence end, or matching no
  /// zone of their instrument.
  final int skippedEvents;

  /// Output sample rate.
  int get sampleRate => options.sampleRate;

  /// The zone of [layer] of [note].
  SampleZone zoneOf(PlannedNote note, PlannedLayer layer) =>
      sequence.tracks[note.track].instrument.zones[layer.zone];

  /// The sample [layer] of [note] plays.
  Sample sampleOf(PlannedNote note, PlannedLayer layer) =>
      zoneOf(note, layer).samples[layer.sample];

  /// The event [note] was planned from.
  NoteEvent eventOf(PlannedNote note) =>
      sequence.tracks[note.track].events[note.event];

  /// Converts milliseconds to output frames (rounded).
  int msToFrames(double ms) => (ms * sampleRate / 1000).round();
}

/// A caller-owned cache of pitch-shifted samples, kept between renders.
///
/// Without one, each render resamples a pitch-shifted sample once (per
/// playback rate) and throws the result away. With one, later renders reuse
/// it, and humanized tuning plays the cached copy through a cheap
/// high-quality fine step instead of a new sinc resample per note.
///
/// Entries are keyed by `Sample.id` when set (samples with the same id must
/// hold the same audio), otherwise by the sample's [AudioBuffer] object, plus
/// the playback range and rate. So zones and samples may be rebuilt for every
/// render: keep the decoded buffers (or set ids). Least recently used
/// entries are dropped after a render while [bytes] exceeds [maxBytes].
///
/// The cache is not shared between isolates: keep one per worker isolate.
///
/// ```dart
/// final cache = ResampleCache(maxBytes: 32 << 20);
/// final options = RenderOptions(resampleCache: cache, humanize: h);
/// ```
final class ResampleCache {
  /// Creates an empty cache holding up to about [maxBytes] of audio.
  ResampleCache({this.maxBytes = 64 << 20}) {
    if (maxBytes < 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be >= 0');
    }
  }

  ResampleCache._unbounded() : maxBytes = -1;

  /// Byte limit (checked after each render).
  final int maxBytes;

  final LinkedHashMap<(Object, int, int, double), ResampledSource> _map =
      LinkedHashMap();

  /// Number of cached sources.
  int get length => _map.length;

  /// Bytes of audio held.
  int get bytes => _map.values.fold(0, (s, v) => s + v.bytes);

  /// Empties the cache.
  void clear() => _map.clear();

  ResampledSource _source(Sample s, double rate) {
    final b = s.playbackBuffer;
    final id = s.id;
    final Object audio =
        id != null ? (id, b.frameCount, b.sampleRate, b.channelCount) : b;
    final key = (audio, s.startFrame, s.endFrame, rate);
    final hit = _map.remove(key);
    final src = hit ?? ResampledSource(s, rate, Interpolation.sinc);
    _map[key] = src;
    return src;
  }

  void _trim() {
    if (maxBytes < 0) return;
    var total = bytes;
    while (total > maxBytes && _map.isNotEmpty) {
      final k = _map.keys.first;
      total -= _map.remove(k)!.bytes;
    }
  }

  @override
  String toString() => 'ResampleCache($length sources, $bytes bytes)';
}

class _Trigger {
  _Trigger(this.frame, this.offFrame, this.track, this.eventIndex, this.event);
  final int frame;
  final int offFrame;
  final int track;
  final int eventIndex;
  final NoteEvent event;
}

class _LayerStart {
  _LayerStart({
    required this.frame,
    required this.index,
    required this.track,
    required this.noteIndex,
    required this.zone,
    required this.sample,
    required this.offFrame,
    required this.skip,
    required this.rate,
    required this.fineRate,
    required this.gain,
    required this.pan,
    required this.cache,
    required this.groups,
  });
  final int frame;
  final int index;
  final int track;
  final int noteIndex;
  final SampleZone zone;
  final Sample sample;
  final int? offFrame;
  final int skip;
  final double rate;
  final double fineRate;
  final double gain;
  final double pan;
  final ResampledSource? cache;
  final Set<int?> groups;
}

/// Renders [Sequence]s and single notes to audio. Stateless and reusable
/// (state between renders lives in the caller's [RoundRobinMemory] and
/// [ResampleCache]).
///
/// ```dart
/// const renderer = SequenceRenderer();
/// final result = renderer.render(sequence,
///     const RenderOptions(tempoBpm: 100, mode: RenderMode.loop));
/// final wavBytes = result.toWav();      // play with just_audio / audioplayers
/// ```
///
/// Rendering is synchronous and CPU-bound. In Flutter on native platforms,
/// run it off the UI thread: `await Isolate.run(() => renderer.render(seq))`.
class SequenceRenderer {
  /// Creates a renderer.
  const SequenceRenderer();

  /// Renders [sequence] with [options]. Never throws for valid inputs.
  ///
  /// The same as `renderPlan(plan(sequence, options))`; the plan is in
  /// [RenderResult.plan].
  RenderResult render(Sequence sequence,
          [RenderOptions options = const RenderOptions()]) =>
      renderPlan(plan(sequence, options));

  /// Decides everything about [sequence] without rendering audio: per note
  /// the zones and round-robin variations, the start (after humanizing),
  /// gain and tuning. Updates `options.roundRobinMemory` (copy it first if
  /// the take may be dropped).
  ///
  /// Random values come from separate streams for round robins, timing,
  /// level and tuning, seeded by `options.seed` and the memory's take
  /// counter, so the same input, seed and memory state give the same plan.
  RenderPlan plan(Sequence sequence,
      [RenderOptions options = const RenderOptions()]) {
    options._validate();
    final sr = options.sampleRate;
    final tempo = options.tempoBpm ?? sequence.tempoBpm;
    final framesPerBeat = 60.0 / tempo * sr;
    final lengthFrames =
        math.max(1, (sequence.lengthBeats * framesPerBeat).round());
    final loop = options.mode == RenderMode.loop;

    final triggers = <_Trigger>[];
    var skipped = 0;
    for (var t = 0; t < sequence.tracks.length; t++) {
      final track = sequence.tracks[t];
      if (track.muted) continue;
      for (var j = 0; j < track.events.length; j++) {
        final e = track.events[j];
        final start = (e.startBeat * framesPerBeat).round();
        if (start >= lengthFrames) {
          skipped++;
          continue;
        }
        final off = math.max(start + 1, (e.endBeat * framesPerBeat).round());
        triggers.add(_Trigger(start, off, t, j, e));
      }
    }
    triggers.sort((a, b) => a.frame != b.frame
        ? a.frame.compareTo(b.frame)
        : a.track.compareTo(b.track));

    final memory = options.roundRobinMemory;
    final take = memory?.takes ?? 0;
    final seed = options.seed;
    final picker = RoundRobinPicker(
        memory ?? RoundRobinMemory(maxEntries: 1 << 30),
        math.Random(memory == null ? seed : mixSeed(seed, 0, take)),
        options.phraseKey);
    final timingRandom = math.Random(mixSeed(seed, 1, take));
    final levelRandom = math.Random(mixSeed(seed, 2, take));
    final tuneRandom = math.Random(mixSeed(seed, 3, take));
    double tri(math.Random r) => r.nextDouble() + r.nextDouble() - 1;

    final notes = <PlannedNote>[];
    final firstDone = <int>{};
    for (final trig in triggers) {
      final track = sequence.tracks[trig.track];
      final inst = track.instrument;
      final e = trig.event;
      // One draw per stream and note, whatever is enabled, so turning one
      // kind of humanizing on never changes the others.
      final uTiming = tri(timingRandom);
      final uLevel = tri(levelRandom);
      final uTune = tri(tuneRandom);
      final layers = <PlannedLayer>[];
      for (var zi = 0; zi < inst.zones.length; zi++) {
        final z = inst.zones[zi];
        if (!z.matches(e.note, e.velocity)) continue;
        layers.add(PlannedLayer(zone: zi, sample: picker.pick(z)));
      }
      if (layers.isEmpty) {
        skipped++;
        continue;
      }
      final flags = track.humanize ?? options.humanize;
      final h = e.humanize ?? flags;
      final maxFrames = (h.timingMs * sr / 1000).floor();
      var offset = maxFrames == 0
          ? 0
          : (uTiming * h.timingMs * sr / 1000)
              .round()
              .clamp(-maxFrames, maxFrames);
      if (flags.keepFirstNote && firstDone.add(trig.track)) offset = 0;
      firstDone.add(trig.track);
      final level = h.levelDb == 0 ? 0.0 : uLevel * h.levelDb;
      final tune = h.tuneCents == 0 ? 0.0 : uTune * h.tuneCents;
      var start = trig.frame + offset;
      var end = flags.keepNoteEnds ? trig.offFrame : trig.offFrame + offset;
      (start, end) = _placeNote(start, end, loop, lengthFrames);
      notes.add(PlannedNote(
        track: trig.track,
        event: trig.eventIndex,
        note: e.note,
        velocity: e.velocity,
        writtenStartFrame: trig.frame,
        writtenEndFrame: trig.offFrame,
        startFrame: start,
        endFrame: end,
        gainDb: level == 0 ? e.gainDb : e.gainDb + level,
        cents: tune == 0 ? e.detuneCents : e.detuneCents + tune,
        layers: layers,
        timingOffsetFrames: offset,
        humanizeLevelDb: level,
        humanizeCents: tune,
      ));
    }
    picker
      ..commit()
      ..finishTake();
    return RenderPlan(
      sequence: sequence,
      options: options,
      tempoBpm: tempo,
      musicalLengthFrames: lengthFrames,
      notes: notes,
      skippedEvents: skipped,
    );
  }

  // Clamps a start before 0 (one-shot) or wraps it to the end (loop), and
  // keeps the note-off after the start.
  static (int, int) _placeNote(int start, int end, bool loop, int length) {
    if (start < 0) {
      if (loop) {
        final shift = ((-start + length - 1) ~/ length) * length;
        start += shift;
        end += shift;
      } else {
        start = 0;
      }
    }
    return (start, math.max(end, start + 1));
  }

  /// Renders a [plan] made by [plan] (and possibly edited). The plan's
  /// options give the output format; its sequence gives the instruments.
  /// Never throws for valid plans; throws [RangeError] for a track, event,
  /// zone or sample index that is out of range.
  RenderResult renderPlan(RenderPlan plan) {
    final sequence = plan.sequence;
    final options = plan.options;
    options._validate();
    final sr = options.sampleRate;
    final lengthFrames = plan.musicalLengthFrames;
    final tailFrames = (options.maxTailSeconds * sr).round();
    final capFrames = lengthFrames + tailFrames;
    final declick = math.max(1, (options.declickSeconds * sr).round());
    final loop = options.mode == RenderMode.loop;
    final cache = options.resampleCache ?? ResampleCache._unbounded();

    // Every layer of every note starts a voice.
    final starts = <_LayerStart>[];
    var skipped = plan.skippedEvents;
    for (var ni = 0; ni < plan.notes.length; ni++) {
      final n = plan.notes[ni];
      RangeError.checkValidIndex(n.track, sequence.tracks, 'track');
      final track = sequence.tracks[n.track];
      RangeError.checkValidIndex(n.event, track.events, 'event');
      final inst = track.instrument;
      final e = track.events[n.event];
      final (start, end) =
          _placeNote(n.startFrame, n.endFrame, loop, lengthFrames);
      final velGain = inst.velocityCurve.gainFor(e.velocity);
      final groups = <int?>{};
      for (final l in n.layers) {
        RangeError.checkValidIndex(l.zone, inst.zones, 'zone');
        final g = inst.zones[l.zone].chokeGroup;
        if (g != null) groups.add(g);
      }
      var started = false;
      for (final l in n.layers) {
        final z = inst.zones[l.zone];
        RangeError.checkValidIndex(l.sample, z.samples, 'sample');
        final sample = z.samples[l.sample];
        final sinc = inst.interpolation == Interpolation.sinc;
        // Tuning beyond the written detune goes through the cheap fine step
        // on top of the cached resample (when there is one).
        final fine = n.cents - e.detuneCents;
        final useFine = fine != 0 &&
            fine.abs() <= FineInterpolator.maxCents &&
            sinc &&
            !sample.isLooped;
        final shift = z.semitoneShift(sample, e.note) +
            (useFine ? e.detuneCents : n.cents) / 100.0;
        final rate = semitonesToRatio(shift) * sample.sampleRate / sr;
        final fineRate = useFine ? semitonesToRatio(fine / 100.0) : 1.0;
        final gainDb =
            sample.gainDb + z.gainDb + inst.gainDb + track.gainDb + n.gainDb;
        final pan = (z.pan + inst.pan + track.pan).clamp(-1.0, 1.0);
        final oneShot =
            z.triggerMode == TriggerMode.oneShot && !sample.isLooped;
        // Pitch-shifted, non-looping samples are resampled once and shared
        // by every voice playing them at the same rate.
        final cached = (rate != 1.0 && !sample.isLooped && sinc)
            ? cache._source(sample, rate)
            : null;
        // Start early by the lead-in so the attack lands on the note start.
        final lead = sample.leadInFrames;
        var frame =
            lead == 0 ? start : start - (lead / (rate * fineRate)).round();
        var off = end;
        var skip = 0;
        if (frame < 0) {
          if (loop) {
            final shift =
                ((-frame + lengthFrames - 1) ~/ lengthFrames) * lengthFrames;
            frame += shift;
            off += shift;
          } else {
            skip = -frame;
            frame = 0;
          }
        }
        if (frame >= capFrames) continue;
        starts.add(_LayerStart(
          frame: frame,
          index: starts.length,
          track: n.track,
          noteIndex: ni,
          zone: z,
          sample: sample,
          offFrame: oneShot ? null : off,
          skip: skip,
          rate: rate,
          fineRate: fineRate,
          gain: dbToGain(gainDb) * velGain,
          pan: pan,
          cache: cached,
          groups: groups,
        ));
        started = true;
      }
      if (!started && n.layers.isNotEmpty) skipped++;
    }
    starts.sort((a, b) =>
        a.frame != b.frame ? a.frame.compareTo(b.frame) : a.index - b.index);

    final out = List.generate(options.channels, (_) => Float32List(capFrames));
    final voicesByTrack =
        List.generate(sequence.tracks.length, (_) => <Voice>[]);
    final choked = <int>{};
    var order = 0;
    var voiceCount = 0;
    var lastFrame = 0;
    var ti = 0;
    var frame = 0;
    var forcedEnd = false;

    bool anyActive() => voicesByTrack.any((v) => v.isNotEmpty);

    while (frame < capFrames && (ti < starts.length || anyActive())) {
      // Start voices at this frame.
      while (ti < starts.length && starts[ti].frame == frame) {
        final s = starts[ti++];
        final track = sequence.tracks[s.track];
        final inst = track.instrument;
        final active = voicesByTrack[s.track];
        // Choke groups: once per note, when its first voice starts.
        if (s.groups.isNotEmpty && choked.add(s.noteIndex)) {
          final f = math.max(declick, (inst.chokeFadeSeconds * sr).round());
          for (final v in active) {
            if (s.groups.contains(v.zone.chokeGroup)) v.kill(f);
          }
        }
        // Voice stealing: fade out the oldest (released voices first).
        final sounding = active.where((v) => !v.releasing).toList();
        if (sounding.length >= inst.maxPolyphony) {
          sounding.sort((a, b) => a.order.compareTo(b.order));
          sounding.first.kill(declick);
        }
        active.add(Voice(
          sample: s.sample,
          zone: s.zone,
          startFrame: s.frame,
          noteOffFrame: s.offFrame,
          rate: s.rate,
          envelope: s.zone.envelope ?? inst.envelope,
          outputSampleRate: sr,
          declickSeconds: options.declickSeconds,
          gain: s.gain,
          pan: s.pan,
          quality: inst.interpolation,
          order: order++,
          cache: s.cache,
          skipFrames: s.skip,
          fineRate: s.fineRate,
        ));
        voiceCount++;
      }
      // Force-fade everything shortly before the hard cap.
      if (!forcedEnd && frame >= capFrames - declick) {
        for (final vs in voicesByTrack) {
          for (final v in vs) {
            v.kill(declick);
          }
        }
        forcedEnd = true;
      }
      var segEnd = ti < starts.length ? starts[ti].frame : capFrames;
      if (!forcedEnd && segEnd > capFrames - declick) {
        segEnd = math.max(frame + 1, capFrames - declick);
      }
      segEnd = math.min(segEnd, capFrames);
      for (final vs in voicesByTrack) {
        for (final v in vs) {
          final w = v.render(out, frame, segEnd);
          if (w > lastFrame) lastFrame = w;
        }
        vs.removeWhere((v) => v.done);
      }
      if (ti >= starts.length && !anyActive()) break;
      frame = segEnd;
    }
    cache._trim();

    AudioBuffer buffer;
    if (loop) {
      // Wrap everything after the loop end back onto the start.
      final loopOut =
          List.generate(options.channels, (_) => Float32List(lengthFrames));
      for (var c = 0; c < options.channels; c++) {
        final src = out[c];
        final dst = loopOut[c];
        final n = math.min(lastFrame, capFrames);
        for (var i = 0; i < n; i++) {
          dst[i % lengthFrames] += src[i];
        }
      }
      buffer = AudioBuffer(loopOut, sampleRate: sr);
    } else {
      final total = math.max(lengthFrames, lastFrame);
      buffer = AudioBuffer(
          [for (final c in out) Float32List.sublistView(c, 0, total)],
          sampleRate: sr);
      // Copy so the result does not keep the larger scratch buffer alive.
      buffer = buffer.copy();
    }

    var gainDb = options.masterGainDb;
    if (options.normalizeMode != null) {
      final pre =
          gainDb == 0 ? buffer : AudioProcessor.applyGain(buffer, gainDb);
      gainDb += AudioProcessor.normalizationGainDb(pre,
          mode: options.normalizeMode!,
          targetDb: options.normalizeTargetDb,
          peakCeilingDb: options.peakCeilingDb);
    }
    if (gainDb != 0) {
      final g = dbToGain(gainDb);
      for (final ch in buffer.channels) {
        for (var i = 0; i < ch.length; i++) {
          ch[i] *= g;
        }
      }
    }
    final peak = LoudnessMeter.peak(buffer);
    return RenderResult(
      buffer: buffer,
      tempoBpm: plan.tempoBpm,
      mode: options.mode,
      musicalLengthFrames: lengthFrames,
      voiceCount: voiceCount,
      skippedEvents: skipped,
      peakDb: gainToDb(peak),
      clipped: peak > 1.0,
      appliedGainDb: gainDb,
      plan: plan,
    );
  }

  /// Renders one note of [instrument] and returns the audio (note-on at
  /// frame 0, note-off after [durationSeconds], then up to [tailSeconds] of
  /// release). Handy for previews and tests.
  AudioBuffer renderNote(
    Instrument instrument, {
    required int note,
    int velocity = 100,
    required double durationSeconds,
    double tailSeconds = 5,
    RenderOptions options = const RenderOptions(),
  }) {
    final seq = Sequence(
      tempoBpm: 60, // 1 beat = 1 second
      lengthBeats: durationSeconds,
      tracks: [
        Track(instrument: instrument, events: [
          NoteEvent(
              note: note,
              velocity: velocity,
              startBeat: 0,
              durationBeats: durationSeconds),
        ]),
      ],
    );
    return render(
            seq,
            options.copyWith(
                tempoBpm: 60,
                mode: RenderMode.oneShot,
                maxTailSeconds: tailSeconds))
        .buffer;
  }
}
