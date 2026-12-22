// The encode_mp3 command. It needs dart:io and LAME, so it runs on the VM
// only, and is skipped where LAME isn't installed.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

import '../bin/encode_mp3.dart' as tool;

bool get _hasLame {
  try {
    return Process.runSync('lame', ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

void main() {
  test('encodes a WAV to an MP3 that decodes to exactly its prepared frames',
      () async {
    final dir = await Directory.systemTemp.createTemp('encode_mp3_test');
    addTearDown(() => dir.delete(recursive: true));
    // A decaying stereo tone (correlated channels), then 1 s of silence.
    const rate = 44100;
    Float32List channel(double gain) => Float32List.fromList([
          for (var i = 0; i < 2 * rate; i++)
            i < rate
                ? gain *
                    math.sin(2 * math.pi * 220 * i / rate) *
                    math.exp(-4 * i / rate)
                : 0,
        ]);
    final source = AudioBuffer([channel(0.6), channel(0.5)], sampleRate: rate);
    final wav = source.toWavBytes();
    File('${dir.path}/tone.wav').writeAsBytesSync(wav);

    final code = await tool.run(['--out-dir', '${dir.path}/out', dir.path]);
    expect(code, 0);
    final decoded =
        Mp3Codec.decode(File('${dir.path}/out/tone.mp3').readAsBytesSync());
    final prepared = const SamplePrep(mono: MonoConversion(), tail: TailTrim())
        .apply(WavCodec.decode(wav));
    expect(decoded.channelCount, 1);
    expect(decoded.sampleRate, rate);
    expect(decoded.frameCount, prepared.frameCount);
    expect(prepared.frameCount, lessThan(2 * rate)); // the silence is cut
  }, skip: _hasLame ? false : 'LAME is not installed');

  test('resamples and limits the length when asked', () async {
    final dir = await Directory.systemTemp.createTemp('encode_mp3_test');
    addTearDown(() => dir.delete(recursive: true));
    // 3 s of a steady stereo tone at 22.05 kHz: nothing to cut as a tail.
    const rate = 22050;
    Float32List channel(double gain) => Float32List.fromList([
          for (var i = 0; i < 3 * rate; i++)
            gain * math.sin(2 * math.pi * 220 * i / rate),
        ]);
    final source = AudioBuffer([channel(0.5), channel(0.4)], sampleRate: rate);
    final wav = source.toWavBytes();
    File('${dir.path}/tone.wav').writeAsBytesSync(wav);

    final code = await tool.run([
      '--sample-rate', '44100', '--max-seconds', '1', //
      '--max-fade-seconds', '0.2', '--out-dir', '${dir.path}/out', dir.path,
    ]);
    expect(code, 0);
    final decoded =
        Mp3Codec.decode(File('${dir.path}/out/tone.mp3').readAsBytesSync());
    expect(decoded.channelCount, 1);
    expect(decoded.sampleRate, 44100);
    // Cut to 1 s and faded to silence; the tail trim keeps the fade's start.
    expect(decoded.frameCount, lessThanOrEqualTo(44100));
    expect(decoded.frameCount, greaterThan(44100 * 0.8));
    expect(
        LoudnessMeter.peak(
            AudioProcessor.trim(decoded, startFrame: decoded.frameCount - 10)),
        lessThan(0.01));
  }, skip: _hasLame ? false : 'LAME is not installed');

  test('names the output like its source', () {
    expect(tool.mp3Name('drums/KD1.wav'), 'drums/KD1.mp3');
    expect(tool.mp3Name('As1wav'), 'As1.mp3');
    expect(tool.isWav('x.WAV'), isTrue);
    expect(tool.isWav('x.mp3'), isFalse);
  });

  test('bad arguments exit 64', () async {
    expect(await tool.run([]), 64);
    expect(await tool.run(['--colour', 'red', 'x.wav']), 64);
    expect(await tool.run(['x.wav', '--out-dir']), 64);
    expect(await tool.run(['x.wav', '--max-seconds']), 64);
  });
}
