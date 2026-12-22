@TestOn('vm')
library;

import 'dart:io';

import 'package:sampler_x/sampler_x.dart';
import 'package:sampler_x/sampler_x_io.dart';
import 'package:test/test.dart';

void main() {
  test('save and read a WAV file', () async {
    final dir = await Directory.systemTemp.createTemp('sampler_x');
    final b = AudioBuffer.silent(channels: 2, frames: 100, sampleRate: 44100);
    final path = '${dir.path}/nested/out.wav';
    await saveAudioFile(path, b.toWavBytes());
    final back = WavCodec.decode(await readAudioFile(path));
    expect(back.frameCount, 100);
    expect(canAccessFileSystem, isTrue);
    await dir.delete(recursive: true);
  });
}
