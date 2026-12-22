import 'dart:math' as math;
import 'dart:typed_data';

import '../audio_buffer.dart';

/// A virtual WAV file that contains [loop] repeated [repeats] times, served
/// lazily byte range by byte range (no memory is allocated for the repeats).
///
/// Use it to play a seamless loop gaplessly with players whose built-in loop
/// restarts the file with a gap (for example `just_audio`'s `LoopMode.one`,
/// which seeks back to the start when the file ends). The player decodes
/// one long continuous file, so the loop seams are sample-continuous exactly
/// as rendered.
///
/// ```dart
/// final wav = RepeatedWav(result.buffer);          // ~1 hour of looping
/// // just_audio: serve it from a StreamAudioSource (see AGENT_GUIDE §9).
/// final bytes = wav.read(start, end);              // Uint8List of that range
/// ```
///
/// Samples are written as 16-bit PCM with TPDF dither (the same dither in
/// every repeat, so every repeat is bit-identical).
class RepeatedWav {
  /// Creates a virtual WAV of [loop] repeated [repeats] times.
  ///
  /// When [repeats] is null it is chosen so the file lasts about
  /// [targetSeconds] (default one hour), always at least 1 repeat and within
  /// the 4 GiB WAV size limit.
  factory RepeatedWav(AudioBuffer loop,
      {int? repeats, double targetSeconds = 3600, int ditherSeed = 0}) {
    if (loop.frameCount == 0) throw ArgumentError('loop is empty');
    final pcm = loop.toInt16Interleaved(dither: true, seed: ditherSeed);
    final loopBytes =
        Uint8List.view(pcm.buffer, pcm.offsetInBytes, pcm.lengthInBytes);
    final maxRepeats = (0xFFFFFFFF - 44) ~/ loopBytes.length;
    final n =
        repeats ?? math.max(1, (targetSeconds / loop.durationSeconds).ceil());
    if (n < 1) throw ArgumentError.value(repeats, 'repeats', 'must be >= 1');
    final r = math.min(n, maxRepeats);
    return RepeatedWav._(
        loopBytes, loop.channelCount, loop.sampleRate, loop.frameCount, r);
  }

  RepeatedWav._(this._loopBytes, this.channels, this.sampleRate,
      this.loopFrames, this.repeats)
      : _header =
            _buildHeader(channels, sampleRate, _loopBytes.length * repeats);

  final Uint8List _loopBytes;
  final Uint8List _header;

  /// Channel count.
  final int channels;

  /// Sample rate in Hz.
  final int sampleRate;

  /// Frames in one loop.
  final int loopFrames;

  /// Number of times the loop is repeated.
  final int repeats;

  /// Size of the WAV header in bytes.
  static const int headerLength = 44;

  /// Total size of the virtual file in bytes.
  int get length => headerLength + _loopBytes.length * repeats;

  /// Duration of one loop in seconds.
  double get loopSeconds => loopFrames / sampleRate;

  /// Duration of the whole virtual file in seconds.
  double get durationSeconds => loopSeconds * repeats;

  /// MIME type for players.
  String get contentType => 'audio/wav';

  /// Bytes `[start, end)` of the virtual file (end defaults to [length]).
  ///
  /// Allocates only the requested range; for large ranges prefer [stream].
  Uint8List read(int start, [int? end]) {
    final e = RangeError.checkValidRange(start, end, length);
    final out = Uint8List(e - start);
    _fill(out, start);
    return out;
  }

  /// Bytes `[start, end)` as a lazy stream of chunks of at most
  /// [chunkSize] bytes, suitable for `StreamAudioResponse.stream`.
  Stream<List<int>> stream(int start,
      [int? end, int chunkSize = 64 * 1024]) async* {
    final e = RangeError.checkValidRange(start, end, length);
    for (var p = start; p < e; p += chunkSize) {
      yield read(p, math.min(e, p + chunkSize));
    }
  }

  void _fill(Uint8List out, int start) {
    var o = 0;
    var p = start;
    if (p < headerLength) {
      final n = math.min(headerLength - p, out.length);
      out.setRange(0, n, _header, p);
      o += n;
      p += n;
    }
    final l = _loopBytes.length;
    while (o < out.length) {
      final inLoop = (p - headerLength) % l;
      final n = math.min(l - inLoop, out.length - o);
      out.setRange(o, o + n, _loopBytes, inLoop);
      o += n;
      p += n;
    }
  }

  static Uint8List _buildHeader(int channels, int sampleRate, int dataSize) {
    final h = Uint8List(headerLength);
    final bd = ByteData.sublistView(h);
    void tag(int o, String s) {
      for (var i = 0; i < 4; i++) {
        h[o + i] = s.codeUnitAt(i);
      }
    }

    tag(0, 'RIFF');
    bd.setUint32(4, 36 + dataSize, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    bd.setUint32(16, 16, Endian.little);
    bd.setUint16(20, 1, Endian.little);
    bd.setUint16(22, channels, Endian.little);
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, sampleRate * channels * 2, Endian.little);
    bd.setUint16(32, channels * 2, Endian.little);
    bd.setUint16(34, 16, Endian.little);
    tag(36, 'data');
    bd.setUint32(40, dataSize, Endian.little);
    return h;
  }
}
