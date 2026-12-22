import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

import 'fixtures/fixtures.g.dart';

const rate = 44100;

Float32List tone(double hz, {double seconds = 1}) => Float32List.fromList([
      for (var i = 0; i < seconds * rate; i++)
        0.5 * math.sin(2 * math.pi * hz * i / rate) +
            0.2 * math.sin(4 * math.pi * hz * i / rate),
    ]);

/// [lead] frames of quiet noise (−60 dB re the attack), then a tone.
AudioBuffer withLead(int lead, {int channels = 1}) {
  final rnd = math.Random(3);
  final t = tone(330, seconds: 0.2);
  return AudioBuffer([
    for (var c = 0; c < channels; c++)
      Float32List.fromList([
        for (var i = 0; i < lead; i++) (rnd.nextDouble() - 0.5) * 0.001,
        ...t,
      ]),
  ], sampleRate: rate);
}

/// The first frame above 1% of the peak.
int onsetOf(AudioBuffer b) {
  final x = b.channel(0);
  final threshold = LoudnessMeter.peak(b) * 0.01;
  var i = 0;
  while (x[i].abs() <= threshold) {
    i++;
  }
  return i;
}

void main() {
  group('trimLeadingSilence', () {
    test('cuts silence and noise, keeps 1 ms, fades the lead-in', () {
      final source = withLead(2000);
      final b = AudioProcessor.trimLeadingSilence(source);
      expect(onsetOf(b), closeTo(44, 1)); // 1 ms of pre-roll
      expect(b.frameCount, source.frameCount - (onsetOf(source) - onsetOf(b)));
      expect(b.channel(0)[0], 0);
      // The attack itself is untouched.
      final cut = source.frameCount - b.frameCount;
      for (var i = 44; i < 2000; i++) {
        expect(b.channel(0)[i], source.channel(0)[i + cut]);
      }
    });

    test('a sample that starts at its attack keeps its transient', () {
      final source = withLead(0);
      final b = AudioProcessor.trimLeadingSilence(source);
      expect(b.frameCount, source.frameCount);
      expect(b.channel(0)[0], 0); // a 0.1 ms fade, 4 frames
      for (var i = 4; i < 2000; i++) {
        expect(b.channel(0)[i], source.channel(0)[i]);
      }
    });

    test('any channel can carry the onset; silence stays silent', () {
      final mono = withLead(500);
      final stereo = withLead(500, channels: 2);
      stereo.channel(0).fillRange(0, stereo.frameCount, 0); // silent left
      final trimmed = AudioProcessor.trimLeadingSilence(stereo);
      expect(trimmed.frameCount,
          AudioProcessor.trimLeadingSilence(mono).frameCount);
      final silent = AudioBuffer.mono(Float32List(100), sampleRate: rate);
      expect(AudioProcessor.trimLeadingSilence(silent), same(silent));
    });
  });

  group('trimTrailingSilence', () {
    test('keeps the margin after the last sound and fades out', () {
      final x = Float32List(rate)..fillRange(0, 1000, 0.5);
      x[1000] = 0.00001; // below −70 dB re 0.5
      final b = AudioProcessor.trimTrailingSilence(
          AudioBuffer([x, Float32List(rate)], sampleRate: rate));
      expect(b.channelCount, 2);
      expect(b.frameCount, 1000 + (0.02 * rate).round());
      expect(b.channel(0).last, 0);
    });

    test('silence comes back as is', () {
      final silent = AudioBuffer.mono(Float32List(10), sampleRate: rate);
      expect(AudioProcessor.trimTrailingSilence(silent), same(silent));
    });
  });

  group('limitLength', () {
    final b = AudioBuffer.mono(Float32List(1000)..fillRange(0, 1000, 0.5),
        sampleRate: 1000);

    test('cuts and fades a longer sample', () {
      final out = AudioProcessor.limitLength(b, 0.6, fadeOutSeconds: 0.2);
      expect(out.frameCount, 600);
      expect(out.channel(0).last, 0);
      expect(out.channel(0)[300], 0.5);
    });

    test('leaves a shorter one, unless told to fade it anyway', () {
      expect(AudioProcessor.limitLength(b, 2, fadeOutSeconds: 0.2), same(b));
      final faded = AudioProcessor.limitLength(b, 2,
          fadeOutSeconds: 0.2, fadeOnlyIfCut: false);
      expect(faded.frameCount, 1000);
      expect(faded.channel(0).last, 0);
      expect(AudioProcessor.limitLength(b, 0.5).channel(0).last, 0.5);
    });
  });

  group('downmixToMono', () {
    AudioBuffer stereo(Float32List l, Float32List r) =>
        AudioBuffer([l, r], sampleRate: rate);

    test('averages correlated channels', () {
      final t = tone(220, seconds: 0.1);
      final (:buffer, :downmix) = AudioProcessor.downmixToMono(
          stereo(t, Float32List.fromList([for (final v in t) v * 0.5])));
      expect(downmix, MonoDownmix.average);
      expect(buffer.channel(0)[100], closeTo(t[100] * 0.75, 1e-6));
    });

    test('keeps the louder of anti-correlated channels', () {
      final t = tone(220, seconds: 0.1);
      final quiet = Float32List.fromList([for (final v in t) -v * 0.3]);
      final r = AudioProcessor.downmixToMono(stereo(quiet, t));
      expect(r.downmix, MonoDownmix.right);
      expect(r.buffer.channel(0), t);
      expect(AudioProcessor.downmixToMono(stereo(t, quiet)).downmix,
          MonoDownmix.left);
    });

    test('mono passes through; a silent channel counts as correlated', () {
      final m = AudioBuffer.mono(tone(220, seconds: 0.1), sampleRate: rate);
      final r = AudioProcessor.downmixToMono(m);
      expect(r.downmix, MonoDownmix.mono);
      expect(r.buffer, same(m));
      expect(
          AudioProcessor.downmixToMono(
                  stereo(tone(220, seconds: 0.1), Float32List(4410)))
              .downmix,
          MonoDownmix.average);
    });
  });

  test('normalize measures a window and scales the whole buffer', () {
    final x = Float32List(2000)
      ..fillRange(0, 1000, 0.5)
      ..fillRange(1000, 2000, 0.05);
    final b = AudioBuffer.mono(x, sampleRate: 1000);
    final out = AudioProcessor.normalize(b,
        mode: NormalizationMode.rms, targetDb: -20, measureEndFrame: 1000);
    expect(LoudnessMeter.rmsDb(AudioProcessor.trim(out, endFrame: 1000)),
        closeTo(-20, 1e-6));
    expect(out.channel(0)[1500] / out.channel(0)[500], closeTo(0.1, 1e-6));
    // Past the end, the window is clamped.
    expect(
        AudioProcessor.normalizationGainDb(b,
            mode: NormalizationMode.peak, targetDb: 0, measureEndFrame: 99999),
        closeTo(6.0206, 1e-3));
  });

  group('sharedNormalizationGainDb', () {
    // Samples are 32-bit floats, so levels match to about 1e-6 dB.
    AudioBuffer level(double v, int frames) =>
        AudioBuffer.mono(Float32List(frames)..fillRange(0, frames, v),
            sampleRate: 1000);

    test('meets the target from the reference', () {
      final g = AudioProcessor.sharedNormalizationGainDb(
          [level(0.1, 100), level(0.2, 100)],
          referenceIndex: 1, mode: NormalizationMode.peak, targetDb: -6);
      expect(g, closeTo(-6 - gainToDb(0.2), 1e-5));
    });

    test('the loudest peak of all limits it', () {
      final g = AudioProcessor.sharedNormalizationGainDb(
          [level(0.9, 100), level(0.1, 100)],
          referenceIndex: 1,
          mode: NormalizationMode.peak,
          targetDb: 0,
          peakCeilingDb: -1);
      expect(g, closeTo(-1 - gainToDb(0.9), 1e-5));
    });

    test('a silent reference keeps 0 dB, but the ceiling still applies', () {
      expect(
          AudioProcessor.sharedNormalizationGainDb(
              [level(0.9, 100), level(0, 100)],
              referenceIndex: 1,
              mode: NormalizationMode.lufs,
              targetDb: -18,
              peakCeilingDb: -6),
          closeTo(-6 - gainToDb(0.9), 1e-5));
      expect(
          AudioProcessor.sharedNormalizationGainDb([level(0, 100)],
              referenceIndex: 0, mode: NormalizationMode.rms, targetDb: -18),
          0);
    });
  });

  test('fitLength and concat', () {
    final full = AudioBuffer([
      Float32List.fromList([1, 2, 3, 4, 5, 6, 7]),
    ], sampleRate: 8000);
    expect(AudioProcessor.fitLength(full, 3).channel(0), [1, 2, 3]);
    expect(AudioProcessor.fitLength(full, 9).channel(0),
        [1, 2, 3, 4, 5, 6, 7, 0, 0]);
    expect(AudioProcessor.fitLength(full, 7), same(full));
    expect(
      AudioProcessor.concat([
        AudioProcessor.fitLength(full, 2),
        AudioProcessor.fitLength(full, 1),
      ], gainDb: gainToDb(2))
          .channel(0),
      [2, 4, 2],
    );
    expect(() => AudioProcessor.concat([]), throwsArgumentError);
    expect(
        () => AudioProcessor.concat(
            [full, AudioBuffer.mono(Float32List(2), sampleRate: 44100)]),
        throwsArgumentError);
  });

  group('SamplePrep', () {
    test('a block-style recipe: trimmed, kept, faded and levelled', () {
      final x = Float32List(6 * rate);
      final t = tone(196);
      for (var i = 0; i < t.length; i++) {
        x[882 + i] = t[i] * math.exp(-i / rate); // attack at 20 ms
      }
      const block = SamplePrep(
        onset: OnsetTrim(),
        length: LengthLimit(
            maxSeconds: 3.5, fadeOutSeconds: 1.2, fadeOnlyIfCut: false),
        level: LevelTarget(targetDb: -20, measureSeconds: 0.4),
      );
      final b = block.apply(AudioBuffer.mono(x, sampleRate: rate));
      expect(b.frameCount, (3.5 * rate).round());
      final y = b.channel(0);
      var onset = 0;
      while (y[onset].abs() < 0.01) {
        onset++;
      }
      expect(onset / rate * 1000, closeTo(1, 0.5));
      final head = AudioProcessor.trim(b, endFrame: (0.4 * rate).round());
      expect(LoudnessMeter.rmsDb(head), closeTo(-20, 0.5));
      expect(y.last, 0);
    });

    test('runs the stages in order, the same as the calls', () {
      final source = withLead(1500, channels: 2);
      const prep = SamplePrep(
        mono: MonoConversion(),
        onset: OnsetTrim(),
        length: LengthLimit(maxSeconds: 0.1, fadeOutSeconds: 0.02),
        tail: TailTrim(),
        level: LevelTarget(targetDb: -12, mode: NormalizationMode.peak),
      );
      var b = AudioProcessor.downmixToMono(source).buffer;
      b = AudioProcessor.trimLeadingSilence(b);
      b = AudioProcessor.limitLength(b, 0.1, fadeOutSeconds: 0.02);
      b = AudioProcessor.trimTrailingSilence(b);
      b = AudioProcessor.normalize(b,
          mode: NormalizationMode.peak, targetDb: -12);
      expect(prep.apply(source).channel(0), b.channel(0));
      final silent = AudioBuffer.mono(Float32List(9), sampleRate: rate);
      expect(prep.apply(silent), same(silent));
    });

    test('tunes a detuned take against its root note', () {
      final hz = 220 * math.pow(2, 15 / 1200).toDouble(); // A3 + 15 c
      const prep = SamplePrep(onset: OnsetTrim(), tuning: TuningCorrection());
      final s = prep.toSample(AudioBuffer.mono(tone(hz), sampleRate: rate),
          name: 'a3', rootNote: 57);
      expect(s.rootNote, 57);
      expect(s.name, 'a3');
      expect(s.tuneCents, closeTo(-15, 0.5));
      expect(const SamplePrep().toSample(s.buffer).tuneCents, 0);
    });

    test('decodes as long as asked after the cut onset', () {
      final kick = base64Decode(fixtureBase64['kick_44k.mp3']!);
      const prep = SamplePrep(onset: OnsetTrim());
      final s = prep.decode(kick, name: 'kick', minSeconds: 0.5);
      final full = Mp3Codec.decode(kick);
      final head = Mp3Codec.decode(kick, maxSeconds: 0.55);
      expect(head.frameCount, (0.55 * full.sampleRate).ceil());
      expect(s.buffer.durationSeconds, greaterThanOrEqualTo(0.5));
      expect(s.buffer.channel(0),
          AudioProcessor.trimLeadingSilence(head).channel(0));
      expect(prep.decode(kick).buffer.frameCount,
          AudioProcessor.trimLeadingSilence(full).frameCount);
    });

    test('stages compare by value', () {
      expect(const SamplePrep(onset: OnsetTrim()),
          const SamplePrep(onset: OnsetTrim()));
      expect(const SamplePrep(onset: OnsetTrim()),
          isNot(const SamplePrep(onset: OnsetTrim(preRollSeconds: 0.002))));
      expect(const LengthLimit(maxSeconds: 1).hashCode,
          const LengthLimit(maxSeconds: 1).hashCode);
    });
  });

  group('AudioDecoder', () {
    test('reads WAV and MP3, and rejects anything else', () {
      final wav = AudioBuffer.mono(tone(440, seconds: 0.1), sampleRate: rate)
          .toWavBytes(encoding: WavEncoding.float32);
      expect(AudioDecoder.decode(wav).frameCount, 4410);
      expect(AudioDecoder.decode(wav, maxSeconds: 0.05).frameCount, 2205);
      expect(AudioDecoder.decode(wav, maxFrames: 100).frameCount, 100);
      final kick = base64Decode(fixtureBase64['kick_44k.mp3']!);
      expect(AudioDecoder.decode(kick).frameCount, 52920);
      expect(() => AudioDecoder.decode(Uint8List.fromList(List.filled(64, 7))),
          throwsFormatException);
      expect(() => Mp3Codec.decode(kick, maxFrames: 1, maxSeconds: 1),
          throwsArgumentError);
    });
  });
}
