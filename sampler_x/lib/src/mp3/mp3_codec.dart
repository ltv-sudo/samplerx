import 'dart:typed_data';

import '../audio_buffer.dart';
import 'mp3_decoder.dart';

/// Decodes MP3 files (MPEG-1, MPEG-2 and MPEG-2.5 Layer III) into
/// [AudioBuffer]s, in pure Dart, bit-identically on every platform.
///
/// ```dart
/// final bytes = (await rootBundle.load('assets/strum.mp3')).buffer.asUint8List();
/// final strum = Sample(Mp3Codec.decode(bytes), name: 'strum', rootNote: 60);
/// ```
///
/// **Gapless.** When the first frame is a Xing/Info frame with a LAME
/// extension (LAME, and encoders built on it, write one), the encoder delay
/// and padding it records are cut, together with the decoder's own delay of
/// 529 frames, so the result holds exactly the frames that were encoded.
/// Without that extension nothing is cut.
///
/// Decoding only: there is no MP3 encoder. Layer I and II frames are
/// skipped.
abstract final class Mp3Codec {
  /// Decodes the MP3 file in [bytes].
  ///
  /// An ID3v2 tag at the start is skipped. Mono files decode to one
  /// channel; stereo, joint-stereo and dual-channel files to two. Samples
  /// are floats in −1…+1 at the file's sample rate.
  ///
  /// With [maxFrames], decoding stops as soon as that many frames exist, and
  /// the result is exactly the first [maxFrames] frames of the full decode
  /// (all of it if the file is shorter). Use it to decode the start of a
  /// long file quickly. [maxSeconds] does the same with
  /// `ceil(maxSeconds × sampleRate)` frames, at the file's own rate. Pass at
  /// most one of them.
  ///
  /// Throws [FormatException] if [bytes] hold no MPEG Layer III audio, and
  /// [RangeError] or [ArgumentError] for a negative limit or both limits.
  static AudioBuffer decode(Uint8List bytes,
      {int? maxFrames, double? maxSeconds}) {
    if (maxFrames != null) RangeError.checkNotNegative(maxFrames, 'maxFrames');
    if (maxSeconds != null && !(maxSeconds >= 0)) {
      throw ArgumentError.value(maxSeconds, 'maxSeconds', 'must be 0 or more');
    }
    if (maxFrames != null && maxSeconds != null) {
      throw ArgumentError('Pass maxFrames or maxSeconds, not both.');
    }
    final audio =
        decodeMp3(bytes, maxFrames: maxFrames, maxSeconds: maxSeconds);
    return AudioBuffer(audio.channels, sampleRate: audio.sampleRate);
  }
}
