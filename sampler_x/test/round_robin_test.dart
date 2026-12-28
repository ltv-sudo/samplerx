import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

const sr = 8000;
const renderer = SequenceRenderer();

/// Buffers decoded once; zones and samples are rebuilt from them per render.
final buffers = [
  for (var v = 0; v < 5; v++)
    AudioBuffer.mono(Float32List(64)..fillRange(0, 64, 0.1 * (v + 1)),
        sampleRate: sr)
];

/// A fresh instrument with two zones (low and high) of [n] variations.
Instrument guitar(int n,
        {RoundRobinMode mode = RoundRobinMode.randomNoRepeat,
        bool keys = true}) =>
    Instrument(
      name: 'g',
      zones: [
        for (final (lo, hi, name) in [(0, 59, 'low'), (60, 127, 'high')])
          SampleZone(
            samples: [
              for (var v = 0; v < n; v++)
                Sample(buffers[v], id: keys ? '$name-$v' : null)
            ],
            lowNote: lo,
            highNote: hi,
            roundRobinMode: mode,
            roundRobinKey: keys ? 'g:$name' : null,
          ),
      ],
      envelope: const Envelope.adsr(releaseSeconds: 0.001),
    );

/// A strum of [notes] (default: 3 in each zone).
Sequence strum(Instrument inst,
        [List<int> notes = const [40, 45, 50, 64, 67, 71]]) =>
    Sequence(tempoBpm: 60, lengthBeats: 0.1, tracks: [
      Track(instrument: inst, events: [
        for (var i = 0; i < notes.length; i++)
          NoteEvent(note: notes[i], startBeat: i * 0.01, durationBeats: 0.05),
      ]),
    ]);

RenderOptions opts(RoundRobinMemory m, {String? phrase, int seed = 0}) =>
    RenderOptions(
        sampleRate: sr,
        channels: 1,
        maxTailSeconds: 0.01,
        roundRobinMemory: m,
        phraseKey: phrase,
        seed: seed);

/// (zone index, sample id or index) of every note of [plan], in pick order.
List<(int, int)> picks(RenderPlan plan) => [
      for (final n in plan.notes)
        for (final l in n.layers) (l.zone, l.sample)
    ];

