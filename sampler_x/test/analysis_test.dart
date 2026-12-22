import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

Float32List tone(double hz, {double seconds = 1, int rate = 44100}) =>
    Float32List.fromList([
      for (var i = 0; i < seconds * rate; i++)
        0.5 * math.sin(2 * math.pi * hz * i / rate) +
            0.2 * math.sin(4 * math.pi * hz * i / rate),
    ]);

void main() {
  group('pitchOffsetCents', () {
    AudioBuffer mono(Float32List x) => AudioBuffer.mono(x, sampleRate: 44100);

    test('measures detuning against the note', () {
      for (final cents in [-30.0, -7.5, 0.0, 12.0, 25.0]) {
        // A3 = MIDI 57 = 220 Hz.
        final hz = 220 * math.pow(2, cents / 1200).toDouble();
        expect(
          AudioAnalysis.pitchOffsetCents(mono(tone(hz)),
              midiNote: 57, fromFrame: 2000),
          closeTo(cents, 0.5),
          reason: '$cents c',
        );
      }
    });

    test('null for noise, silence or too little audio', () {
      final rnd = math.Random(1);
      final noise = Float32List.fromList([
        for (var i = 0; i < 44100; i++) rnd.nextDouble() - 0.5,
      ]);
      expect(AudioAnalysis.pitchOffsetCents(mono(noise), midiNote: 57), isNull);
      expect(
          AudioAnalysis.pitchOffsetCents(mono(Float32List(44100)),
              midiNote: 57),
          isNull);
      expect(
          AudioAnalysis.pitchOffsetCents(mono(tone(220, seconds: 0.05)),
              midiNote: 57),
          isNull);
    });

    test('a pitch over maxCents off is not trusted', () {
      final hz = 220 * math.pow(2, 40 / 1200).toDouble();
      expect(
          AudioAnalysis.pitchOffsetCents(mono(tone(hz)),
              midiNote: 57, maxCents: 30),
          isNull);
    });
  });

  group('onset and last sounding frame', () {
    AudioBuffer buffer(List<double> left, [List<double>? right]) =>
        AudioBuffer([
          Float32List.fromList(left),
          if (right != null) Float32List.fromList(right),
        ], sampleRate: 1000);

    test('relative to the peak, on any channel', () {
      final b =
          buffer([0, 0.001, 0.2, 1, 0.5, 0.0001, 0], [0, 0, 0, 0, 0, 0.3, 0]);
      expect(AudioAnalysis.onsetFrame(b), 2); // 0.2 > 1 × 0.01
      expect(AudioAnalysis.onsetFrame(b, thresholdDbRelativeToPeak: -3), 3);
      expect(AudioAnalysis.lastSoundingFrame(b), 5); // the right channel
      expect(
          AudioAnalysis.lastSoundingFrame(b, thresholdDbRelativeToPeak: -7), 4);
    });

    test('null for silence and empty buffers; the threshold must be negative',
        () {
      expect(AudioAnalysis.onsetFrame(buffer([0, 0, 0])), isNull);
      expect(AudioAnalysis.lastSoundingFrame(buffer([])), isNull);
      expect(
          () => AudioAnalysis.onsetFrame(buffer([1]),
              thresholdDbRelativeToPeak: 0),
          throwsArgumentError);
    });
  });

  group('channelCorrelation', () {
    AudioBuffer stereo(List<double> l, List<double> r) =>
        AudioBuffer([Float32List.fromList(l), Float32List.fromList(r)],
            sampleRate: 1000);

    test('1 for equal channels, -1 for inverted, 1 when one is silent', () {
      expect(
          AudioAnalysis.channelCorrelation(stereo([1, -1, 0.5], [1, -1, 0.5])),
          closeTo(1, 1e-9));
      expect(
          AudioAnalysis.channelCorrelation(stereo([1, -1, 0.5], [-1, 1, -0.5])),
          closeTo(-1, 1e-9));
      expect(AudioAnalysis.channelCorrelation(stereo([1, -1], [0, 0])), 1);
      expect(
          () => AudioAnalysis.channelCorrelation(
              AudioBuffer.mono(Float32List(3), sampleRate: 1000)),
          throwsArgumentError);
    });
  });
}
