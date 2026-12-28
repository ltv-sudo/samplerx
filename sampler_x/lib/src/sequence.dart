import 'dart:math' as math;

import 'dsp/util.dart';
import 'humanize.dart';
import 'instrument.dart';

/// One note in a [Track]: pitch, velocity, start and length in beats.
///
/// A *beat* is a quarter note; at 120 BPM one beat lasts 0.5 s.
///
/// ```dart
/// const n = NoteEvent(note: 60, startBeat: 0, durationBeats: 1, velocity: 100);
/// ```
class NoteEvent {
  /// Creates a note event. Call [validate] (done by [Track]) to check ranges.
  const NoteEvent({
    required this.note,
    required this.startBeat,
    required this.durationBeats,
    this.velocity = 100,
    this.detuneCents = 0,
    this.gainDb = 0,
    this.humanize,
  });

  /// MIDI note (0…127).
  final int note;

  /// Start position in beats from the beginning of the sequence (≥ 0).
  final double startBeat;

  /// Length in beats (> 0). For one-shot zones this is ignored except that
  /// the note must still be > 0 long.
  final double durationBeats;

  /// Velocity (1…127).
  final int velocity;

  /// Extra pitch offset for this note in cents.
  final double detuneCents;

  /// Extra gain for this note in dB, applied after the zone is chosen (unlike
  /// [velocity], it never switches velocity layers).
  final double gainDb;

  /// Humanize maximums for this note, or `null` to use the track's (or the
  /// render's). Use it to let some notes, such as a bass note, vary less.
  /// Only the three maximums are read here; `keepFirstNote` and
  /// `keepNoteEnds` come from the track or render setting.
  final Humanize? humanize;

  /// End position in beats.
  double get endBeat => startBeat + durationBeats;

  /// Throws [ArgumentError]/[RangeError] for out-of-range values.
  void validate() {
    checkMidiNote(note, 'note');
    checkVelocity(velocity, 'velocity');
    checkNonNegative(startBeat, 'startBeat');
    if (!(durationBeats > 0) || !durationBeats.isFinite) {
      throw ArgumentError.value(durationBeats, 'durationBeats', 'must be > 0');
    }
    if (!detuneCents.isFinite) {
      throw ArgumentError.value(detuneCents, 'detuneCents');
    }
    checkDb(gainDb, 'gainDb');
    humanize?.validate();
  }

  /// Copy with some fields replaced.
  NoteEvent copyWith(
          {int? note,
          double? startBeat,
          double? durationBeats,
          int? velocity,
          double? detuneCents,
          double? gainDb,
          Humanize? humanize,
          bool clearHumanize = false}) =>
      NoteEvent(
        note: note ?? this.note,
        startBeat: startBeat ?? this.startBeat,
        durationBeats: durationBeats ?? this.durationBeats,
        velocity: velocity ?? this.velocity,
        detuneCents: detuneCents ?? this.detuneCents,
        gainDb: gainDb ?? this.gainDb,
        humanize: clearHumanize ? null : (humanize ?? this.humanize),
      );

  /// Copy moved by [beats] (may be negative as long as the result is ≥ 0).
  NoteEvent shifted(double beats) => copyWith(startBeat: startBeat + beats);

  @override
  String toString() =>
      'NoteEvent(${NoteNames.name(note)}, beat $startBeat, len $durationBeats, vel $velocity)';
}

/// A list of [NoteEvent]s played by one [Instrument], with mixer settings.
///
/// Polyphony limits and choke groups apply per track. Round-robin history
/// is kept per zone (see `RoundRobinMemory`), across tracks.
class Track {
  /// Creates a track and validates every event.
  Track({
    required this.instrument,
    List<NoteEvent> events = const [],
    String? name,
    this.gainDb = 0,
    this.pan = 0,
    this.muted = false,
    this.humanize,
  })  : events = List.unmodifiable(events),
        name = name ?? instrument.name {
    for (final e in events) {
      e.validate();
    }
    humanize?.validate();
    checkDb(gainDb, 'gainDb');
    checkPan(pan, 'pan');
  }

