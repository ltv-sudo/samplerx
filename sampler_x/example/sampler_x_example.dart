// A complete, self-contained tour of sampler_x using synthesized samples
// (no files needed). Run with: dart run example/sampler_x_example.dart
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';

/// Synthesizes a decaying tone (stand-in for a recorded sample).
AudioBuffer tone(double hz, {double seconds = 2, int sampleRate = 44100}) {
  final n = (seconds * sampleRate).round();
  final data = Float32List(n);
  for (var i = 0; i < n; i++) {
    final t = i / sampleRate;
    data[i] = 0.6 * math.exp(-1.5 * t) * math.sin(2 * math.pi * hz * t);
  }
  return AudioBuffer.mono(data, sampleRate: sampleRate);
}

/// Synthesizes a noise burst "drum hit".
AudioBuffer hit({double decay = 30, int seed = 1}) {
  final rnd = math.Random(seed);
  const sr = 44100;
  final data = Float32List(sr ~/ 2);
  for (var i = 0; i < data.length; i++) {
    data[i] = (rnd.nextDouble() * 2 - 1) * math.exp(-decay * i / sr);
  }
  return AudioBuffer.mono(data, sampleRate: sr);
}

void main() {
  // 1. Prepare samples: fades + loudness normalization.
  Sample prep(AudioBuffer b, {required int root}) {
    var x = AudioProcessor.fadeIn(b, 0.002);
    x = AudioProcessor.fadeOut(x, 0.05);
    x = AudioProcessor.normalize(x,
        mode: NormalizationMode.lufs, targetDb: -18, peakCeilingDb: -1);
    return Sample(x, rootNote: root);
  }

  // 2. A pitched instrument from three roots, pitch-shifted over C2..C6.
  final keys = Instrument(
    name: 'Keys',
    zones: KeyMapper.spread({
      NoteNames.parse('C3'): [prep(tone(130.81), root: 48)],
      NoteNames.parse('C4'): [prep(tone(261.63), root: 60)],
      NoteNames.parse('C5'): [prep(tone(523.25), root: 72)],
    }, lowNote: 36, highNote: 84),
    envelope: const Envelope.adsr(attackSeconds: 0.005, releaseSeconds: 0.3),
  );

  // 3. A drum kit with round robins and a hi-hat choke group.
  final drums = Instrument(
    name: 'Drums',
    envelope: Envelope.none,
    zones: KeyMapper.drumKit({
      GmDrums.kick: [
        Sample(hit(decay: 12, seed: 1)),
        Sample(hit(decay: 12, seed: 2))
      ],
      GmDrums.snare: [
        Sample(hit(decay: 20, seed: 3)),
        Sample(hit(decay: 20, seed: 4))
      ],
      GmDrums.closedHiHat: [Sample(hit(decay: 80, seed: 5))],
      GmDrums.openHiHat: [Sample(hit(decay: 8, seed: 6))],
    }, chokeGroups: {
      GmDrums.closedHiHat: 1,
      GmDrums.openHiHat: 1
    }),
  );

  // 4. A two-bar sequence with both instruments.
  final sequence = Sequence(
    tempoBpm: 110,
    lengthBeats: 8,
    tracks: [
      Track(instrument: drums, events: [
        ...StepPattern.parse('x...o...x.x.....|x...o...x.....x.',
            note: GmDrums.kick),
        ...StepPattern.parse('....x.......x...|....x.......x..o',
            note: GmDrums.snare),
        ...StepPattern.parse('x.x.x.x.x.x.x...|x.x.x.x.x.x.x...',
            note: GmDrums.closedHiHat),
        ...StepPattern.parse('..............x.|..............x.',
            note: GmDrums.openHiHat),
      ]),
      Track(instrument: keys, gainDb: -3, events: [
        ...StepPattern.chord([48, 55, 64], startBeat: 0, durationBeats: 3.5),
        ...StepPattern.chord([45, 52, 60], startBeat: 4, durationBeats: 3.5),
        ...StepPattern.melody([72, 74, 76, 79, 76, 74, 72, null],
            stepBeats: 1, velocity: 80),
      ]),
    ],
  );

  // 5. Render a seamless loop at a different tempo, normalized to -14 LUFS.
  const renderer = SequenceRenderer();
  final result = renderer.render(
    sequence,
    const RenderOptions(
      tempoBpm: 96,
      mode: RenderMode.loop,
      normalizeMode: NormalizationMode.lufs,
      normalizeTargetDb: -14,
      peakCeilingDb: -1,
    ),
  );

  // 6. Get bytes for just_audio / audioplayers / saving.
  final wav = result.toWav();
  print(
      'Rendered ${result.durationSeconds.toStringAsFixed(2)} s at ${result.tempoBpm} BPM, '
      '${result.voiceCount} voices, peak ${result.peakDb.toStringAsFixed(1)} dBFS, '
      '${LoudnessMeter.integratedLufs(result.buffer).toStringAsFixed(1)} LUFS, '
      'WAV ${wav.length} bytes, loop ${result.loopStartFrame}..${result.loopEndFrame}.');

  // 7. Save the song as JSON and load it back. These samples have no names,
  // so the audio is embedded; named samples can be saved by reference and
  // resolved on load with `resolveAudio: (ref) => buffers[ref]!`.
  final text = SamplerJson.encode(
      SamplerJson.sequenceToJson(sequence, embedAudio: true));
  final loaded = SamplerJson.sequenceFromJson(SamplerJson.decode(text));
  // Only the notes, for instruments the app builds in code:
  final notes = SamplerJson.encode(
      SamplerJson.sequenceToJson(sequence, includeInstruments: false));
  final again = SamplerJson.sequenceFromJson(SamplerJson.decode(notes),
      instruments: {'Drums': drums, 'Keys': keys});
  print('JSON: ${text.length} bytes with audio, ${notes.length} bytes of '
      'notes; ${loaded.tracks.length} + ${again.tracks.length} tracks loaded.');

  // 8. A new take on every render: a strummed chord with three variations
  // per string whose round robins never repeat from one take to the next,
  // subtle humanizing, and a plan edited before rendering.
  final guitar = Instrument(
    name: 'Guitar',
    zones: KeyMapper.spread({
      for (final root in [40, 52, 64])
        root: [
          for (var v = 0; v < 3; v++)
            Sample(tone(midiNoteToFrequency(root) * (1 + v * 0.002)),
                rootNote: root, id: 'gtr-$root-$v')
        ],
    },
        roundRobinMode: RoundRobinMode.randomNoRepeat,
        roundRobinKeyPrefix: 'gtr'),
    envelope: const Envelope.adsr(releaseSeconds: 0.2),
  );
  const strumNotes = [40, 47, 52, 56, 59, 64]; // E major, 25 ms apart
  final strum = Sequence(tempoBpm: 120, lengthBeats: 4, tracks: [
    Track(instrument: guitar, events: [
      for (var i = 0; i < strumNotes.length; i++)
        NoteEvent(
          note: strumNotes[i],
          startBeat: i * 0.05,
          durationBeats: 3.5,
          // The bass string varies less.
          humanize:
              i == 0 ? const Humanize.subtleBass(noteSpacingMs: 25) : null,
        ),
    ]),
  ]);
  final memory = RoundRobinMemory();
  final options = RenderOptions(
    roundRobinMemory: memory,
    phraseKey: 'E-strum',
    resampleCache: ResampleCache(),
    masterGainDb: -9,
    humanize: const Humanize.subtle(noteSpacingMs: 25, keepFirstNote: true),
  );
  for (var takeNo = 1; takeNo <= 3; takeNo++) {
    final plan = renderer.plan(strum, options);
    // Own rule after the dice: the top string stays the loudest.
    final top = plan.notes.last;
    top.gainDb = plan.notes.map((n) => n.gainDb).reduce(math.max) + 1;
    final take = renderer.renderPlan(plan);
    final picks =
        [for (final n in plan.notes) 'v${n.layers.single.sample}'].join(' ');
    print('Take $takeNo: variations $picks, '
        'peak ${take.peakDb.toStringAsFixed(1)} dBFS.');
  }
  // Save the memory with the app's state; load it with fromJson.
  final saved = SamplerJson.encode(memory.toJson());
  print(
      'Round-robin memory: ${RoundRobinMemory.fromJson(SamplerJson.decode(saved))}.');
}
