import 'dart:math' as math;
import 'dart:typed_data';

import '../audio_buffer.dart';
import '../dsp/loudness.dart';
import '../dsp/processing.dart';
import '../dsp/resampler.dart';
import '../dsp/util.dart';
import '../instrument.dart';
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
  /// * [seed]: seeds random round robins; same seed = identical output.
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

  /// Random seed for round robins.
  final int seed;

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

class _Trigger {
  _Trigger(this.frame, this.offFrame, this.track, this.event);
  final int frame;
  final int offFrame;
  final int track;
  final NoteEvent event;
}

/// Renders [Sequence]s and single notes to audio. Stateless and reusable.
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
  RenderResult render(Sequence sequence,
      [RenderOptions options = const RenderOptions()]) {
    options._validate();
    final sr = options.sampleRate;
    final tempo = options.tempoBpm ?? sequence.tempoBpm;
    final framesPerBeat = 60.0 / tempo * sr;
    final lengthFrames =
        math.max(1, (sequence.lengthBeats * framesPerBeat).round());
    final tailFrames = (options.maxTailSeconds * sr).round();
    final capFrames = lengthFrames + tailFrames;
    final declick = math.max(1, (options.declickSeconds * sr).round());

    // Collect triggers.
    final triggers = <_Trigger>[];
    var skipped = 0;
    for (var t = 0; t < sequence.tracks.length; t++) {
      final track = sequence.tracks[t];
      if (track.muted) continue;
      for (final e in track.events) {
        final start = (e.startBeat * framesPerBeat).round();
        if (start >= lengthFrames) {
          skipped++;
          continue;
        }
        final off = math.max(start + 1, (e.endBeat * framesPerBeat).round());
        triggers.add(_Trigger(start, off, t, e));
      }
    }
    triggers.sort((a, b) => a.frame != b.frame
        ? a.frame.compareTo(b.frame)
        : a.track.compareTo(b.track));

    final out = List.generate(options.channels, (_) => Float32List(capFrames));
    final rr = RoundRobinState(math.Random(options.seed));
    final cache = <(Sample, double), ResampledSource>{};
    final voicesByTrack =
        List.generate(sequence.tracks.length, (_) => <Voice>[]);
    var order = 0;
    var voiceCount = 0;
    var lastFrame = 0;
    var ti = 0;
    var frame = 0;
    var forcedEnd = false;

    bool anyActive() => voicesByTrack.any((v) => v.isNotEmpty);

    while (frame < capFrames && (ti < triggers.length || anyActive())) {
      // Start voices for triggers at this frame.
      while (ti < triggers.length && triggers[ti].frame == frame) {
        final trig = triggers[ti++];
        final track = sequence.tracks[trig.track];
        final started = _startNote(track, trig, rr, options, declick, order,
            voicesByTrack[trig.track], cache);
        if (started == 0) skipped++;
        order += started;
        voiceCount += started;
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
      var segEnd = ti < triggers.length ? triggers[ti].frame : capFrames;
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
      if (ti >= triggers.length && !anyActive()) break;
      frame = segEnd;
    }

    AudioBuffer buffer;
    if (options.mode == RenderMode.loop) {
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
      tempoBpm: tempo,
      mode: options.mode,
      musicalLengthFrames: lengthFrames,
      voiceCount: voiceCount,
      skippedEvents: skipped,
      peakDb: gainToDb(peak),
      clipped: peak > 1.0,
      appliedGainDb: gainDb,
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

  int _startNote(
      Track track,
      _Trigger trig,
      RoundRobinState rr,
      RenderOptions options,
      int declick,
      int order,
      List<Voice> active,
      Map<(Sample, double), ResampledSource> cache) {
    final inst = track.instrument;
    final e = trig.event;
    final zones = inst.zonesFor(e.note, e.velocity);
    if (zones.isEmpty) return 0;
    final sr = options.sampleRate;

    // Choke groups.
    final groups = {
      for (final z in zones)
        if (z.chokeGroup != null) z.chokeGroup
    };
    if (groups.isNotEmpty) {
      final f = math.max(declick, (inst.chokeFadeSeconds * sr).round());
      for (final v in active) {
        if (groups.contains(v.zone.chokeGroup)) v.kill(f);
      }
    }

    final velGain = inst.velocityCurve.gainFor(e.velocity);
    var started = 0;
    for (final z in zones) {
      // Voice stealing: fade out the oldest (released voices first).
      final sounding = active.where((v) => !v.releasing).toList();
      if (sounding.length >= inst.maxPolyphony) {
        sounding.sort((a, b) => a.order.compareTo(b.order));
        sounding.first.kill(declick);
      }
      final sample = rr.pick(z);
      final shift = z.semitoneShift(sample, e.note) + e.detuneCents / 100.0;
      final rate = semitonesToRatio(shift) * sample.sampleRate / sr;
      final oneShot = z.triggerMode == TriggerMode.oneShot && !sample.isLooped;
      final gainDb = sample.gainDb + z.gainDb + inst.gainDb + track.gainDb;
      final pan = (z.pan + inst.pan + track.pan).clamp(-1.0, 1.0);
      // Pitch-shifted, non-looping samples are resampled once per render and
      // shared by every voice playing them at the same rate.
      final cached = (rate != 1.0 &&
              !sample.isLooped &&
              inst.interpolation == Interpolation.sinc)
          ? cache[(sample, rate)] ??=
              ResampledSource(sample, rate, inst.interpolation)
          : null;
      active.add(Voice(
        sample: sample,
        zone: z,
        startFrame: trig.frame,
        noteOffFrame: oneShot ? null : trig.offFrame,
        rate: rate,
        envelope: z.envelope ?? inst.envelope,
        outputSampleRate: sr,
        declickSeconds: options.declickSeconds,
        gain: dbToGain(gainDb) * velGain,
        pan: pan,
        quality: inst.interpolation,
        order: order + started,
        cache: cached,
      ));
      started++;
    }
    return started;
  }
}
