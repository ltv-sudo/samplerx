import 'dart:typed_data';

import 'audio_buffer.dart';
import 'dsp/loop_tools.dart';
import 'dsp/processing.dart';
import 'dsp/util.dart';
import 'wav/wav_codec.dart';

/// How a [SampleLoop] behaves during playback.
enum SampleLoopMode {
  /// No looping (the loop region is ignored).
  none,

  /// Loop for as long as the voice sounds; the voice ends only when its
  /// envelope release finishes. Use for sustained tones and pads.
  continuous,

  /// Loop while the note is held; after note-off, playback continues past
  /// the loop end through the rest of the sample (e.g. a recorded release).
  sustain,
}

/// A loop region within a [Sample], in frames of the sample's buffer.
///
/// ```dart
/// // Loop 1.0 s … 3.0 s with a 50 ms crossfade, at 44.1 kHz:
/// final loop = SampleLoop.fromSeconds(startSeconds: 1.0, endSeconds: 3.0,
///     crossfadeSeconds: 0.05, sampleRate: 44100);
/// ```
class SampleLoop {
  /// Creates a loop over frames `[startFrame, endFrame)`.
  ///
  /// [crossfadeFrames] > 0 bakes a crossfade into the sample when the
  /// [Sample] is constructed (see [LoopTools.crossfadeLoop]); it must be
  /// ≤ [startFrame] and ≤ the loop length.
  const SampleLoop({
    required this.startFrame,
    required this.endFrame,
    this.crossfadeFrames = 0,
    this.mode = SampleLoopMode.continuous,
    this.crossfadeCurve = FadeCurve.equalPower,
  });

  /// Creates a loop from times in seconds, converted at [sampleRate].
  factory SampleLoop.fromSeconds({
    required double startSeconds,
    required double endSeconds,
    double crossfadeSeconds = 0,
    required int sampleRate,
    SampleLoopMode mode = SampleLoopMode.continuous,
    FadeCurve crossfadeCurve = FadeCurve.equalPower,
  }) =>
      SampleLoop(
        startFrame: (startSeconds * sampleRate).round(),
        endFrame: (endSeconds * sampleRate).round(),
        crossfadeFrames: (crossfadeSeconds * sampleRate).round(),
        mode: mode,
        crossfadeCurve: crossfadeCurve,
      );

  /// First frame of the loop.
  final int startFrame;

  /// Frame after the last looped frame (exclusive).
  final int endFrame;

  /// Length of the baked crossfade in frames (0 = none).
  final int crossfadeFrames;

  /// Loop behaviour.
  final SampleLoopMode mode;

  /// Curve used for the crossfade.
  final FadeCurve crossfadeCurve;

  /// Loop length in frames.
  int get lengthFrames => endFrame - startFrame;

  @override
  String toString() =>
      'SampleLoop($startFrame..$endFrame, xf $crossfadeFrames, ${mode.name})';
}

/// One audio recording plus how to play it: root pitch, tuning, gain,
/// playback range and an optional loop.
///
/// Samples are immutable. When a loop with a crossfade is given, the
/// crossfade is baked once at construction into [playbackBuffer]; [buffer]
/// keeps the original audio.
///
/// ```dart
/// final kick = Sample.fromWav(kickBytes, name: 'kick', rootNote: 36);
/// final tone = Sample(buffer, rootNote: NoteNames.parse('A3'),
///     loop: const SampleLoop(startFrame: 44100, endFrame: 132300,
///         crossfadeFrames: 4410));
/// ```
class Sample {
  /// Creates a sample.
  ///
  /// * [rootNote]: MIDI note at which the audio plays at its original pitch.
  /// * [tuneCents]: fine tuning added to every note (e.g. −12 corrects a
  ///   recording that is 12 cents sharp).
  /// * [gainDb]: per-sample gain (e.g. to balance round-robin variations).
  /// * [startFrame]/[endFrame]: playback range (end exclusive, default end
  ///   of buffer).
  /// * [loop]: optional loop region inside the playback range.
  /// * [id]: a stable name for this recording, used by `RoundRobinMemory`
  ///   (to remember which variation played last even when zones and samples
  ///   are rebuilt) and by `ResampleCache`. Samples with the same id must
  ///   hold the same audio.
  /// * [attackFrame]: the buffer frame where the attack is heard (for
  ///   example after a breath, a pick noise or a slow swell). When set, a
  ///   note's start time is when this frame is heard, corrected for the
  ///   playback rate, so variations with different lead-ins line up. Must lie
  ///   within [startFrame]…[endFrame]. `null` (default) = [startFrame].
  ///
  /// Throws [ArgumentError]/[RangeError] for invalid ranges.
  Sample(
    this.buffer, {
    this.name,
    this.rootNote = 60,
    this.tuneCents = 0,
    this.gainDb = 0,
    this.startFrame = 0,
    int? endFrame,
    this.loop,
    this.id,
    this.attackFrame,
  })  : endFrame = endFrame ?? buffer.frameCount,
        playbackBuffer = _bake(buffer, loop) {
    checkMidiNote(rootNote, 'rootNote');
    checkDb(gainDb, 'gainDb');
    if (!tuneCents.isFinite) throw ArgumentError.value(tuneCents, 'tuneCents');
    RangeError.checkValidRange(
        startFrame, this.endFrame, buffer.frameCount, 'startFrame', 'endFrame');
    final a = attackFrame;
    if (a != null && (a < startFrame || a >= this.endFrame)) {
      throw RangeError.range(a, startFrame, this.endFrame - 1, 'attackFrame',
          'must lie within the playback range');
    }
    final l = loop;
    if (l != null && l.mode != SampleLoopMode.none) {
      if (l.startFrame < startFrame ||
          l.endFrame > this.endFrame ||
          l.startFrame >= l.endFrame) {
        throw ArgumentError(
            'Loop [${l.startFrame}, ${l.endFrame}) must lie within the '
            'playback range [$startFrame, ${this.endFrame}) and be non-empty.');
      }
    }
  }

