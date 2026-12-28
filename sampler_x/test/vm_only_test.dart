@TestOn('vm')
library;

import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

const renderer = SequenceRenderer();

AudioBuffer noise(int n, int seed, {int ch = 1, int rate = 44100}) {
  final r = math.Random(seed);
  return AudioBuffer([
    for (var c = 0; c < ch; c++)
      Float32List.fromList(
          List.generate(n, (i) => (r.nextDouble() * 2 - 1) * (1 - i / n)))
  ], sampleRate: rate);
}

int hash(AudioBuffer b) {
  var h = 17;
  for (final c in b.channels) {
    for (final v in Uint32List.view(Float32List.fromList(c).buffer)) {
      h = (h * 31 + v) & 0x3fffffff;
    }
  }
  return h;
}

final buffers = [for (var v = 0; v < 3; v++) noise(400, v, rate: 8000)];

Sequence strum() => Sequence(tempoBpm: 60, lengthBeats: 0.2, tracks: [
      Track(
          instrument: Instrument(name: 'g', zones: [
            SampleZone(
                samples: [
                  for (var v = 0; v < 3; v++) Sample(buffers[v], id: 'v$v')
                ],
                roundRobinMode: RoundRobinMode.randomNoRepeat,
                roundRobinKey: 'g'),
          ]),
          events: [
            for (var i = 0; i < 6; i++)
              NoteEvent(
                  note: 55 + i * 2, startBeat: i * 0.02, durationBeats: 0.1)
          ]),
    ]);

RenderOptions opts(RoundRobinMemory m) => RenderOptions(
    sampleRate: 8000,
    channels: 1,
    roundRobinMemory: m,
    phraseKey: 'strum',
    humanize: const Humanize.subtle(noteSpacingMs: 20));

void main() {
  test('memory sent through an isolate: the same picks follow', () async {
    final memory = RoundRobinMemory();
    for (var i = 0; i < 5; i++) {
      renderer.render(strum(), opts(memory));
    }
    final local = memory.copy();
    final (back, remoteHashes) = await Isolate.run(() {
      final hashes = <int>[];
      for (var i = 0; i < 5; i++) {
        hashes.add(hash(renderer.render(strum(), opts(memory)).buffer));
      }
      return (memory, hashes);
    });
    final localHashes = [
      for (var i = 0; i < 5; i++)
        hash(renderer.render(strum(), opts(local)).buffer)
    ];
    expect(remoteHashes, localHashes);
    expect(back.toJson(), local.toJson());
    // And it carries on identically after coming back.
    expect(hash(renderer.render(strum(), opts(back)).buffer),
        hash(renderer.render(strum(), opts(local)).buffer));
  });

  // Hashes recorded with sampler_x 0.4.0: with none of the 0.5.0 features
  // used, the output is bit-identical.
  test('output is bit-identical to 0.4.0', () {
    final s = [
      for (var i = 0; i < 4; i++)
        Sample(noise(8000 + 1000 * i, i, rate: i.isEven ? 44100 : 48000),
            name: 's$i',
            rootNote: 60,
            tuneCents: i * 3.0,
            gainDb: -i.toDouble())
    ];
    final st = Sample(noise(20000, 9, ch: 2),
        rootNote: 50,
        loop: const SampleLoop(
            startFrame: 5000, endFrame: 15000, crossfadeFrames: 2000));
    final drums = Instrument(
        name: 'd',
        zones: KeyMapper.drumKit({
          36: s,
          38: s.sublist(0, 2),
          42: [s[2]],
          46: [s[3], s[1]]
        }, chokeGroups: {
          42: 1,
          46: 1
        }),
        maxPolyphony: 5);
    final keys = Instrument(name: 'k', zones: [
      ...KeyMapper.spread({
        48: [s[0], s[1]],
        60: [s[2], s[3], s[0]]
      }, roundRobinMode: RoundRobinMode.random),
      SampleZone(
          samples: [st],
          lowVelocity: 90,
          envelope:
              const Envelope.adsr(attackSeconds: 0.01, releaseSeconds: 0.2)),
    ]);
    final cubic = keys.copyWith(interpolation: Interpolation.cubic);
    final seq = Sequence(tempoBpm: 130, lengthBeats: 8, tracks: [
      Track(
          instrument: drums,
          events: [
            ...StepPattern.parse('x.x.xoX.x..xx.x.|x.xxX.o.x.x.xx..', note: 36),
            ...StepPattern.parse('..x...x...x...x.|..x...x..xX...x.', note: 38),
            ...StepPattern.parse('x.x.x.x.x.x.x.xx|x.x.xx.xx.x.x.x.', note: 42),
            ...StepPattern.parse('...x.......x....|.x...x...x....x.', note: 46),
          ],
          pan: -0.3),
      Track(
          instrument: keys,
          events: [
            for (var i = 0; i < 24; i++)
              NoteEvent(
                  note: 40 + (i * 7) % 36,
                  startBeat: i * 0.33,
                  durationBeats: 0.7,
                  velocity: 60 + (i * 13) % 67,
                  detuneCents: (i % 3) * 5.0),
          ],
          gainDb: -3),
      Track(
          instrument: cubic,
          events: StepPattern.chord([50, 55, 62, 66],
              startBeat: 1, durationBeats: 3, velocity: 100)),
    ]);
    final results = [
      for (final o in [
        const RenderOptions(),
        const RenderOptions(seed: 7, channels: 1, sampleRate: 48000),
        const RenderOptions(mode: RenderMode.loop, seed: 3),
        const RenderOptions(
            normalizeMode: NormalizationMode.peak, sampleRate: 22050),
      ])
        renderer.render(seq, o)
    ];
    expect([for (final r in results) hash(r.buffer)],
        [356790355, 315430546, 197065043, 709763854]);
    expect([for (final r in results) r.buffer.frameCount],
        [177553, 193255, 162831, 88777]);
    expect(hash(renderer.renderNote(keys, note: 70, durationSeconds: 0.5)),
        178141917);
  });
}