  /// The instrument that plays the events.
  final Instrument instrument;

  /// Events (any order; may overlap).
  final List<NoteEvent> events;

  /// Display name (defaults to the instrument name).
  final String name;

  /// Track gain in dB.
  final double gainDb;

  /// Track pan (−1…+1), added to instrument and zone pan.
  final double pan;

  /// Muted tracks are not rendered.
  final bool muted;

  /// Humanize settings for this track, or `null` to use
  /// `RenderOptions.humanize`. [NoteEvent.humanize] overrides the maximums
  /// per note.
  final Humanize? humanize;

  /// End of the last event in beats (0 if empty).
  double get endBeat => events.fold(0.0, (m, e) => math.max(m, e.endBeat));

  /// Copy with some fields replaced.
  Track copyWith({
    Instrument? instrument,
    List<NoteEvent>? events,
    String? name,
    double? gainDb,
    double? pan,
    bool? muted,
    Humanize? humanize,
    bool clearHumanize = false,
  }) =>
      Track(
        instrument: instrument ?? this.instrument,
        events: events ?? this.events,
        name: name ?? this.name,
        gainDb: gainDb ?? this.gainDb,
        pan: pan ?? this.pan,
        muted: muted ?? this.muted,
        humanize: clearHumanize ? null : (humanize ?? this.humanize),
      );
}

/// A multi-track arrangement in beats, rendered by `SequenceRenderer`.
///
/// ```dart
/// final song = Sequence(
///   tempoBpm: 96,
///   lengthBeats: 16,                       // 4 bars of 4/4
///   tracks: [
///     Track(instrument: drums, events: StepPattern.parse('x...x...x...x...', note: 36)),
///     Track(instrument: keys, events: [NoteEvent(note: 60, startBeat: 0, durationBeats: 4)]),
///   ],
/// );
/// ```
class Sequence {
  /// Creates a sequence.
  ///
  /// * [tempoBpm]: default tempo (beats per minute); renders may override it.
  /// * [lengthBeats]: musical length (and loop length). If `null`, the end of
  ///   the last note rounded up to a whole bar of [beatsPerBar].
  Sequence({
    required List<Track> tracks,
    this.tempoBpm = 120,
    double? lengthBeats,
    this.beatsPerBar = 4,
  })  : tracks = List.unmodifiable(tracks),
        _lengthBeats = lengthBeats {
    checkTempo(tempoBpm);
    if (lengthBeats != null && !(lengthBeats > 0 && lengthBeats.isFinite)) {
      throw ArgumentError.value(lengthBeats, 'lengthBeats', 'must be > 0');
    }
    if (beatsPerBar < 1) {
      throw ArgumentError.value(beatsPerBar, 'beatsPerBar', 'must be >= 1');
    }
  }

  /// The tracks.
  final List<Track> tracks;

  /// Default tempo in BPM.
  final double tempoBpm;

  /// Beats per bar (used to round the implicit length).
  final int beatsPerBar;

  final double? _lengthBeats;

  /// The `lengthBeats` given to the constructor, or `null` when the length
  /// is derived from the notes (see [lengthBeats]).
  double? get explicitLengthBeats => _lengthBeats;

  /// Musical length in beats (explicit, or derived from the notes).
  double get lengthBeats {
    final l = _lengthBeats;
    if (l != null) return l;
    final end = tracks.fold(0.0, (m, t) => math.max(m, t.endBeat));
    final bars = math.max(1, (end / beatsPerBar - 1e-9).ceil());
    return (bars * beatsPerBar).toDouble();
  }

  /// Converts [beats] to seconds at [tempoBpm] (default: this sequence's).
  double beatsToSeconds(double beats, {double? tempoBpm}) =>
      beats * 60.0 / (tempoBpm ?? this.tempoBpm);

