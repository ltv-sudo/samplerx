import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:sampler_x/src/dsp/resampler.dart';
import 'package:test/test.dart';

AudioBuffer sine(double hz,
    {int channels = 2, double seconds = 1, int sr = 48000, double amp = 1}) {
  final n = (seconds * sr).round();
  return AudioBuffer([
    for (var c = 0; c < channels; c++)
      Float32List.fromList(
          List.generate(n, (i) => amp * math.sin(2 * math.pi * hz * i / sr))),
  ], sampleRate: sr);
}

/// Estimates frequency by counting positive-going zero crossings.
double estimateHz(Float32List x, int sr) {
  var first = -1.0, last = -1.0, count = 0;
  for (var i = 1; i < x.length; i++) {
    if (x[i - 1] < 0 && x[i] >= 0) {
      final pos = i - 1 + (-x[i - 1]) / (x[i] - x[i - 1]);
      if (first < 0) {
        first = pos;
      } else {
        count++;
      }
      last = pos;
    }
  }
  return count * sr / (last - first);
}

void main() {
  group('LoudnessMeter', () {
    test('peak and RMS of full-scale sine', () {
      final b = sine(1000);
      expect(LoudnessMeter.peakDb(b), closeTo(0, 0.01));
      expect(LoudnessMeter.rmsDb(b), closeTo(-3.0103, 0.01));
    });
    test('EBU 3341 case 1: stereo 1 kHz at -23 dBFS = -23 LUFS', () {
      for (final sr in [44100, 48000, 96000]) {
        final b = sine(1000, seconds: 20, sr: sr, amp: dbToGain(-23));
        expect(LoudnessMeter.integratedLufs(b), closeTo(-23, 0.1),
            reason: '$sr Hz');
      }
    });
    test('EBU 3341 case 2: -33 dBFS = -33 LUFS', () {
      final b = sine(1000, seconds: 20, amp: dbToGain(-33));
      expect(LoudnessMeter.integratedLufs(b), closeTo(-33, 0.1));
    });
    test('relative gate ignores quiet sections (EBU 3341 case 3 style)', () {
      final sr = 48000;
      final a = sine(1000, seconds: 10, sr: sr, amp: dbToGain(-36));
      final b = sine(1000, seconds: 60, sr: sr, amp: dbToGain(-23));
      final c = sine(1000, seconds: 10, sr: sr, amp: dbToGain(-36));
      final joined = AudioBuffer([
        for (var ch = 0; ch < 2; ch++)
          Float32List.fromList(
              [...a.channel(ch), ...b.channel(ch), ...c.channel(ch)])
      ], sampleRate: sr);
      expect(LoudnessMeter.integratedLufs(joined), closeTo(-23, 0.1));
    });
    test('silence', () {
      final b =
          AudioBuffer.silent(channels: 2, frames: 48000, sampleRate: 48000);
      expect(LoudnessMeter.integratedLufs(b), double.negativeInfinity);
      expect(LoudnessMeter.peakDb(b), double.negativeInfinity);
      expect(
          AudioProcessor.normalize(b,
                  mode: NormalizationMode.lufs, targetDb: -14)
              .frameCount,
          48000);
    });
    test('short buffer measured as one block', () {
      final b = sine(1000, seconds: 0.2, amp: dbToGain(-23));
      expect(LoudnessMeter.integratedLufs(b), closeTo(-23, 0.3));
    });
  });

  group('normalize', () {
    final b = sine(440, amp: 0.1);
    test('peak', () {
      final n = AudioProcessor.normalize(b,
          mode: NormalizationMode.peak, targetDb: -1);
      expect(LoudnessMeter.peakDb(n), closeTo(-1, 0.01));
    });
    test('rms', () {
      final n = AudioProcessor.normalize(b,
          mode: NormalizationMode.rms, targetDb: -12);
      expect(LoudnessMeter.rmsDb(n), closeTo(-12, 0.01));
    });
    test('lufs', () {
      final n = AudioProcessor.normalize(sine(1000, seconds: 3, amp: 0.1),
          mode: NormalizationMode.lufs, targetDb: -16);
      expect(LoudnessMeter.integratedLufs(n), closeTo(-16, 0.05));
    });
    test('peak ceiling', () {
      final n = AudioProcessor.normalize(b,
          mode: NormalizationMode.rms, targetDb: 0, peakCeilingDb: -1);
      expect(LoudnessMeter.peakDb(n), closeTo(-1, 0.01));
    });
    test('input not modified', () {
      AudioProcessor.normalize(b, mode: NormalizationMode.peak, targetDb: 0);
      expect(LoudnessMeter.peak(b), closeTo(0.1, 1e-6));
    });
  });

  group('fades', () {
    final ones = AudioBuffer.mono(Float32List(1000)..fillRange(0, 1000, 1.0),
        sampleRate: 1000);
    for (final curve in FadeCurve.values) {
      test('fadeIn/fadeOut ${curve.name}', () {
        final fi = AudioProcessor.fadeIn(ones, 0.1, curve: curve).channel(0);
        expect(fi[0], 0);
        expect(fi[100], 1);
        for (var i = 1; i < 100; i++) {
          expect(fi[i], greaterThanOrEqualTo(fi[i - 1]));
        }
        final fo = AudioProcessor.fadeOut(ones, 0.1, curve: curve).channel(0);
        expect(fo[999], 0);
        expect(fo[899], 1);
        for (var i = 901; i < 1000; i++) {
          expect(fo[i], lessThanOrEqualTo(fo[i - 1]));
        }
      });
    }
    test('fade longer than buffer is clamped', () {
      final fo = AudioProcessor.fadeOut(ones, 5);
      expect(fo.channel(0)[999], 0);
    });
  });

  group('misc processing', () {
    test('trimSilence', () {
      final d = Float32List(1000);
      d[300] = 0.5;
      d[600] = -0.5;
      final t = AudioProcessor.trimSilence(
          AudioBuffer.mono(d, sampleRate: 1000),
          paddingSeconds: 0.01);
      expect(t.frameCount, 301 + 20);
    });
    test('mono/stereo', () {
      final s = AudioProcessor.toStereo(sine(100, channels: 1));
      expect(s.channelCount, 2);
      expect(AudioProcessor.toMono(s).channelCount, 1);
    });
    test('mix', () {
      final m = AudioProcessor.mix([
        sine(100, channels: 1, amp: 0.25),
        sine(100, amp: 0.25, seconds: 2)
      ]);
      expect(m.channelCount, 2);
      expect(m.frameCount, 96000);
      expect(LoudnessMeter.peak(m), closeTo(0.5, 0.01));
    });
  });

  group('resampling and interpolation', () {
    for (final q in Interpolation.values) {
      test('resample 44.1k -> 48k preserves pitch (${q.name})', () {
        final b = sine(1000, sr: 44100, channels: 1, amp: 0.5);
        final r = AudioProcessor.resample(b, 48000, quality: q);
        expect(r.frameCount, 48000);
        expect(estimateHz(r.channel(0), 48000), closeTo(1000, 0.5));
      });
    }
    test('sinc passband flat and DC-normalized', () {
      final interp = Interpolator(Interpolation.sinc);
      final dc = Float32List(200)..fillRange(0, 200, 1.0);
      for (final rate in [0.5, 1.0, 1.5, 2.0]) {
        for (final f in [0.0, 0.25, 0.5, 0.77]) {
          expect(interp.read(dc, 100 + f, rate), closeTo(1, 1e-9));
        }
      }
    });
    test('sinc upward shift suppresses aliasing', () {
      // 15 kHz at 44.1k read at 2x would alias to 14.1 kHz; must be attenuated.
      final b = sine(15000, sr: 44100, channels: 1);
      final interp = Interpolator(Interpolation.sinc);
      final x = b.channel(0);
      var sum = 0.0;
      for (var i = 0; i < 10000; i++) {
        final v = interp.read(x, 200 + i * 2.0, 2.0);
        sum += v * v;
      }
      final rmsDb = 10 * math.log(sum / 10000) / math.ln10;
      expect(rmsDb, lessThan(-60));
    });
  });

  group('LoopTools', () {
    test('crossfade makes seam continuous', () {
      final sr = 44100;
      // 440 Hz with a loop length that is not a whole number of periods.
      final b = sine(440, sr: sr, channels: 2, seconds: 1);
      const start = 10000, end = 30123, xf = 2000;
      expect(LoopTools.seamJump(b, start, end), greaterThan(0.01));
      final l = LoopTools.crossfadeLoop(b,
          loopStart: start, loopEnd: end, crossfadeFrames: xf);
      final inside = LoopTools.maxStepInside(b, start, end);
      expect(
          LoopTools.seamJump(l, start, end), lessThanOrEqualTo(inside * 1.01));
      expect(l.channel(0)[end - 1], b.channel(0)[start - 1]);
      expect(l.channel(0)[5000], b.channel(0)[5000]);
    });
    test('crossfade validation', () {
      final b = sine(440, seconds: 0.1);
      expect(
          () => LoopTools.crossfadeLoop(b,
              loopStart: 100, loopEnd: 1000, crossfadeFrames: 200),
          throwsArgumentError);
    });
    test('nearestZeroCrossing', () {
      final b = sine(100, sr: 1000, channels: 1);
      final z = LoopTools.nearestZeroCrossing(b, 23);
      expect(z == 20 || z == 21, isTrue, reason: 'got $z');
    });
  });
}
