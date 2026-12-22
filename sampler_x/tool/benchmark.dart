// Dev tool: renders a 16-bar drums + marimba sequence from the example
// app's CC0 samples and reports timing.
// Usage: dart run tool/benchmark.dart [samplesDir] [outDir]
// (samplesDir defaults to ../sampler_x_demo/assets/samples)
import 'dart:io';

import 'package:sampler_x/sampler_x.dart';

List<Sample> load(String dir, List<String> names) => [
      for (final n in names)
        Sample(AudioDecoder.decode(File('$dir/$n').readAsBytesSync()), name: n),
    ];

void main(List<String> args) {
  final root = args.isEmpty ? '../sampler_x_demo/assets/samples' : args.first;
  final sw = Stopwatch()..start();
  final d = '$root/drums';
  final drums = Instrument(
    name: 'Drums',
    envelope: Envelope.none,
    zones: KeyMapper.drumKit({
      GmDrums.kick: load(d, ['KD1.mp3', 'KD2.mp3', 'KD3.mp3', 'KD4.mp3']),
      GmDrums.snare: load(d, ['SD1.mp3', 'SD2.mp3', 'SD3.mp3', 'SD4.mp3']),
      GmDrums.closedHiHat:
          load(d, ['HHC1.mp3', 'HHC2.mp3', 'HHC3.mp3', 'HHC4.mp3']),
      GmDrums.openHiHat: load(d, ['HHO1.mp3', 'HHO2.mp3']),
      GmDrums.crash: load(d, ['CC1.mp3', 'CC2.mp3']),
      GmDrums.ride: load(d, ['RC1.mp3', 'RC2.mp3']),
    }, chokeGroups: {
      GmDrums.closedHiHat: 1,
      GmDrums.openHiHat: 1
    }),
  );
  // The marimba's loud layer; its file names are an octave low (C3 = 60).
  final p = '$root/marimba';
  final byRoot = <int, List<Sample>>{
    for (final n in [
      'F1',
      'C2',
      'G2',
      'B2',
      'F3',
      'C4',
      'G4',
      'B4',
      'F5',
      'C6'
    ])
      NoteNames.parse(n) + 12: [
        Sample(AudioDecoder.decode(File('$p/${n}_loud.mp3').readAsBytesSync()),
            name: n, rootNote: NoteNames.parse(n) + 12),
      ],
  };
  final keys = Instrument(
      name: 'Marimba',
      zones: KeyMapper.spread(byRoot, lowNote: 36, highNote: 96),
      envelope: const Envelope.adsr(releaseSeconds: 0.8));
  print('load: ${sw.elapsedMilliseconds} ms');

  final bar = [
    ...StepPattern.parse('x.......x.x.....', note: GmDrums.kick),
    ...StepPattern.parse('....x.......x...', note: GmDrums.snare),
    ...StepPattern.parse('x.x.x.x.x.x.x.o.', note: GmDrums.closedHiHat),
    ...StepPattern.parse('..............x.', note: GmDrums.openHiHat),
  ];
  final chords = [
    [48, 55, 64],
    [45, 52, 60],
    [41, 48, 57],
    [43, 50, 59],
  ];
  final keyEvents = <NoteEvent>[
    for (var b = 0; b < 16; b++)
      ...StepPattern.chord([for (final n in chords[b % 4]) n + 12],
          startBeat: b * 4.0, durationBeats: 3.5, velocity: 90),
    for (var b = 0; b < 16; b++)
      ...StepPattern.melody([72, 76, 79, 76, 74, 72, null, 67],
          stepBeats: 0.5, startBeat: b * 4.0, velocity: 70),
  ];
  final seq = Sequence(tempoBpm: 120, lengthBeats: 64, tracks: [
    Track(instrument: drums, events: [
      ...StepPattern.repeat(bar, times: 16, everyBeats: 4),
      const NoteEvent(note: GmDrums.crash, startBeat: 0, durationBeats: 1),
    ]),
    Track(instrument: keys, events: keyEvents, gainDb: -2),
  ]);
  const renderer = SequenceRenderer();
  for (final q in Interpolation.values) {
    sw.reset();
    final r = renderer.render(
        seq.copyWith(tracks: [
          seq.tracks[0],
          seq.tracks[1].copyWith(instrument: keys.copyWith(interpolation: q))
        ]),
        const RenderOptions(
            mode: RenderMode.loop,
            normalizeMode: NormalizationMode.peak,
            normalizeTargetDb: -1));
    print(
        '${q.name}: render ${r.durationSeconds.toStringAsFixed(1)} s audio, ${r.voiceCount} voices in ${sw.elapsedMilliseconds} ms');
    if (args.length > 1 && q == Interpolation.sinc) {
      File('${args[1]}/benchmark_loop.wav').writeAsBytesSync(r.toWav());
    }
  }
}
