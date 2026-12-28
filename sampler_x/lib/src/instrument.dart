import 'dart:math' as math;

import 'dsp/resampler.dart';
import 'dsp/util.dart';
import 'envelope.dart';
import 'round_robin.dart';
import 'sample.dart';
import 'zone.dart';

/// Maps note velocity (1…127) to an amplitude factor.
///
/// `gain = lerp(1, (v/127)², sensitivity)`:
/// * sensitivity 1.0 (default): velocity 127 → 1.0, 64 → 0.25 (−12 dB).
/// * sensitivity 0.0: every velocity plays at full level.
class VelocityCurve {
  /// Creates a curve. [sensitivity] must be within 0…1.
  const VelocityCurve({this.sensitivity = 1.0});

  /// 0 = velocity ignored, 1 = full quadratic response.
  final double sensitivity;

  /// Linear gain for [velocity].
  double gainFor(int velocity) {
    final v = velocity.clamp(1, 127) / 127.0;
    return 1 + (v * v - 1) * sensitivity;
  }
}

/// A playable instrument: a set of [SampleZone]s plus shared settings.
///
/// Every zone whose note and velocity ranges contain an incoming note sounds
/// (so overlapping zones layer). Instruments are immutable and can be shared
/// by several tracks and renders.
///
/// ```dart
/// final piano = Instrument(
///   name: 'Blocks',
///   zones: KeyMapper.spread({60: [c4], 64: [e4], 67: [g4]}, lowNote: 36, highNote: 96),
///   envelope: const Envelope.adsr(releaseSeconds: 0.4),
/// );
/// ```
class Instrument {
  /// Creates an instrument. Throws [ArgumentError] for invalid settings.
  ///
  /// * [envelope]: used by zones without their own envelope.
  /// * [gainDb], [pan]: instrument-level gain and pan.
  /// * [maxPolyphony]: maximum simultaneous voices; the oldest voice is faded
  ///   out (over the declick time) when exceeded.
  /// * [chokeFadeSeconds]: fade time for voices cut by a choke group.
  /// * [interpolation]: resampling quality for pitch-shifted playback.
  Instrument({
    required this.name,
    required List<SampleZone> zones,
    this.envelope = const Envelope.adsr(),
    this.gainDb = 0,
    this.pan = 0,
    this.maxPolyphony = 64,
    this.velocityCurve = const VelocityCurve(),
    this.chokeFadeSeconds = 0.01,
    this.interpolation = Interpolation.sinc,
  }) : zones = List.unmodifiable(zones) {
    if (zones.isEmpty) {
      throw ArgumentError('An Instrument needs at least one zone.');
    }
    envelope.validate();
    checkDb(gainDb, 'gainDb');
    checkPan(pan, 'pan');
    if (maxPolyphony < 1) {
      throw ArgumentError.value(maxPolyphony, 'maxPolyphony', 'must be >= 1');
    }
    checkNonNegative(chokeFadeSeconds, 'chokeFadeSeconds');
    if (!(velocityCurve.sensitivity >= 0 && velocityCurve.sensitivity <= 1)) {
      throw ArgumentError.value(velocityCurve.sensitivity,
          'velocityCurve.sensitivity', 'must be 0..1');
    }
  }

  /// Display name (also used in error messages and render reports).
  final String name;

  /// The zones.
  final List<SampleZone> zones;

  /// Default envelope.
  final Envelope envelope;

  /// Instrument gain in dB.
  final double gainDb;

  /// Instrument pan (−1…+1).
  final double pan;

  /// Maximum simultaneous voices.
  final int maxPolyphony;

  /// Velocity response.
  final VelocityCurve velocityCurve;

  /// Fade time used when a choke group cuts a voice.
  final double chokeFadeSeconds;

  /// Resampling quality.
  final Interpolation interpolation;

  /// Zones that sound for ([note], [velocity]).
  List<SampleZone> zonesFor(int note, int velocity) => [
        for (final z in zones)
          if (z.matches(note, velocity)) z
      ];

