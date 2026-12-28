import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

const sr = 16000;
const renderer = SequenceRenderer();

AudioBuffer tone(double hz, int frames, {double amp = 0.3}) => AudioBuffer.mono(
    Float32List.fromList(List.generate(
        frames, (i) => amp * math.sin(2 * math.pi * hz * i / sr))),
    sampleRate: sr);

/// Quiet lead-in of [lead] frames, then a single full-scale click.
Sample click(int lead, {int root = 60, String? id, int total = 2000}) {
  final d = Float32List(total);
  for (var i = 0; i < lead; i++) {
    d[i] = 0.01 * math.sin(i * 0.3); // breath / pick noise
  }
  d[lead] = 1;
  return Sample(AudioBuffer.mono(d, sampleRate: sr),
      rootNote: root, id: id, attackFrame: lead);
}

int argMaxAbs(Float32List x) {
  var best = 0;
  for (var i = 1; i < x.length; i++) {
    if (x[i].abs() > x[best].abs()) best = i;
  }
  return best;
}

final strings = Instrument(
  name: 'strings',
  zones: KeyMapper.spread({
    48: [
      for (var v = 0; v < 3; v++)
        Sample(tone(130.8 * (1 + v * 0.001), 3000), id: 'c3-$v', rootNote: 48)
    ],
    60: [
      for (var v = 0; v < 3; v++)
        Sample(tone(261.6 * (1 + v * 0.001), 3000), id: 'c4-$v', rootNote: 60)
    ],
  }, roundRobinMode: RoundRobinMode.randomNoRepeat, roundRobinKeyPrefix: 's'),
  envelope: const Envelope.adsr(releaseSeconds: 0.01),
);

Sequence chord({Humanize? bass, double spacing = 0.02, int n = 6}) {
  const notes = [40, 47, 52, 56, 59, 64];
  return Sequence(tempoBpm: 60, lengthBeats: 0.5, tracks: [
    Track(instrument: strings, events: [
      for (var i = 0; i < n; i++)
        NoteEvent(
            note: notes[i],
            startBeat: 0.05 + i * spacing,
            durationBeats: 0.15,
            humanize: i == 0 ? bass : null),
    ]),
  ]);
}

const subtle = Humanize(timingMs: 3, levelDb: 2, tuneCents: 4);

RenderOptions opts(
        {Humanize humanize = subtle,
        RoundRobinMemory? memory,
        int seed = 0,
        RenderMode mode = RenderMode.oneShot,
        ResampleCache? cache}) =>
    RenderOptions(
        sampleRate: sr,
        channels: 1,
        maxTailSeconds: 0.05,
        humanize: humanize,
        roundRobinMemory: memory,
        seed: seed,
        mode: mode,
        resampleCache: cache);

int hash(Float32List x) {
  var h = 0;
  for (final v in x) {
    h = (h * 31 + (v * 1e6).round()) & 0x3fffffff;
  }
  return h;
}

