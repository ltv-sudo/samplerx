import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:sampler_x/sampler_x.dart';

/// One drum sound of the kit: which file prefix maps to which MIDI note.
class DrumSound {
  const DrumSound(this.label, this.prefix, this.note, {this.velocity = 110});
  final String label;
  final String prefix;
  final int note;
  final int velocity;
}

/// The kit layout used by the app. File prefixes come from
/// assets/samples/drums (see assets/samples/README.md).
const drumSounds = <DrumSound>[
  DrumSound('Kick', 'KD', GmDrums.kick),
  DrumSound('Snare', 'SD', GmDrums.snare),
  DrumSound('Ghost', 'SNR_G', GmDrums.snare, velocity: 30), // velocity layer
  DrumSound('Hat closed', 'HHC', GmDrums.closedHiHat),
  DrumSound('Hat open', 'HHO', GmDrums.openHiHat),
  DrumSound('Tom high', 'TH', GmDrums.highTom),
  DrumSound('Tom mid', 'TM', GmDrums.lowMidTom),
  DrumSound('Tom floor', 'TF', GmDrums.highFloorTom),
  DrumSound('Crash', 'CC', GmDrums.crash),
  DrumSound('Ride', 'RC', GmDrums.ride),
];

/// Velocity split between ghost notes and normal snare hits.
const ghostMaxVelocity = 40;

/// The mid tom has no recordings of its own: it is the high tom tuned down
/// by this many cents (a [Sample.tuneCents] showcase).
const midTomTuneCents = -400.0;

/// Marimba velocity layers: file suffix -> highest velocity it plays.
const marimbaLayers = <String, int>{'soft': 48, 'med': 96, 'loud': 127};

/// Lowest and highest key the marimba is spread over (C2..C7).
const marimbaLowNote = 36;
const marimbaHighNote = 96;

/// Decoded samples from the asset folders, plus instrument builders.
class SampleLibrary {
  SampleLibrary._(this.drumGroups, this.marimba, this.allFiles, this.loadMillis);

  /// Drum samples grouped by file prefix (e.g. 'KD' -> KD1..KD4).
  final Map<String, List<Sample>> drumGroups;

  /// Marimba samples: velocity layer ('soft', 'med', 'loud') -> root MIDI
  /// note -> sample (one per root and layer).
  final Map<String, Map<int, Sample>> marimba;

  /// Every decoded file, unprocessed: asset path -> buffer.
  final Map<String, AudioBuffer> allFiles;

  /// Time spent loading and processing.
  final int loadMillis;

  static final _drumName = RegExp(r'^([A-Z_]+?)(\d+)\.mp3$');
  static final _marimbaName = RegExp(r'^([A-G]s?\d)_(soft|med|loud)\.mp3$');

  /// The source library names notes one octave low (its "C3" is middle C,
  /// MIDI 60), so its names are shifted up an octave.
  static const marimbaOctaveShift = 12;

  /// Cuts what precedes the attack of every sample.
  static const onsetPrep = SamplePrep(onset: OnsetTrim());

  /// Measures each marimba sample's pitch and sets its tuneCents to match.
  /// The cap keeps a doubtful measurement from detuning a good sample.
  static const tuningPrep = SamplePrep(tuning: TuningCorrection(maxCents: 20));

  /// Loads every MP3 under assets/samples/, reporting progress 0..1.
  static Future<SampleLibrary> load({void Function(double progress, String file)? onProgress}) async {
    final sw = Stopwatch()..start();
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final paths = manifest
        .listAssets()
        .where((p) => p.startsWith('assets/samples/') && p.endsWith('.mp3'))
        .toList()
      ..sort();
    final all = <String, AudioBuffer>{};
    final drumBuffers = <String, List<(String, AudioBuffer)>>{};
    final marimbaBuffers = <String, Map<int, (String, AudioBuffer)>>{};
    for (var i = 0; i < paths.length; i++) {
      final path = paths[i];
      final name = path.split('/').last;
      onProgress?.call(i / paths.length, name);
      final bytes = (await rootBundle.load(path)).buffer.asUint8List();
      final buffer = AudioDecoder.decode(bytes); // MP3 or WAV
      all[path] = buffer;
      final trimmed = onsetPrep.apply(buffer);
      if (path.contains('/drums/')) {
        final m = _drumName.firstMatch(name);
        if (m != null) drumBuffers.putIfAbsent(m.group(1)!, () => []).add((name, trimmed));
      } else if (path.contains('/marimba/')) {
        final m = _marimbaName.firstMatch(name);
        if (m != null) {
          final root = NoteNames.parse(m.group(1)!) + marimbaOctaveShift;
          marimbaBuffers.putIfAbsent(m.group(2)!, () => {})[root] = (name, trimmed);
        }
      }
      // Yield so the progress indicator can repaint.
      await Future<void>.delayed(Duration.zero);
    }

    // Lift each drum group with one shared gain, so round robins keep their
    // natural differences; the snare and its ghost notes share one gain so
    // the ghosts stay quieter.
    final drums = <String, List<Sample>>{};
    for (final group in [
      ['KD'], ['SD', 'SNR_G'], ['HHC', 'HHO'], ['TH', 'TF'], ['CC'], ['RC'], //
    ]) {
      final members = [for (final g in group) ...?drumBuffers[g]];
      if (members.isEmpty) continue;
      final gain = _liftGainDb([for (final m in members) m.$2]);
      for (final g in group) {
        drums[g] = [
          for (final (name, b) in (drumBuffers[g] ?? const <(String, AudioBuffer)>[])..sort((a, b) => a.$1.compareTo(b.$1)))
            Sample(AudioProcessor.applyGain(b, gain), name: name, id: name),
        ];
      }
    }
    final th = drums['TH'];
    if (th != null) drums['TM'] = [for (final s in th) s.copyWith(tuneCents: midTomTuneCents)];

    // One gain for the whole marimba keeps the velocity layers apart; then
    // each sample's tuning is measured and corrected.
    final allMarimba = [for (final l in marimbaBuffers.values) for (final e in l.values) e.$2];
    final marimbaGain = allMarimba.isEmpty ? 0.0 : _liftGainDb(allMarimba);
    final marimba = {
      for (final layer in marimbaBuffers.entries)
        layer.key: {
          for (final e in layer.value.entries)
            e.key: tuningPrep.toSample(AudioProcessor.applyGain(e.value.$2, marimbaGain),
                name: e.value.$1, rootNote: e.key),
        },
    };
    onProgress?.call(1, '');
    return SampleLibrary._(drums, marimba, all, sw.elapsedMilliseconds);
  }