  /// Lowest and highest notes covered by any zone.
  ({int low, int high}) get noteRange {
    var lo = 127, hi = 0;
    for (final z in zones) {
      lo = math.min(lo, z.lowNote);
      hi = math.max(hi, z.highNote);
    }
    return (low: lo, high: hi);
  }

  /// Every MIDI note that at least one zone covers (at any velocity).
  List<int> get playableNotes => [
        for (var n = 0; n < 128; n++)
          if (zones.any((z) => n >= z.lowNote && n <= z.highNote)) n
      ];

  /// Returns a copy with some settings replaced.
  Instrument copyWith({
    String? name,
    List<SampleZone>? zones,
    Envelope? envelope,
    double? gainDb,
    double? pan,
    int? maxPolyphony,
    VelocityCurve? velocityCurve,
    double? chokeFadeSeconds,
    Interpolation? interpolation,
  }) =>
      Instrument(
        name: name ?? this.name,
        zones: zones ?? this.zones,
        envelope: envelope ?? this.envelope,
        gainDb: gainDb ?? this.gainDb,
        pan: pan ?? this.pan,
        maxPolyphony: maxPolyphony ?? this.maxPolyphony,
        velocityCurve: velocityCurve ?? this.velocityCurve,
        chokeFadeSeconds: chokeFadeSeconds ?? this.chokeFadeSeconds,
        interpolation: interpolation ?? this.interpolation,
      );

  @override
  String toString() {
    final r = noteRange;
    return 'Instrument($name, ${zones.length} zones, '
        '${NoteNames.name(r.low)}..${NoteNames.name(r.high)})';
  }
}

/// Builds zone layouts from samples.
abstract final class KeyMapper {
  /// Builds one chromatic zone per root note so that the samples together
  /// cover [lowNote]…[highNote] by pitch-shifting ("multisampling").
  ///
  /// [samplesByRoot] maps a root MIDI note to the sample(s) recorded at that
  /// pitch (several samples = round-robin variations). Each key is assigned
  /// to the nearest root; ties go to the lower root. Keys outside
  /// [lowNote]…[highNote] are not mapped. If [maxShiftSemitones] is set, no
  /// key is mapped further than that from its root (gaps stay silent).
  ///
  /// If [roundRobinKeyPrefix] is set, each zone gets the
  /// [SampleZone.roundRobinKey] `'<prefix>:<root>'` (e.g. `'guitar:64'`).
  ///
  /// The remaining parameters are passed to every [SampleZone].
  static List<SampleZone> spread(
    Map<int, List<Sample>> samplesByRoot, {
    int lowNote = 0,
    int highNote = 127,
    int? maxShiftSemitones,
    int lowVelocity = 1,
    int highVelocity = 127,
    double gainDb = 0,
    Envelope? envelope,
    TriggerMode triggerMode = TriggerMode.gate,
    RoundRobinMode roundRobinMode = RoundRobinMode.cycle,
    String? roundRobinKeyPrefix,
  }) {
    checkMidiNote(lowNote, 'lowNote');
    checkMidiNote(highNote, 'highNote');
    if (samplesByRoot.isEmpty) throw ArgumentError('samplesByRoot is empty.');
    final roots = samplesByRoot.keys.toList()..sort();
    final zones = <SampleZone>[];
    for (var i = 0; i < roots.length; i++) {
      final r = roots[i];
      checkMidiNote(r, 'root');
      var lo = i == 0 ? lowNote : ((roots[i - 1] + r) ~/ 2) + 1;
      var hi = i == roots.length - 1 ? highNote : (r + roots[i + 1]) ~/ 2;
      if (maxShiftSemitones != null) {
        lo = math.max(lo, r - maxShiftSemitones);
        hi = math.min(hi, r + maxShiftSemitones);
      }
      lo = math.max(lo, lowNote);
      hi = math.min(hi, highNote);
      if (lo > hi) continue;
      zones.add(SampleZone(
        samples: samplesByRoot[r]!,
        lowNote: lo,
        highNote: hi,
        rootNote: r,
        lowVelocity: lowVelocity,
        highVelocity: highVelocity,
        gainDb: gainDb,
        envelope: envelope,
        triggerMode: triggerMode,
        roundRobinMode: roundRobinMode,
        name: NoteNames.name(r),
        roundRobinKey:
            roundRobinKeyPrefix == null ? null : '$roundRobinKeyPrefix:$r',
      ));
    }
    return zones;
  }

