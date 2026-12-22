import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

void main() {
  final loop = AudioBuffer([
    for (var c = 0; c < 2; c++)
      Float32List.fromList(
          List.generate(1001, (i) => 0.5 * math.sin(i * 0.05 + c))),
  ], sampleRate: 8000);

  test('virtual file equals a real concatenation', () {
    final v = RepeatedWav(loop, repeats: 5);
    final once = WavCodec.decode(Uint8List.fromList([...v.read(0)]));
    expect(once.frameCount, 5005);
    expect(v.length, 44 + 5 * 1001 * 4);
    final single = v.read(44, 44 + 4004);
    for (var k = 1; k < 5; k++) {
      expect(v.read(44 + k * 4004, 44 + (k + 1) * 4004), single);
    }
  });

  test('arbitrary ranges and streams match', () async {
    final v = RepeatedWav(loop, repeats: 7);
    final all = v.read(0);
    final rnd = math.Random(1);
    for (var i = 0; i < 200; i++) {
      final a = rnd.nextInt(v.length);
      final b = a + rnd.nextInt(v.length - a + 1);
      expect(v.read(a, b), all.sublist(a, b));
    }
    final chunks = await v.stream(10, 20000, 999).toList();
    expect([for (final c in chunks) ...c], all.sublist(10, 20000));
  });

  test('default repeats target an hour and stay under 4 GiB', () {
    final v = RepeatedWav(loop);
    expect(v.durationSeconds, greaterThanOrEqualTo(3600));
    expect(v.length, lessThanOrEqualTo(0xFFFFFFFF));
    final info = WavCodec.inspect(v.read(0, 44 + 16));
    expect(info.sampleRate, 8000);
    expect(info.channels, 2);
  });
}
