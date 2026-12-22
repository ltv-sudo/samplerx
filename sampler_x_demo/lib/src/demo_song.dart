import 'package:sampler_x/sampler_x.dart';

import 'library.dart';

/// An 8-bar arrangement using both instruments on three tracks.
Sequence buildDemoSong({
  required Instrument drums,
  required Instrument marimba,
  double tempoBpm = 100,
  bool drumsOn = true,
  bool arpOn = true,
  bool bassOn = true,
}) {
  const bar = 4.0;
  final groove = [
    ...StepPattern.parse('x.....x...x.....', note: GmDrums.kick),
    ...StepPattern.parse('....x..o....x..o', note: GmDrums.snare, ghostVelocity: ghostMaxVelocity - 10),
    ...StepPattern.parse('x.x.x.x.x.x.x...', note: GmDrums.closedHiHat, velocity: 90),
    ...StepPattern.parse('..............x.', note: GmDrums.openHiHat, velocity: 90),
  ];
  final fill = [
    ...StepPattern.parse('x.......x.......', note: GmDrums.kick),
    ...StepPattern.parse('....x...........', note: GmDrums.snare),
    ...StepPattern.parse('........xx......', note: GmDrums.highTom),
    ...StepPattern.parse('..........xx....', note: GmDrums.lowMidTom),
    ...StepPattern.parse('............xxxx', note: GmDrums.highFloorTom),
  ];
  final drumEvents = <NoteEvent>[
    for (var b = 0; b < 8; b++) ...(b == 3 || b == 7 ? fill : groove).map((e) => e.shifted(b * bar)),
    const NoteEvent(note: GmDrums.crash, startBeat: 0, durationBeats: 1, velocity: 115),
    const NoteEvent(note: GmDrums.crash, startBeat: 16, durationBeats: 1, velocity: 115),
    ...StepPattern.parse('x.x.x.x.x.x.x.x.', note: GmDrums.ride, velocity: 80, startBeat: 16),
  ];

  // I - vi - IV - V in C, as eighth-note arpeggios.
  const chords = [
    [60, 64, 67, 72],
    [57, 60, 64, 69],
    [53, 57, 60, 65],
    [55, 59, 62, 67],
  ];
  final arp = <NoteEvent>[
    for (var b = 0; b < 8; b++)
      ...StepPattern.melody(
        [for (final i in [0, 1, 2, 3, 2, 1, 2, 3]) chords[b % 4][i]],
        stepBeats: 0.5,
        startBeat: b * bar,
        gateBeats: 0.45,
        velocity: 85,
      ),
  ];
  final bass = <NoteEvent>[
    for (var b = 0; b < 8; b++) ...[
      NoteEvent(note: chords[b % 4][0] - 12, startBeat: b * bar, durationBeats: 1.5, velocity: 110),
      NoteEvent(note: chords[b % 4][0] - 5, startBeat: b * bar + 2.5, durationBeats: 1, velocity: 90),
    ],
  ];

  return Sequence(
    tempoBpm: tempoBpm,
    lengthBeats: 8 * bar,
    tracks: [
      Track(instrument: drums, name: 'Drums', events: drumEvents, muted: !drumsOn),
      Track(instrument: marimba, name: 'Arp', events: arp, gainDb: -4, pan: 0.2, muted: !arpOn),
      Track(instrument: marimba, name: 'Bass', events: bass, gainDb: -1, pan: -0.15, muted: !bassOn),
    ],
  );
}