  /// Builds one fixed-pitch, one-shot zone per note: a drum kit.
  ///
  /// [samplesByNote] maps a MIDI note (e.g. General MIDI 36 = kick) to its
  /// round-robin hits. [chokeGroups] optionally maps notes to choke group
  /// ids (e.g. `{42: 1, 46: 1}` lets a closed hi-hat cut an open one).
  /// [names] optionally names the zones. If [roundRobinKeyPrefix] is set,
  /// each zone gets the [SampleZone.roundRobinKey] `'<prefix>:<note>'`.
  static List<SampleZone> drumKit(
    Map<int, List<Sample>> samplesByNote, {
    Map<int, int> chokeGroups = const {},
    Map<int, String> names = const {},
    RoundRobinMode roundRobinMode = RoundRobinMode.randomNoRepeat,
    Envelope? envelope,
    Map<int, double> gainDb = const {},
    Map<int, double> pan = const {},
    String? roundRobinKeyPrefix,
  }) {
    return [
      for (final e in samplesByNote.entries)
        SampleZone(
          samples: e.value,
          lowNote: e.key,
          highNote: e.key,
          rootNote: e.key,
          pitchTracking: 0,
          triggerMode: TriggerMode.oneShot,
          roundRobinMode: roundRobinMode,
          chokeGroup: chokeGroups[e.key],
          envelope: envelope,
          gainDb: gainDb[e.key] ?? 0,
          pan: pan[e.key] ?? 0,
          name: names[e.key],
          roundRobinKey: roundRobinKeyPrefix == null
              ? null
              : '$roundRobinKeyPrefix:${e.key}',
        ),
    ];
  }
}

/// General MIDI percussion note numbers (channel 10) for drum kits.
abstract final class GmDrums {
  /// Bass drum 1 (36).
  static const int kick = 36;

  /// Side stick (37).
  static const int sideStick = 37;

  /// Acoustic snare (38).
  static const int snare = 38;

  /// Electric snare (40).
  static const int snare2 = 40;

  /// Low floor tom (41).
  static const int lowFloorTom = 41;

  /// Closed hi-hat (42).
  static const int closedHiHat = 42;

  /// High floor tom (43).
  static const int highFloorTom = 43;

  /// Pedal hi-hat (44).
  static const int pedalHiHat = 44;

  /// Low tom (45).
  static const int lowTom = 45;

  /// Open hi-hat (46).
  static const int openHiHat = 46;

  /// Low-mid tom (47).
  static const int lowMidTom = 47;

  /// High-mid tom (48).
  static const int highMidTom = 48;

  /// Crash cymbal 1 (49).
  static const int crash = 49;

  /// High tom (50).
  static const int highTom = 50;

  /// Ride cymbal 1 (51).
  static const int ride = 51;

  /// Crash cymbal 2 (57).
  static const int crash2 = 57;
}

/// Picks round-robin variations with state that lives only as long as this
/// object (internal; renders use `RoundRobinMemory`).
final class RoundRobinState {
  /// Creates state using [random] for random modes.
  RoundRobinState(math.Random random)
      : _picker = RoundRobinPicker(
            RoundRobinMemory(maxEntries: 1 << 30), random, null);

  final RoundRobinPicker _picker;

  /// Next sample of [zone].
  Sample pick(SampleZone zone) => zone.samples[_picker.pick(zone)];
}
