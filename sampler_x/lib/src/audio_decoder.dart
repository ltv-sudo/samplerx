import 'dart:typed_data';

import 'audio_buffer.dart';
import 'mp3/mp3_codec.dart';
import 'wav/wav_codec.dart';

/// Decodes a WAV or MP3 file, whichever [bytes] hold.
abstract final class AudioDecoder {
  /// A WAV file ("RIFF"…"WAVE") through [WavCodec], anything else through
  /// [Mp3Codec]. [maxFrames] or [maxSeconds] keep only the start, as
  /// [Mp3Codec.decode] describes (a WAV file is decoded whole, then cut).
  ///
  /// Throws [FormatException] when [bytes] are neither.
  static AudioBuffer decode(Uint8List bytes,
      {int? maxFrames, double? maxSeconds}) {
    if (!_isWav(bytes)) {
      return Mp3Codec.decode(bytes,
          maxFrames: maxFrames, maxSeconds: maxSeconds);
    }
    if (maxFrames != null && maxSeconds != null) {
      throw ArgumentError('Pass maxFrames or maxSeconds, not both.');
    }
    final b = WavCodec.decode(bytes);
    final limit = maxFrames ??
        (maxSeconds == null ? null : (maxSeconds * b.sampleRate).ceil());
    if (limit == null || limit >= b.frameCount) return b;
    RangeError.checkNotNegative(limit, 'maxFrames');
    return b.slice(0, limit);
  }

  static bool _isWav(Uint8List b) =>
      b.length >= 12 &&
      String.fromCharCodes(b, 0, 4) == 'RIFF' &&
      String.fromCharCodes(b, 8, 12) == 'WAVE';
}