void main() {
  group('RoundRobinMemory across renders', () {
    for (final n in [2, 3, 5]) {
      test('$n variations, 1000 renders, zones rebuilt: no repeats, even use',
          () {
        final memory = RoundRobinMemory();
        final last = <int, int>{};
        final counts = <int, List<int>>{
          0: List.filled(n, 0),
          1: List.filled(n, 0)
        };
        for (var r = 0; r < 1000; r++) {
          final result = renderer.render(strum(guitar(n)), opts(memory));
          for (final (zone, sample) in picks(result.plan!)) {
            expect(sample, isNot(last[zone]), reason: 'render $r zone $zone');
            last[zone] = sample;
            counts[zone]![sample]++;
          }
        }
        for (final c in counts.values) {
          final expected = 3000 / n;
          for (final k in c) {
            expect(k, closeTo(expected, expected * 0.1), reason: '$c');
          }
        }
        expect(memory.takes, 1000);
      });
    }

    test('without a memory, nothing carries over (0.4.0 behaviour)', () {
      final a = renderer.render(
          strum(guitar(3)), const RenderOptions(sampleRate: sr));
      final b = renderer.render(
          strum(guitar(3)), const RenderOptions(sampleRate: sr));
      expect(picks(b.plan!), picks(a.plan!));
    });

    test('cycle continues where the last render stopped', () {
      final memory = RoundRobinMemory();
      final seen = <int>[];
      for (var r = 0; r < 4; r++) {
        final p = renderer.plan(
            strum(guitar(3, mode: RoundRobinMode.cycle), [40, 45]),
            opts(memory));
        seen.addAll([for (final n in p.notes) n.layers.single.sample]);
      }
      expect(seen, [0, 1, 2, 0, 1, 2, 0, 1]);
    });

    test('one variation: always played', () {
      final memory = RoundRobinMemory();
      for (var r = 0; r < 5; r++) {
        final p = renderer.plan(strum(guitar(1)), opts(memory, phrase: 'x'));
        expect(picks(p).every((p) => p.$2 == 0), isTrue);
      }
    });

    test('keys survive a changed variation list (ids, not indices)', () {
      final memory = RoundRobinMemory();
      Instrument inst(List<int> vs) => Instrument(name: 'i', zones: [
            SampleZone(
                samples: [for (final v in vs) Sample(buffers[v], id: 'v$v')],
                roundRobinMode: RoundRobinMode.randomNoRepeat,
                roundRobinKey: 'z'),
          ]);
      final seq1 = strum(inst([0, 1, 2]), [60]);
      final first =
          renderer.plan(seq1, opts(memory)).notes.single.layers.single;
      final playedId = 'v${[0, 1, 2][first.sample]}';
      // The same recordings in another order, plus a new one.
      final order = [3, 2, 1, 0];
      for (var r = 0; r < 20; r++) {
        final m2 = memory.copy();
        final p = renderer.plan(strum(inst(order), [60]), opts(m2, seed: r));
        expect(
            'v${order[p.notes.single.layers.single.sample]}', isNot(playedId));
      }
    });

    test('zones without keys fall back to identity (same objects)', () {
      final memory = RoundRobinMemory();
      final inst = guitar(2, keys: false);
      final seq = strum(inst, [60]);
      var last = -1;
      for (var r = 0; r < 50; r++) {
        final s =
            renderer.plan(seq, opts(memory)).notes.single.layers.single.sample;
        expect(s, isNot(last));
        last = s;
      }
    });
  });

  group('phrase scope', () {
    for (final n in [2, 3, 5]) {
      test('$n variations: a phrase never repeats its own last picks', () {
        final memory = RoundRobinMemory();
        final rnd = math.Random(1);
        final lastOfPhrase = <String, List<(int, int)>>{};
        final lastOfZone = <int, int>{};
        var zoneRepeats = 0;
        for (var r = 0; r < 600; r++) {
          final phrase = ['A', 'B', 'C'][rnd.nextInt(3)];
          // Each phrase has its own notes.
          final notes = {
            'A': [40, 45, 64],
            'B': [50, 67, 71, 72],
            'C': [41, 65],
          }[phrase]!;
          final p = renderer.plan(
              strum(guitar(n), notes), opts(memory, phrase: phrase));
          final now = picks(p);
          final before = lastOfPhrase[phrase];
          if (before != null) {
            for (var k = 0; k < now.length; k++) {
              expect(now[k].$2, isNot(before[k].$2),
                  reason: 'render $r phrase $phrase note $k');
            }
          }
          for (final (zone, s) in now) {
            if (lastOfZone[zone] == s) zoneRepeats++;
            lastOfZone[zone] = s;
          }
          lastOfPhrase[phrase] = now;
        }
        // With 3 or more variations both rules hold together.
        if (n >= 3) expect(zoneRepeats, 0);
      });
    }
  });

  group('saving and moving the memory', () {
    test('JSON round trip: the same picks follow', () {
      final memory = RoundRobinMemory(maxEntries: 50);
      for (var r = 0; r < 7; r++) {
        renderer.plan(strum(guitar(3)), opts(memory, phrase: 'p$r'));
      }
      final text = SamplerJson.encode(memory.toJson());
      final loaded = RoundRobinMemory.fromJson(SamplerJson.decode(text));
      expect(loaded.takes, memory.takes);
      expect(loaded.length, memory.length);
      expect(loaded.toJson(), memory.toJson());
      for (var r = 0; r < 20; r++) {
        final a = renderer.render(strum(guitar(3)), opts(memory, phrase: 'p1'));
        final b = renderer.render(strum(guitar(3)), opts(loaded, phrase: 'p1'));
        expect(picks(b.plan!), picks(a.plan!));
        expect(b.buffer.channels[0], a.buffer.channels[0]);
      }
    });

    test('fromJson rejects malformed input', () {
      expect(() => RoundRobinMemory.fromJson({'format': 'x'}),
          throwsFormatException);
      expect(
          () => RoundRobinMemory.fromJson({
                'format': RoundRobinMemory.formatName,
                'version': 1,
                'maxEntries': 4,
                'takes': 0,
                'entries': [
                  {'zone': 3}
                ],
              }),
          throwsFormatException);
    });

    test('copy and restore drop a take rendered ahead', () {
      final memory = RoundRobinMemory();
      renderer.plan(strum(guitar(3)), opts(memory));
      final before = memory.copy();
      final ahead = picks(renderer.plan(strum(guitar(3)), opts(memory)));
      memory.restore(before);
      final again = picks(renderer.plan(strum(guitar(3)), opts(memory)));
      expect(again, ahead);
    });

    test('bounded: least recently used entries go first', () {
      final memory = RoundRobinMemory(maxEntries: 3);
      for (var k = 0; k < 6; k++) {
        final inst = Instrument(name: 'i', zones: [
          SampleZone(
              samples: [Sample(buffers[0]), Sample(buffers[1])],
              roundRobinKey: 'z$k'),
        ]);
        renderer.plan(strum(inst, [60]), opts(memory));
      }
      expect(memory.length, 3);
      expect([
        for (final e in memory.toJson()['entries'] as List) (e as Map)['zone']
      ], [
        'z3',
        'z4',
        'z5'
      ]);
      memory.clear();
      expect(memory.isEmpty, isTrue);
    });

    test('lastIndexFor', () {
      final memory = RoundRobinMemory();
      final inst = guitar(3);
      final p = renderer.plan(strum(inst, [60]), opts(memory));
      expect(memory.lastIndexFor(inst.zones[1]),
          p.notes.single.layers.single.sample);
      expect(memory.lastIndexFor(inst.zones[0]), isNull);
    });
  });
}