  /// The gain that brings the loudest peak of [buffers] to −3 dBFS; the
  /// same gain for all keeps their relative levels.
  static double _liftGainDb(List<AudioBuffer> buffers) =>
      -3 - buffers.map(LoudnessMeter.peakDb).reduce(math.max);

  /// Drum kit: round robins, ghost-note velocity layer, hi-hat choke.
  Instrument buildDrums({RoundRobinMode mode = RoundRobinMode.randomNoRepeat}) {
    SampleZone zone(String prefix, int note, {int lowVel = 1, int highVel = 127, int? choke, double pan = 0}) =>
        SampleZone(
          samples: drumGroups[prefix]!,
          lowNote: note,
          highNote: note,
          lowVelocity: lowVel,
          highVelocity: highVel,
          rootNote: note,
          pitchTracking: 0,
          triggerMode: TriggerMode.oneShot,
          roundRobinMode: mode,
          chokeGroup: choke,
          pan: pan,
          name: prefix,
          // Stable keys let a RoundRobinMemory follow the kit across renders,
          // even when the kit is rebuilt.
          roundRobinKey: 'drums:$prefix',
        );
    return Instrument(
      name: 'Drums',
      envelope: Envelope.none,
      velocityCurve: const VelocityCurve(sensitivity: 0.6),
      zones: [
        zone('KD', GmDrums.kick),
        zone('SD', GmDrums.snare, lowVel: ghostMaxVelocity + 1),
        zone('SNR_G', GmDrums.snare, highVel: ghostMaxVelocity),
        zone('HHC', GmDrums.closedHiHat, choke: 1, pan: 0.25),
        zone('HHO', GmDrums.openHiHat, choke: 1, pan: 0.25),
        zone('TH', GmDrums.highTom, pan: 0.2),
        zone('TM', GmDrums.lowMidTom, pan: -0.1),
        zone('TF', GmDrums.highFloorTom, pan: -0.3),
        zone('CC', GmDrums.crash, pan: -0.2),
        zone('RC', GmDrums.ride, pan: 0.3),
      ],
    );
  }

  /// Marimba: 10 recorded roots × 3 velocity layers, pitch-shifted to cover
  /// [low]..[high] (default C2..C7). [loopFor] may add a sustain loop per
  /// sample; a loop that does not fit inside a sample is left out.
  Instrument buildMarimba({
    Envelope envelope = const Envelope.adsr(releaseSeconds: 0.8),
    int low = marimbaLowNote,
    int high = marimbaHighNote,
    Interpolation interpolation = Interpolation.sinc,
    SampleLoop? Function(Sample sample)? loopFor,
  }) {
    Sample withLoop(Sample s) {
      final loop = loopFor?.call(s);
      final fits = loop != null && loop.endFrame <= s.buffer.frameCount;
      return fits ? s.copyWith(loop: loop) : s.copyWith(clearLoop: true);
    }

    var lowVelocity = 1;
    final zones = <SampleZone>[];
    for (final layer in marimbaLayers.entries) {
      final byRoot = marimba[layer.key];
      if (byRoot == null || byRoot.isEmpty) continue;
      zones.addAll(KeyMapper.spread(
        {for (final e in byRoot.entries) e.key: [withLoop(e.value)]},
        lowNote: low,
        highNote: high,
        lowVelocity: lowVelocity,
        highVelocity: layer.value,
      ));
      lowVelocity = layer.value + 1;
    }
    return Instrument(
      name: 'Marimba',
      zones: zones,
      envelope: envelope,
      interpolation: interpolation,
      // The layers already carry the dynamics; keep the curve gentle.
      velocityCurve: const VelocityCurve(sensitivity: 0.4),
    );
  }
}