void main() {
  group('Humanize', () {
    test('1000 renders: within maximums, averages near 0, all different', () {
      final memory = RoundRobinMemory();
      final cache = ResampleCache();
      const bass = Humanize(timingMs: 3, levelDb: 0.5, tuneCents: 1.5);
      final maxFrames = (3 * sr / 1000).floor();
      var sumT = 0.0, sumL = 0.0, sumC = 0.0, count = 0;
      final hashes = <int>{};
      for (var r = 0; r < 1000; r++) {
        final res = renderer.render(
            chord(bass: bass), opts(memory: memory, cache: cache));
        for (final n in res.plan!.notes) {
          final isBass = n.note == 40;
          expect(n.timingOffsetFrames.abs(), lessThanOrEqualTo(maxFrames));
          expect(n.startFrame - n.writtenStartFrame, n.timingOffsetFrames);
          expect(n.humanizeLevelDb.abs(), lessThanOrEqualTo(isBass ? 0.5 : 2));
          expect(n.humanizeCents.abs(), lessThanOrEqualTo(isBass ? 1.5 : 4));
          expect(n.gainDb, n.humanizeLevelDb);
          expect(n.cents, n.humanizeCents);
          sumT += n.timingOffsetFrames / maxFrames;
          sumL += n.humanizeLevelDb / (isBass ? 0.5 : 2);
          sumC += n.humanizeCents / (isBass ? 1.5 : 4);
          count++;
        }
        hashes.add(hash(res.buffer.channels[0]));
      }
      expect(sumT / count, closeTo(0, 0.03));
      expect(sumL / count, closeTo(0, 0.03));
      expect(sumC / count, closeTo(0, 0.03));
      expect(hashes.length, 1000);
      expect(cache.length, greaterThan(0));
    });

    test('same seed and memory state give identical output', () {
      final m1 = RoundRobinMemory();
      renderer.render(chord(), opts(memory: m1));
      final m2 = m1.copy();
      final a = renderer.render(chord(), opts(memory: m1, seed: 5));
      final b = renderer.render(chord(), opts(memory: m2, seed: 5));
      expect(b.buffer.channels[0], a.buffer.channels[0]);
      // Without a memory, the seed alone decides.
      final c = renderer.render(chord(), opts(seed: 9));
      final d = renderer.render(chord(), opts(seed: 9));
      final e = renderer.render(chord(), opts(seed: 10));
      expect(d.buffer.channels[0], c.buffer.channels[0]);
      expect(e.buffer.channels[0], isNot(c.buffer.channels[0]));
    });

    test('separate streams: turning one on does not change the others', () {
      List<(int, double, double, List<int>)> values(Humanize h) {
        final p = renderer.plan(
            chord(), opts(humanize: h, memory: RoundRobinMemory()));
        return [
          for (final n in p.notes)
            (
              n.timingOffsetFrames,
              n.humanizeLevelDb,
              n.humanizeCents,
              [for (final l in n.layers) l.sample]
            )
        ];
      }

      final off = values(Humanize.off);
      final t = values(const Humanize(timingMs: 3));
      final tl = values(const Humanize(timingMs: 3, levelDb: 2));
      final tlc = values(subtle);
      for (var i = 0; i < off.length; i++) {
        expect(t[i].$4, off[i].$4, reason: 'round robins unchanged');
        expect(tl[i].$1, t[i].$1, reason: 'timing unchanged by level');
        expect(tlc[i].$1, t[i].$1);
        expect(tlc[i].$2, tl[i].$2, reason: 'level unchanged by tuning');
        expect(tlc[i].$4, off[i].$4);
      }
    });

    test('notes that start together get independent values', () {
      final seq = Sequence(tempoBpm: 60, lengthBeats: 0.5, tracks: [
        Track(
            instrument: strings,
            events: StepPattern.chord([48, 52, 55, 60, 64, 67],
                startBeat: 0.1, durationBeats: 0.2)),
      ]);
      final p = renderer.plan(seq, opts());
      expect({for (final n in p.notes) n.timingOffsetFrames}.length,
          greaterThan(3));
      expect({for (final n in p.notes) n.humanizeLevelDb}.length, 6);
      expect({for (final n in p.notes) n.humanizeCents}.length, 6);
    });

    test('per-track override and per-note maximums', () {
      final seq = Sequence(tempoBpm: 60, lengthBeats: 0.5, tracks: [
        Track(instrument: strings, humanize: Humanize.off, events: [
          const NoteEvent(note: 60, startBeat: 0.1, durationBeats: 0.1),
          const NoteEvent(
              note: 64,
              startBeat: 0.1,
              durationBeats: 0.1,
              humanize: Humanize(levelDb: 1)),
        ]),
      ]);
      final p = renderer.plan(seq, opts(humanize: const Humanize(levelDb: 6)));
      expect(p.notes[0].humanizeLevelDb, 0);
      expect(p.notes[1].humanizeLevelDb.abs(), inInclusiveRange(1e-9, 1));
    });

    test('keepFirstNote and keepNoteEnds', () {
      for (var seed = 0; seed < 20; seed++) {
        final p = renderer.plan(
            chord(),
            opts(
                seed: seed,
                humanize: const Humanize(
                    timingMs: 5, keepFirstNote: true, keepNoteEnds: true)));
        final first = p.notes.reduce(
            (a, b) => a.writtenStartFrame <= b.writtenStartFrame ? a : b);
        expect(first.startFrame, first.writtenStartFrame);
        for (final n in p.notes) {
          expect(n.endFrame, n.writtenEndFrame);
        }
      }
    });

    test('a start before 0 is clamped (one-shot) or wrapped (loop)', () {
      final seq = Sequence(tempoBpm: 60, lengthBeats: 0.5, tracks: [
        Track(
            instrument: strings,
            events: StepPattern.chord([48, 52, 55, 60, 64, 67],
                startBeat: 0, durationBeats: 0.1)),
      ]);
      const h = Humanize(timingMs: 20);
      var wrapped = 0;
      for (var seed = 0; seed < 10; seed++) {
        final one = renderer.render(seq, opts(humanize: h, seed: seed));
        for (final n in one.plan!.notes) {
          expect(n.startFrame,
              n.timingOffsetFrames < 0 ? 0 : n.timingOffsetFrames);
        }
        final loop = renderer.render(
            seq, opts(humanize: h, seed: seed, mode: RenderMode.loop));
        final length = loop.musicalLengthFrames;
        for (final n in loop.plan!.notes) {
          if (n.timingOffsetFrames < 0) {
            expect(n.startFrame, length + n.timingOffsetFrames);
            wrapped++;
          }
        }
        expect(loop.voiceCount, 6);
        expect(loop.buffer.frameCount, length);
      }
      expect(wrapped, greaterThan(0));
    });

    test('NoteEvent.gainDb is a gain after zone selection', () {
      final soft = Sample(tone(200, 2000, amp: 0.1), id: 'soft');
      final loud = Sample(tone(200, 2000, amp: 0.8), id: 'loud');
      final inst = Instrument(
          name: 'v',
          velocityCurve: const VelocityCurve(sensitivity: 0),
          zones: [
            SampleZone(samples: [soft], highVelocity: 64),
            SampleZone(samples: [loud], lowVelocity: 65),
          ]);
      Sequence at(int velocity, {double gainDb = 0}) =>
          Sequence(tempoBpm: 60, lengthBeats: 0.2, tracks: [
            Track(instrument: inst, events: [
              NoteEvent(
                  note: 60,
                  startBeat: 0,
                  durationBeats: 0.1,
                  velocity: velocity,
                  gainDb: gainDb)
            ])
          ]);
      final base = renderer.render(at(64), opts(humanize: Humanize.off));
      final up =
          renderer.render(at(64, gainDb: 6), opts(humanize: Humanize.off));
      expect(up.plan!.notes.single.layers.single.zone, 0);
      expect(up.peakDb - base.peakDb, closeTo(6, 0.01));
      // Humanized level at the layer border never switches the layer.
      for (var seed = 0; seed < 200; seed++) {
        for (final v in [64, 65]) {
          final p = renderer.plan(
              at(v), opts(humanize: const Humanize(levelDb: 6), seed: seed));
          expect(p.notes.single.layers.single.zone, v == 64 ? 0 : 1);
          expect(p.notes.single.velocity, v);
        }
      }
    });
  });

  group('attack points', () {
    final variations = [
      click(0, id: 'a'),
      click(120, id: 'b'),
      click(400, id: 'c')
    ];
    final inst = Instrument(
      name: 'clicks',
      zones: [
        SampleZone(
            samples: variations,
            roundRobinMode: RoundRobinMode.cycle,
            roundRobinKey: 'c'),
      ],
      envelope: const Envelope.adsr(releaseSeconds: 0.01),
    );

    for (final note in [60, 67, 53]) {
      test('attacks land within 1 frame of the planned start (note $note)', () {
        final memory = RoundRobinMemory();
        for (var r = 0; r < 9; r++) {
          final seq = Sequence(tempoBpm: 60, lengthBeats: 0.3, tracks: [
            Track(instrument: inst, events: [
              NoteEvent(note: note, startBeat: 0.05, durationBeats: 0.2),
            ]),
          ]);
          final res = renderer.render(
              seq,
              opts(
                  memory: memory,
                  humanize: const Humanize(timingMs: 2, tuneCents: 5)));
          final n = res.plan!.notes.single;
          final peak = argMaxAbs(res.buffer.channels[0]);
          expect((peak - n.startFrame).abs(), lessThanOrEqualTo(1),
              reason: 'variation ${n.layers.single.sample}');
        }
      });
    }

    test('a lead-in that does not fit before 0 is trimmed (one-shot)', () {
      final seq = Sequence(tempoBpm: 60, lengthBeats: 0.3, tracks: [
        Track(instrument: inst, events: [
          const NoteEvent(note: 60, startBeat: 0, durationBeats: 0.2),
          const NoteEvent(note: 60, startBeat: 0.1, durationBeats: 0.1),
          const NoteEvent(note: 60, startBeat: 0.2, durationBeats: 0.05),
        ]),
      ]);
      final memory = RoundRobinMemory();
      renderer.plan(seq, opts(memory: memory, humanize: Humanize.off)); // a b c
      renderer.plan(
          seq.copyWith(tracks: [
            seq.tracks.first
                .copyWith(events: seq.tracks.first.events.sublist(0, 2))
          ]),
          opts(memory: memory, humanize: Humanize.off)); // a b -> next is c
      final res =
          renderer.render(seq, opts(memory: memory, humanize: Humanize.off));
      expect(
          res.plan!.notes.first.layers.single.sample, 2); // 400-frame lead-in
      final x = res.buffer.channels[0];
      expect(x[0].abs(), lessThan(0.02));
      expect(argMaxAbs(Float32List.sublistView(x, 0, 800)), 0);
      expect(res.voiceCount, 3);
    });

    test('a lead-in before 0 wraps to the end in loop mode', () {
      final single = Instrument(
          name: 'c',
          zones: [
            SampleZone(samples: [click(400)])
          ],
          envelope: const Envelope.adsr(releaseSeconds: 0.01));
      final seq = Sequence(tempoBpm: 60, lengthBeats: 0.3, tracks: [
        Track(instrument: single, events: [
          const NoteEvent(note: 60, startBeat: 0, durationBeats: 0.1),
        ]),
      ]);
      final res = renderer.render(
          seq, opts(humanize: Humanize.off, mode: RenderMode.loop));
      final x = res.buffer.channels[0];
      expect(argMaxAbs(x), 0);
      // The lead-in noise sits just before the loop end.
      expect(x[x.length - 200].abs() + x[x.length - 201].abs(),
          greaterThan(0.001));
    });
  });

  group('plan and renderPlan', () {
    test('render() equals renderPlan(plan()) and exposes the plan', () {
      final a = renderer.render(chord(), opts(memory: RoundRobinMemory()));
      final p = renderer.plan(chord(), opts(memory: RoundRobinMemory()));
      final b = renderer.renderPlan(p);
      expect(b.buffer.channels[0], a.buffer.channels[0]);
      expect(a.plan!.notes.length, 6);
    });

    test('edits to the plan are rendered', () {
      final p = renderer.plan(chord(), opts(humanize: Humanize.off));
      final base = renderer.renderPlan(p).buffer.channels[0];
      for (final n in p.notes) {
        n.gainDb = -6.0206;
      }
      final half = renderer.renderPlan(p).buffer.channels[0];
      for (var i = 0; i < base.length; i += 97) {
        expect(half[i], closeTo(base[i] / 2, 1e-4));
      }
      p.notes.first.layers.first.sample = 99;
      expect(() => renderer.renderPlan(p), throwsRangeError);
    });

    test('one note louder than the rest after humanizing', () {
      final p = renderer.plan(chord(), opts());
      final top = p.notes.last;
      final loudest = p.notes.map((n) => n.gainDb).reduce(math.max);
      top.gainDb = loudest + 1;
      expect(p.notes.where((n) => n.gainDb >= top.gainDb).length, 1);
      expect(renderer.renderPlan(p).voiceCount, 6);
    });
  });

  group('ResampleCache and the fine step', () {
    test('rebuilt samples reuse the cache; the byte limit holds', () {
      final bufs = [tone(300, 3000), tone(301, 3000)];
      Sequence seq({bool ids = false, bool copyAudio = false}) =>
          Sequence(tempoBpm: 60, lengthBeats: 0.3, tracks: [
            Track(
                instrument: Instrument(name: 'r', zones: [
                  SampleZone(samples: [
                    for (var v = 0; v < 2; v++)
                      Sample(copyAudio ? bufs[v].copy() : bufs[v],
                          id: ids ? 'r$v' : null)
                  ], roundRobinKey: 'r')
                ]),
                events: StepPattern.melody([62, 64, 65, 67], stepBeats: 0.05)),
          ]);
      final cache = ResampleCache();
      renderer.render(seq(), opts(cache: cache));
      final n = cache.length;
      final bytes = cache.bytes;
      expect(n, greaterThan(0));
      renderer.render(seq(), opts(cache: cache));
      expect(cache.length, n, reason: 'same buffers: hits');
      expect(cache.bytes, bytes);
      // With ids, even copied audio hits.
      final byId = ResampleCache();
      renderer.render(seq(ids: true), opts(cache: byId));
      final m = byId.length;
      renderer.render(seq(ids: true, copyAudio: true), opts(cache: byId));
      expect(byId.length, m);
      final small = ResampleCache(maxBytes: 0);
      renderer.render(seq(), opts(cache: small));
      expect(small.length, 0);
      expect(small.bytes, 0);
    });

    test('a cache does not change the output', () {
      final a = renderer.render(chord(), opts(humanize: Humanize.off));
      final cache = ResampleCache();
      for (var i = 0; i < 2; i++) {
        final b = renderer.render(
            chord(), opts(humanize: Humanize.off, cache: cache));
        expect(b.buffer.channels[0], a.buffer.channels[0]);
      }
    });

    for (final cents in [-10.0, -4.0, 4.0, 10.0]) {
      test('fine step matches an exact resample ($cents cents)', () {
        final inst = Instrument(
            name: 't',
            zones: [
              SampleZone(samples: [Sample(tone(440, 12000), rootNote: 69)])
            ],
            envelope: const Envelope.adsr(releaseSeconds: 0.01));
        AudioBuffer play(double written, double extra) {
          final seq = Sequence(tempoBpm: 60, lengthBeats: 0.6, tracks: [
            Track(instrument: inst, events: [
              NoteEvent(
                  note: 72,
                  startBeat: 0,
                  durationBeats: 0.5,
                  detuneCents: written)
            ])
          ]);
          final p = renderer.plan(seq, opts(humanize: Humanize.off));
          p.notes.single.cents += extra;
          return renderer.renderPlan(p).buffer;
        }

        final exact = play(cents, 0).channels[0];
        final fine = play(0, cents).channels[0];
        var err = 0.0, sig = 0.0;
        for (var i = 500; i < 7000; i++) {
          err += math.pow(exact[i] - fine[i], 2);
          sig += exact[i] * exact[i];
        }
        expect(10 * math.log(err / sig) / math.ln10, lessThan(-70));
      });
    }
  });
}
