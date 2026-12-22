// Runs on every platform: `dart test` (VM), `dart test -p node` or
// `-p chrome` (dart2js), and `--compiler dart2wasm`. The fixtures are
// embedded in fixtures.g.dart (see tool/embed_test_fixtures.dart).
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

import 'fixtures/fixtures.g.dart';

/// Both fixtures are made from CC0 recordings of the Versilian Community
/// Sample Library (https://github.com/sgossner/VCSL), downmixed to mono:
///
/// * cymbal_48k.mp3: a suspended cymbal hit (susCymb2_hit_f1.wav),
///   resampled to 48 kHz, 711 337 frames, LAME 4.0 `-V 2`, encoder delay
///   576 and padding 1175.
/// * kick_44k.mp3: a bass drum hit (BDrumNew_hit_v7_rr1_Sum.wav), 44.1 kHz,
///   the first 52 920 frames (1.2 s), LAME 4.0 `-V 0`.
Uint8List fixture(String name) => base64Decode(fixtureBase64[name]!);

/// Sum of the samples' IEEE bit patterns. It stays below 2^53, so it is
/// exact under dart2js too, and it changes if any sample's bits change.
int bitSum(AudioBuffer b) {
  var sum = 0;
  for (final ch in b.channels) {
    for (final w in Uint32List.view(ch.buffer, ch.offsetInBytes, ch.length)) {
      sum += w;
    }
  }
  return sum;
}

void main() {
  final cymbal = fixture('cymbal_48k.mp3');
  final kick = fixture('kick_44k.mp3');

  test('decodes like minimp3, without the encoder and decoder delays', () {
    // Reference values from FFmpeg's float MP3 decoder with gapless
    // trimming (`ffmpeg -i cymbal_48k.mp3 -f f32le`), which agrees with
    // minimp3 to within 1e-7.
    const reference = {
      300: [-0.0219985843, -0.018781893, -0.0129731102, -0.0055271038],
      4800: [-0.0268251412, -0.016590178, -0.0107188756, -0.0110785179],
      48000: [-0.0088843247, 0.0026473636, 0.0125519689, 0.020918468],
      96000: [0.0035264366, 0.0041173389, 0.0055051493, 0.0072845723],
      240000: [-0.0002419743, -0.0005278733, -0.0008547503, -0.0011954637],
    };
    final b = Mp3Codec.decode(cymbal);
    expect(b.sampleRate, 48000);
    expect(b.channelCount, 1);
    // 711 337 valid frames; the 576 priming and 1175 padding frames go.
    expect(b.frameCount, 711337);
    final x = b.channel(0);
    reference.forEach((offset, values) {
      for (var k = 0; k < values.length; k++) {
        expect(x[offset + k], closeTo(values[k], 1e-6), reason: '@$offset+$k');
      }
    });
  });

  test('returns exactly the frames given to the encoder', () {
    final b = Mp3Codec.decode(kick);
    expect(b.sampleRate, 44100);
    expect(b.channelCount, 1);
    expect(b.frameCount, 52920);
  });

  test('decodes bit-identically on every platform', () {
    // Measured on the Dart VM.
    expect(bitSum(Mp3Codec.decode(cymbal)), 1447950841770629);
    expect(bitSum(Mp3Codec.decode(kick)), 110707457985417);
    expect(bitSum(Mp3Codec.decode(cymbal, maxFrames: 20000)), 41580683471365);
    expect(bitSum(Mp3Codec.decode(kick, maxFrames: 20000)), 42208870631254);
  });

  test('maxFrames decodes exactly the start of the full decode', () {
    final full = Mp3Codec.decode(cymbal).channel(0);
    final head = Mp3Codec.decode(cymbal, maxFrames: 50000).channel(0);
    expect(head, hasLength(50000));
    expect(head, orderedEquals(full.sublist(0, 50000)));
    expect(Mp3Codec.decode(kick, maxFrames: 1 << 20).frameCount, 52920);
    expect(Mp3Codec.decode(kick, maxFrames: 0).frameCount, 0);
    expect(() => Mp3Codec.decode(kick, maxFrames: -1), throwsRangeError);
  });

  test('skips an ID3v2 tag', () {
    // A 10-byte ID3v2.4 header declaring 30 bytes of (junk) frames.
    final tagged = Uint8List.fromList([
      0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 30, //
      ...List.filled(30, 0xFF),
      ...kick,
    ]);
    final b = Mp3Codec.decode(tagged);
    expect(b.frameCount, 52920);
    expect(bitSum(b), bitSum(Mp3Codec.decode(kick)));
  });

  test('rejects data without MPEG audio', () {
    final rnd = math.Random(7);
    final noise = Uint8List.fromList([
      for (var i = 0; i < 4096; i++) rnd.nextInt(256),
    ]);
    expect(() => Mp3Codec.decode(noise), throwsFormatException);
    expect(() => Mp3Codec.decode(Uint8List(0)), throwsFormatException);
  });
}
