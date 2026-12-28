import 'dsp/util.dart';

/// Small random differences in timing, level and tuning that make each
/// render of a phrase sound like a new performance.
///
/// Every value is a hard maximum in either direction: a note's start moves
/// by at most ±[timingMs], its level by at most ±[levelDb] and its pitch by
/// at most ±[tuneCents]. Values follow a triangular distribution (most
/// differences are small, the average is 0). Timing, level and tuning each
/// use their own random stream, so turning one on never changes the others.
///
/// Set it on `RenderOptions.humanize` (every track), override it per track
/// with [Track.humanize] and per note with [NoteEvent.humanize]:
///
/// ```dart
/// final options = RenderOptions(
///   humanize: Humanize.subtle(noteSpacingMs: 25), // strummed chord
///   roundRobinMemory: memory,
/// );
/// final bass = NoteEvent(note: 40, startBeat: 0, durationBeats: 4,
///     humanize: Humanize.subtleBass(noteSpacingMs: 25));
/// ```
///
/// * Level is a gain applied after the zone is chosen: it never changes the
///   velocity or the velocity layer.
/// * Tuning adds to [NoteEvent.detuneCents], `Sample.tuneCents` and the
///   zone's pitch shift.
/// * Timing moves the note's start (the moment its attack is heard). A start
///   that would fall before 0 is clamped to 0 in `RenderMode.oneShot` and
///   wrapped to the end in `RenderMode.loop`.
class Humanize {
  /// Creates humanize settings. All values are maximums (≥ 0); 0 = off.
  ///
  /// * [keepFirstNote]: the earliest note of each track keeps its exact
  ///   start, so the phrase's first attack stays in sync with anything
  ///   outside the audio (an animation, another player).
  /// * [keepNoteEnds]: notes end where they were written (only the start
  ///   moves), so notes that end together still do.
  ///
  /// [keepFirstNote] and [keepNoteEnds] are read from the render or track
  /// setting; on [NoteEvent.humanize] only the three maximums count.
  const Humanize({
    this.timingMs = 0,
    this.levelDb = 0,
    this.tuneCents = 0,
    this.keepFirstNote = false,
    this.keepNoteEnds = false,
  });

  /// Reference values that are noticeable but subtle on a strummed chord:
  /// timing ±(2 ms + 6 % of [noteSpacingMs]), level ±2 dB, tuning ±4 cents.
  /// [noteSpacingMs] is the time between neighbouring notes of the strum.
  const Humanize.subtle({
    double noteSpacingMs = 0,
    this.keepFirstNote = false,
    this.keepNoteEnds = false,
  })  : timingMs = 2 + 0.06 * noteSpacingMs,
        levelDb = 2,
        tuneCents = 4;

  /// Like [Humanize.subtle] with less level (±0.5 dB) and tuning
  /// (±1.5 cents) variation, for a bass note under a chord.
  const Humanize.subtleBass({
    double noteSpacingMs = 0,
    this.keepFirstNote = false,
    this.keepNoteEnds = false,
  })  : timingMs = 2 + 0.06 * noteSpacingMs,
        levelDb = 0.5,
        tuneCents = 1.5;

  /// No humanizing (the default).
  static const Humanize off = Humanize();

  /// Maximum start-time difference in milliseconds (either way).
  final double timingMs;

  /// Maximum level difference in dB (either way).
  final double levelDb;

  /// Maximum tuning difference in cents (either way).
  final double tuneCents;

  /// Keep each track's earliest note exactly in place.
  final bool keepFirstNote;

  /// Keep note ends in place when the start moves.
  final bool keepNoteEnds;

  /// Whether every maximum is 0.
  bool get isOff => timingMs == 0 && levelDb == 0 && tuneCents == 0;

  /// Copy with some fields replaced.
  Humanize copyWith({
    double? timingMs,
    double? levelDb,
    double? tuneCents,
    bool? keepFirstNote,
    bool? keepNoteEnds,
  }) =>
      Humanize(
        timingMs: timingMs ?? this.timingMs,
        levelDb: levelDb ?? this.levelDb,
        tuneCents: tuneCents ?? this.tuneCents,
        keepFirstNote: keepFirstNote ?? this.keepFirstNote,
        keepNoteEnds: keepNoteEnds ?? this.keepNoteEnds,
      );

  /// A copy with every maximum multiplied by [factor] (≥ 0).
  Humanize scaled(double factor) {
    checkNonNegative(factor, 'factor');
    return copyWith(
        timingMs: timingMs * factor,
        levelDb: levelDb * factor,
        tuneCents: tuneCents * factor);
  }

  /// Throws [ArgumentError] unless every maximum is finite and ≥ 0.
  void validate() {
    checkNonNegative(timingMs, 'timingMs');
    checkNonNegative(levelDb, 'levelDb');
    checkNonNegative(tuneCents, 'tuneCents');
    if (timingMs > 1000) {
      throw ArgumentError.value(timingMs, 'timingMs', 'must be <= 1000');
    }
    if (levelDb > 24) {
      throw ArgumentError.value(levelDb, 'levelDb', 'must be <= 24');
    }
    if (tuneCents > 100) {
      throw ArgumentError.value(tuneCents, 'tuneCents', 'must be <= 100');
    }
  }

  @override
  bool operator ==(Object other) =>
      other is Humanize &&
      other.timingMs == timingMs &&
      other.levelDb == levelDb &&
      other.tuneCents == tuneCents &&
      other.keepFirstNote == keepFirstNote &&
      other.keepNoteEnds == keepNoteEnds;

  @override
  int get hashCode =>
      Object.hash(timingMs, levelDb, tuneCents, keepFirstNote, keepNoteEnds);

  @override
  String toString() => 'Humanize(±$timingMs ms, ±$levelDb dB, ±$tuneCents ct'
      '${keepFirstNote ? ', keepFirstNote' : ''}'
      '${keepNoteEnds ? ', keepNoteEnds' : ''})';
}
