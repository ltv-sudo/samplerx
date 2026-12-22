import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

AudioBuffer sine(
        {int channels = 2,
        int frames = 1000,
        int sr = 44100,
        double amp = 0.5}) =>
    AudioBuffer([
      for (var c = 0; c < channels; c++)
        Float32List.fromList(List.generate(
            frames, (i) => amp * math.sin(2 * math.pi * 440 * i / sr + c))),
    ], sampleRate: sr);

void main() {
  group('AudioBuffer', () {
    test('interleave round trip', () {
      final b = sine(channels: 3, frames: 10);
      final back = AudioBuffer.fromInterleaved(b.toInterleaved(),
          channels: 3, sampleRate: 44100);
      for (var c = 0; c < 3; c++) {
        expect(back.channel(c), b.channel(c));
      }
    });
    test('rejects mismatched channels', () {
      expect(
          () =>
              AudioBuffer([Float32List(3), Float32List(4)], sampleRate: 44100),
          throwsArgumentError);
    });
    test('slice', () {
      final b = sine(frames: 100);
      final s = b.slice(10, 20);
      expect(s.frameCount, 10);
      expect(s.channel(1)[0], b.channel(1)[10]);
    });
  });

  group('WavCodec', () {
    for (final enc in WavEncoding.values) {
      test('round trip ${enc.name}', () {
        final b = sine(frames: 777);
        final bytes = WavCodec.encode(b, encoding: enc);
        final info = WavCodec.inspect(bytes);
        expect(info.channels, 2);
        expect(info.sampleRate, 44100);
        expect(info.bitsPerSample, enc.bitsPerSample);
        expect(info.frameCount, 777);
        final d = WavCodec.decode(bytes);
        final tol = enc.isFloat ? 1e-7 : 1.0 / (1 << (enc.bitsPerSample - 1));
        for (var c = 0; c < 2; c++) {
          for (var i = 0; i < 777; i++) {
            expect(d.channel(c)[i], closeTo(b.channel(c)[i], tol));
          }
        }
      });
    }
    test('16-bit decode/encode is bit exact', () {
      final b = sine(frames: 500);
      final once = WavCodec.encode(b);
      final twice = WavCodec.encode(WavCodec.decode(once));
      expect(twice, once);
    });
    test('smpl chunk loops and root note', () {
      final b = sine(frames: 2000, channels: 1);
      final bytes = WavCodec.encode(b,
          loops: const [WavLoop(startFrame: 100, endFrame: 1500)],
          midiRootNote: 57);
      final info = WavCodec.inspect(bytes);
      expect(info.loops.single.startFrame, 100);
      expect(info.loops.single.endFrame, 1500);
      expect(info.midiRootNote, 57);
      expect(WavCodec.decode(bytes).frameCount, 2000);
    });
    test('odd data size gets padded and parses', () {
      final b = AudioBuffer.mono(Float32List(3), sampleRate: 8000);
      final bytes =
          WavCodec.encode(b, encoding: WavEncoding.pcm8, midiRootNote: 60);
      expect(WavCodec.inspect(bytes).midiRootNote, 60);
    });
    test('rejects garbage', () {
      expect(() => WavCodec.decode(Uint8List.fromList([1, 2, 3])),
          throwsFormatException);
    });
    test('clamps overs', () {
      final b =
          AudioBuffer.mono(Float32List.fromList([2.0, -2.0]), sampleRate: 8000);
      final d = WavCodec.decode(WavCodec.encode(b));
      expect(d.channel(0)[0], closeTo(1.0, 1e-4));
      expect(d.channel(0)[1], -1.0);
    });
  });

  group('NoteNames', () {
    test('parse and name', () {
      expect(NoteNames.parse('C4'), 60);
      expect(NoteNames.parse('Cs4'), 61);
      expect(NoteNames.parse('Db4'), 61);
      expect(NoteNames.parse('a-1'), 9);
      expect(NoteNames.name(69), 'A4');
      expect(() => NoteNames.parse('H2'), throwsFormatException);
    });
    test('frequency', () {
      expect(midiNoteToFrequency(69), 440);
      expect(frequencyToMidiNote(261.6255653), closeTo(60, 1e-6));
      expect(dbToGain(gainToDb(0.25)), closeTo(0.25, 1e-12));
    });
  });
}
