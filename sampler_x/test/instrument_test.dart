import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:sampler_x/src/envelope.dart';
import 'package:sampler_x/src/instrument.dart';
import 'package:test/test.dart';

Sample s(String name, {int root = 60, int frames = 1000}) =>
    Sample(AudioBuffer.mono(Float32List(frames), sampleRate: 1000),
        name: name, rootNote: root);

void main() {
  group('Envelope', () {
    test('ADSR analytic shape', () {
      const e = Envelope.adsr(
          attackSeconds: 1,
          decaySeconds: 1,
          sustainLevel: 0.5,
          releaseSeconds: 1,
          curve: EnvelopeCurve.linear);
      expect(e.levelAt(0), 0);
      expect(e.levelAt(0.5), 0.5);
      expect(e.levelAt(1), 1);
      expect(e.levelAt(1.5), 0.75);
      expect(e.levelAt(5), 0.5);
      expect(e.levelAt(5.5, noteOffSeconds: 5), 0.25);
      expect(e.levelAt(6, noteOffSeconds: 5), 0);
    });
    test('ADR decays to zero while held', () {
      const e =
          Envelope.adr(attackSeconds: 0, decaySeconds: 1, releaseSeconds: 0.1);
      expect(e.levelAt(0), 1);
      expect(e.levelAt(1), 0);
      expect(e.levelAt(10), 0);
      final mid = e.levelAt(0.5);
      expect(e.levelAt(0.55, noteOffSeconds: 0.5),
          closeTo(mid * Envelope.shape(e.curve, 0.5), 1e-9));
    });
    test('generator matches analytic curve', () {
      for (final env in [
        const Envelope.adsr(
            attackSeconds: 0.01,
            decaySeconds: 0.1,
            sustainLevel: 0.3,
            releaseSeconds: 0.2),
        const Envelope.adr(
            attackSeconds: 0.005, decaySeconds: 0.3, releaseSeconds: 0.05),
        const Envelope.adsr(
            curve: EnvelopeCurve.linear, decaySeconds: 0.1, sustainLevel: 0.5),
      ]) {
        const sr = 10000;
        final g = EnvelopeGenerator(env, sr, minReleaseSeconds: 0.002);
        const offAt = 2000;
        for (var i = 0; i < 6000; i++) {
          if (i == offAt) g.noteOff();
          final v = g.next();
          final expected = env.levelAt(i / sr, noteOffSeconds: offAt / sr);
          expect(v, closeTo(expected, 2e-3), reason: '$env at frame $i');
        }
        expect(g.finished, isTrue);
      }
    });
    test('zero release still declicks', () {
      final g =
          EnvelopeGenerator(Envelope.none, 44100, minReleaseSeconds: 0.002);
      g.next();
      g.noteOff();
      var n = 0;
      while (!g.finished) {
        g.next();
        n++;
      }
      expect(n, closeTo(88, 2));
    });
    test('validation', () {
      expect(
          () => Instrument(
              name: 'x',
              zones: [
                SampleZone(samples: [s('a')])
              ],
              envelope: const Envelope.adsr(sustainLevel: 2)),
          throwsArgumentError);
    });
  });

  group('KeyMapper', () {
    test('spread fills range by nearest root', () {
      final zones = KeyMapper.spread({
        60: [s('c')],
        64: [s('e')],
        67: [s('g')]
      }, lowNote: 48, highNote: 84);
      expect([
        for (final z in zones) [z.lowNote, z.highNote]
      ], [
        [48, 62],
        [63, 65],
        [66, 84],
      ]);
      expect(zones.first.rootNote, 60);
      final inst = Instrument(name: 't', zones: zones);
      for (var n = 48; n <= 84; n++) {
        expect(inst.zonesFor(n, 100), hasLength(1));
      }
      expect(inst.zonesFor(47, 100), isEmpty);
    });
    test('spread with maxShift leaves gaps', () {
      final zones = KeyMapper.spread({
        60: [s('c')],
        72: [s('c2')]
      }, maxShiftSemitones: 2);
      expect([
        for (final z in zones) [z.lowNote, z.highNote]
      ], [
        [58, 62],
        [70, 74]
      ]);
    });
    test('drumKit', () {
      final zones = KeyMapper.drumKit({
        36: [s('k1'), s('k2')],
        42: [s('h')],
        46: [s('o')]
      }, chokeGroups: {
        42: 1,
        46: 1
      });
      expect(
          zones.every((z) =>
              z.pitchTracking == 0 && z.triggerMode == TriggerMode.oneShot),
          isTrue);
      expect(zones.firstWhere((z) => z.lowNote == 46).chokeGroup, 1);
    });
    test('semitone shift', () {
      final z = SampleZone(samples: [s('a', root: 57)], rootNote: 60);
      expect(z.semitoneShift(z.samples.first, 67), 7);
      final z2 = SampleZone(samples: [s('a', root: 57)]);
      expect(z2.semitoneShift(z2.samples.first, 57), 0);
    });
  });

  group('round robin', () {
    final samples = [s('1'), s('2'), s('3')];
    test('cycle', () {
      final z = SampleZone(samples: samples);
      final rr = RoundRobinState(math.Random(0));
      expect([for (var i = 0; i < 7; i++) rr.pick(z).name],
          ['1', '2', '3', '1', '2', '3', '1']);
    });
    test('randomNoRepeat never repeats and is seeded', () {
      final z = SampleZone(
          samples: samples, roundRobinMode: RoundRobinMode.randomNoRepeat);
      List<String?> run(int seed) {
        final rr = RoundRobinState(math.Random(seed));
        return [for (var i = 0; i < 200; i++) rr.pick(z).name];
      }

      final a = run(1);
      for (var i = 1; i < a.length; i++) {
        expect(a[i], isNot(a[i - 1]));
      }
      expect(run(1), a);
      expect(a.toSet(), {'1', '2', '3'});
    });
  });

  group('Sample', () {
    test('loop crossfade baked, original untouched', () {
      final data =
          Float32List.fromList(List.generate(1000, (i) => math.sin(i * 0.37)));
      final buf = AudioBuffer.mono(data, sampleRate: 1000);
      final smp = Sample(buf,
          loop: const SampleLoop(
              startFrame: 200, endFrame: 800, crossfadeFrames: 100));
      expect(smp.playbackBuffer.channel(0)[799], closeTo(data[199], 1e-6));
      expect(smp.buffer.channel(0)[799], data[799]);
      expect(smp.isLooped, isTrue);
    });
    test('loop outside range throws', () {
      final buf = AudioBuffer.mono(Float32List(100), sampleRate: 1000);
      expect(
          () => Sample(buf,
              endFrame: 50,
              loop: const SampleLoop(startFrame: 10, endFrame: 60)),
          throwsArgumentError);
    });
    test('fromWav uses smpl chunk', () {
      final buf = AudioBuffer.mono(Float32List(1000), sampleRate: 1000);
      final bytes = buf.toWavBytes(
          loops: const [WavLoop(startFrame: 100, endFrame: 900)],
          midiRootNote: 48);
      final smp = Sample.fromWav(bytes);
      expect(smp.rootNote, 48);
      expect(smp.loop!.startFrame, 100);
      expect(smp.loop!.endFrame, 900);
    });
    test('velocity curve', () {
      expect(const VelocityCurve().gainFor(127), 1);
      expect(const VelocityCurve().gainFor(64), closeTo(0.254, 0.001));
      expect(const VelocityCurve(sensitivity: 0).gainFor(1), 1);
    });
  });
}
