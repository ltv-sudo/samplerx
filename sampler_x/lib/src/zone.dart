import 'dsp/util.dart';
import 'envelope.dart';
import 'sample.dart';

/// How a zone picks among its round-robin variations.
enum RoundRobinMode {
  /// Variations in order: 1, 2, 3, 1, 2, 3, …
  cycle,

  /// Uniformly random (seeded by `RenderOptions.seed`, so reproducible).
  random,

  /// Random, but never the same variation twice in a row (when > 1).
  randomNoRepeat,
}

/// Whether note-off ends a note.
enum TriggerMode {
  /// Note-off starts the envelope release (keyboards, pads, sustained tones).
  gate,

  /// Note-off is ignored; the sample plays to its end (or until an ADR decay
  /// finishes). Typical for drums. Zones whose samples loop are treated as
  /// [gate], since a looping one-shot would never end.
  oneShot,
}

/// Maps a range of MIDI notes and velocities to one or more samples.
///
/// When several [samples] are given they are **round-robin variations** of
/// the same sound: each new note in the zone plays the next variation
/// according to [roundRobinMode]. Variations may have different lengths.
///
/// The pitch played for MIDI note *n* is shifted by
/// `(n − root) · pitchTracking` semitones, where root is [rootNote] if set,
/// else each sample's own [Sample.rootNote].
///
/// ```dart
/// // A snare on note 38 with 6 round-robin hits:
/// final snare = SampleZone(samples: snareHits, lowNote: 38, highNote: 38,
///     pitchTracking: 0, triggerMode: TriggerMode.oneShot,
///     roundRobinMode: RoundRobinMode.randomNoRepeat);
/// ```
class SampleZone {
  /// Creates a zone. Throws [ArgumentError]/[RangeError] for invalid values.
  ///
  /// * [lowNote]…[highNote], [lowVelocity]…[highVelocity]: inclusive ranges.
  /// * [pitchTracking]: 1.0 = chromatic, 0.0 = same pitch on every key.
  /// * [gainDb], [pan]: zone gain and pan (pan adds to instrument/track pan).
  /// * [envelope]: overrides the instrument envelope for this zone.
  /// * [chokeGroup]: a note in this zone fades out sounding voices of the
  ///   same instrument whose zone has the same choke group.
  /// * [roundRobinKey]: a stable name under which a `RoundRobinMemory`
  ///   remembers this zone's last variation, so "no repeat" and "cycle"
  ///   carry over between renders even when the zone object is rebuilt.
  ///   Zones that share a key share their round-robin history. `null` =
  ///   remembered by object identity (lost when the zone is rebuilt).
  SampleZone({
    required List<Sample> samples,
    this.lowNote = 0,
    this.highNote = 127,
    this.lowVelocity = 1,
    this.highVelocity = 127,
    this.rootNote,
    this.pitchTracking = 1.0,
    this.gainDb = 0,
    this.pan = 0,
    this.envelope,
    this.triggerMode = TriggerMode.gate,
    this.roundRobinMode = RoundRobinMode.cycle,
    this.chokeGroup,
    this.name,
    this.roundRobinKey,
  }) : samples = List.unmodifiable(samples) {
    if (samples.isEmpty) {
      throw ArgumentError('A SampleZone needs at least one sample.');
    }
    checkMidiNote(lowNote, 'lowNote');
    checkMidiNote(highNote, 'highNote');
    if (lowNote > highNote) {
      throw ArgumentError('lowNote ($lowNote) > highNote ($highNote).');
    }
    checkVelocity(lowVelocity, 'lowVelocity');
    checkVelocity(highVelocity, 'highVelocity');
    if (lowVelocity > highVelocity) {
      throw ArgumentError(
          'lowVelocity ($lowVelocity) > highVelocity ($highVelocity).');
    }
    if (rootNote != null) checkMidiNote(rootNote!, 'rootNote');
    if (!pitchTracking.isFinite) {
      throw ArgumentError.value(pitchTracking, 'pitchTracking');
    }
    checkDb(gainDb, 'gainDb');
    checkPan(pan, 'pan');
    envelope?.validate();
  }

  /// Round-robin variations (at least one).
  final List<Sample> samples;

  /// Lowest MIDI note (inclusive).
  final int lowNote;

  /// Highest MIDI note (inclusive).
  final int highNote;

  /// Lowest velocity (inclusive).
  final int lowVelocity;

  /// Highest velocity (inclusive).
  final int highVelocity;

  /// Root note override for all samples of the zone, or `null`.
  final int? rootNote;

  /// Semitones of pitch change per MIDI note (1 = chromatic).
  final double pitchTracking;

  /// Zone gain in dB.
  final double gainDb;

  /// Zone pan (−1…+1).
  final double pan;

  /// Envelope override, or `null` to use the instrument's.
  final Envelope? envelope;

  /// Note-off handling.
  final TriggerMode triggerMode;

  /// Round-robin selection.
  final RoundRobinMode roundRobinMode;

  /// Choke group id, or `null`.
  final int? chokeGroup;

  /// Optional display name.
  final String? name;

  /// Stable round-robin key, or `null` (see the constructor).
  final String? roundRobinKey;

  /// Whether ([note], [velocity]) falls into this zone.
  bool matches(int note, int velocity) =>
      note >= lowNote &&
      note <= highNote &&
      velocity >= lowVelocity &&
      velocity <= highVelocity;

  /// Semitone shift applied to [sample] when playing [note].
  double semitoneShift(Sample sample, int note) =>
      (note - (rootNote ?? sample.rootNote)) * pitchTracking +
      sample.tuneCents / 100.0;

  @override
  String toString() =>
      'SampleZone(${name ?? ''} ${NoteNames.name(lowNote)}..${NoteNames.name(highNote)}, '
      'vel $lowVelocity..$highVelocity, ${samples.length} sample(s))';
}