  /// Duration of [lengthBeats] in seconds at [tempoBpm] (default: this
  /// sequence's tempo).
  double durationSeconds({double? tempoBpm}) =>
      beatsToSeconds(lengthBeats, tempoBpm: tempoBpm);

  /// Copy with some fields replaced.
  Sequence copyWith(
          {List<Track>? tracks,
          double? tempoBpm,
          double? lengthBeats,
          int? beatsPerBar}) =>
      Sequence(
        tracks: tracks ?? this.tracks,
        tempoBpm: tempoBpm ?? this.tempoBpm,
        lengthBeats: lengthBeats ?? _lengthBeats,
        beatsPerBar: beatsPerBar ?? this.beatsPerBar,
      );

  /// Throws [ArgumentError] unless [bpm] is within 1…999.
  static void checkTempo(double bpm) {
    if (!(bpm >= 1 && bpm <= 999)) {
      throw ArgumentError.value(bpm, 'tempoBpm', 'must be 1..999 BPM');
    }
  }
}

/// Helpers that generate [NoteEvent] lists from compact text and lists.
abstract final class StepPattern {
  /// Parses a drum-machine step string into events for one [note].
  ///
  /// Characters: `x` = hit (velocity [velocity]), `X` = accent (127),
  /// `o` = ghost note ([ghostVelocity]), `.` or `-` = rest. Spaces and `|`
  /// are ignored (use them to separate beats/bars). Each step lasts
  /// [stepBeats] (default 0.25 = sixteenth notes); each hit lasts
  /// [gateBeats] (default one step).
  ///
  /// `StepPattern.parse('x...x...|x...x...', note: 36)` = kick on every beat
  /// for two bars of 4/4.
  static List<NoteEvent> parse(
    String steps, {
    required int note,
    double stepBeats = 0.25,
    double startBeat = 0,
    double? gateBeats,
    int velocity = 100,
    int ghostVelocity = 45,
  }) {
    final out = <NoteEvent>[];
    var i = 0;
    for (final ch in steps.split('')) {
      if (ch == ' ' || ch == '|' || ch == '\n' || ch == '\t') continue;
      final v = switch (ch) {
        'x' => velocity,
        'X' => 127,
        'o' => ghostVelocity,
        '.' || '-' => 0,
        _ => throw FormatException(
            'Invalid step character "$ch" in "$steps". Use x X o . - | space.'),
      };
      if (v > 0) {
        out.add(NoteEvent(
          note: note,
          startBeat: startBeat + i * stepBeats,
          durationBeats: gateBeats ?? stepBeats,
          velocity: v,
        ));
      }
      i++;
    }
    return out;
  }

  /// Monophonic line: one note per step; `null` = rest.
  ///
  /// `StepPattern.melody([60, 62, null, 64], stepBeats: 0.5)`.
  static List<NoteEvent> melody(
    List<int?> notes, {
    double stepBeats = 1,
    double startBeat = 0,
    double? gateBeats,
    int velocity = 100,
  }) =>
      [
        for (var i = 0; i < notes.length; i++)
          if (notes[i] != null)
            NoteEvent(
              note: notes[i]!,
              startBeat: startBeat + i * stepBeats,
              durationBeats: gateBeats ?? stepBeats,
              velocity: velocity,
            ),
      ];

  /// A chord: all [notes] start together and last [durationBeats].
  static List<NoteEvent> chord(List<int> notes,
          {required double startBeat,
          required double durationBeats,
          int velocity = 100}) =>
      [
        for (final n in notes)
          NoteEvent(
              note: n,
              startBeat: startBeat,
              durationBeats: durationBeats,
              velocity: velocity),
      ];

  /// Repeats [events] [times] times, each copy shifted by [everyBeats].
  static List<NoteEvent> repeat(List<NoteEvent> events,
          {required int times, required double everyBeats}) =>
      [
        for (var k = 0; k < times; k++)
          for (final e in events) e.shifted(k * everyBeats),
      ];
}