  /// Decodes WAV [bytes] into a sample.
  ///
  /// If the file has a `smpl` chunk, its first loop and MIDI unity note are
  /// used unless [loop] / [rootNote] are given or [useEmbeddedLoop] is false.
  /// Embedded loops get [embeddedLoopMode] and no crossfade.
  factory Sample.fromWav(
    Uint8List bytes, {
    String? name,
    int? rootNote,
    double tuneCents = 0,
    double gainDb = 0,
    SampleLoop? loop,
    bool useEmbeddedLoop = true,
    SampleLoopMode embeddedLoopMode = SampleLoopMode.continuous,
  }) {
    final info = WavCodec.inspect(bytes);
    final buffer = WavCodec.decode(bytes);
    var l = loop;
    if (l == null && useEmbeddedLoop && info.loops.isNotEmpty) {
      final w = info.loops.first;
      if (w.endFrame <= buffer.frameCount && w.startFrame < w.endFrame) {
        l = SampleLoop(
            startFrame: w.startFrame,
            endFrame: w.endFrame,
            mode: embeddedLoopMode);
      }
    }
    return Sample(buffer,
        name: name,
        rootNote: rootNote ?? info.midiRootNote ?? 60,
        tuneCents: tuneCents,
        gainDb: gainDb,
        loop: l);
  }

  /// The original audio.
  final AudioBuffer buffer;

  /// Audio actually played: [buffer] with the loop crossfade baked in (or
  /// [buffer] itself when there is no crossfade).
  final AudioBuffer playbackBuffer;

  /// Optional display name (e.g. the file name).
  final String? name;

  /// MIDI note at which the sample plays at original pitch.
  final int rootNote;

  /// Fine tuning in cents.
  final double tuneCents;

  /// Gain in dB.
  final double gainDb;

  /// First frame played.
  final int startFrame;

  /// Frame after the last frame played (exclusive).
  final int endFrame;

  /// Loop region, or `null`.
  final SampleLoop? loop;

  /// Stable identifier of the recording, or `null` (see the constructor).
  final String? id;

  /// Buffer frame where the attack is heard, or `null` for [startFrame].
  final int? attackFrame;

  /// Frames played before the attack ([attackFrame] − [startFrame], or 0).
  int get leadInFrames => attackFrame == null ? 0 : attackFrame! - startFrame;

  /// Whether this sample has an active loop.
  bool get isLooped => loop != null && loop!.mode != SampleLoopMode.none;

  /// Sample rate of the audio.
  int get sampleRate => buffer.sampleRate;

  /// Returns a copy with some properties replaced. Passing [buffer] keeps
  /// the playback range only if it still fits; otherwise pass new ranges.
  /// Passing [buffer] also drops [attackFrame] unless a new one is given.
  Sample copyWith({
    AudioBuffer? buffer,
    String? name,
    int? rootNote,
    double? tuneCents,
    double? gainDb,
    int? startFrame,
    int? endFrame,
    SampleLoop? loop,
    bool clearLoop = false,
    String? id,
    int? attackFrame,
    bool clearAttackFrame = false,
  }) {
    final b = buffer ?? this.buffer;
    return Sample(b,
        name: name ?? this.name,
        rootNote: rootNote ?? this.rootNote,
        tuneCents: tuneCents ?? this.tuneCents,
        gainDb: gainDb ?? this.gainDb,
        startFrame: startFrame ?? (buffer == null ? this.startFrame : 0),
        endFrame: endFrame ?? (buffer == null ? this.endFrame : b.frameCount),
        loop: clearLoop ? null : (loop ?? this.loop),
        id: id ?? this.id,
        attackFrame: clearAttackFrame
            ? null
            : (attackFrame ?? (buffer == null ? this.attackFrame : null)));
  }

  static AudioBuffer _bake(AudioBuffer buffer, SampleLoop? loop) {
    if (loop == null ||
        loop.mode == SampleLoopMode.none ||
        loop.crossfadeFrames == 0) {
      return buffer;
    }
    return LoopTools.crossfadeLoop(buffer,
        loopStart: loop.startFrame,
        loopEnd: loop.endFrame,
        crossfadeFrames: loop.crossfadeFrames,
        curve: loop.crossfadeCurve);
  }

  @override
  String toString() =>
      'Sample(${id ?? name ?? 'unnamed'}, root ${NoteNames.name(rootNote)}, '
      '${buffer.durationSeconds.toStringAsFixed(2)} s${isLooped ? ', $loop' : ''})';
}
