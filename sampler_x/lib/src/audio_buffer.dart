import 'dart:math' as math;
import 'dart:typed_data';

import 'wav/wav_codec.dart';

/// Planar floating-point audio: one [Float32List] per channel, nominal range
/// −1.0…+1.0, all channels of equal length.
///
/// An [AudioBuffer] is treated as **immutable by convention**: every function
/// in this package returns a new buffer instead of modifying its input. If you
/// obtain a channel via [channel] you get the live list; do not modify it
/// unless you created the buffer yourself and no one else holds it.
///
/// ```dart
/// final buffer = WavCodec.decode(wavBytes);
/// print('${buffer.channelCount} ch, ${buffer.durationSeconds} s');
/// final wav = buffer.toWavBytes(encoding: WavEncoding.pcm24);
/// ```
class AudioBuffer {
  /// Creates a buffer that wraps [channels] (not copied).
  ///
  /// Throws [ArgumentError] if there are 0 or more than [maxChannels]
  /// channels, the channels have different lengths, or [sampleRate] is not
  /// within 1…768000.
  AudioBuffer(List<Float32List> channels, {required this.sampleRate})
      : _channels = List.unmodifiable(channels) {
    if (channels.isEmpty || channels.length > maxChannels) {
      throw ArgumentError.value(
          channels.length, 'channels', 'must contain 1..$maxChannels channels');
    }
    final len = channels.first.length;
    for (final c in channels) {
      if (c.length != len) {
        throw ArgumentError('All channels must have the same length.');
      }
    }
    if (sampleRate < 1 || sampleRate > 768000) {
      throw ArgumentError.value(sampleRate, 'sampleRate', 'must be 1..768000');
    }
  }

  /// A buffer of [frames] frames of silence.
  factory AudioBuffer.silent(
      {required int channels, required int frames, required int sampleRate}) {
    RangeError.checkNotNegative(frames, 'frames');
    return AudioBuffer(List.generate(channels, (_) => Float32List(frames)),
        sampleRate: sampleRate);
  }

  /// A mono buffer wrapping [data] (not copied).
  factory AudioBuffer.mono(Float32List data, {required int sampleRate}) =>
      AudioBuffer([data], sampleRate: sampleRate);

  /// De-interleaves [data] (`L R L R …` for stereo) into a new buffer.
  ///
  /// Throws [ArgumentError] if `data.length` is not a multiple of [channels].
  factory AudioBuffer.fromInterleaved(Float32List data,
      {required int channels, required int sampleRate}) {
    if (channels < 1 || data.length % channels != 0) {
      throw ArgumentError(
          'Interleaved length ${data.length} is not a multiple of $channels channels.');
    }
    final frames = data.length ~/ channels;
    final out = List.generate(channels, (_) => Float32List(frames));
    for (var c = 0; c < channels; c++) {
      final ch = out[c];
      for (var i = 0, j = c; i < frames; i++, j += channels) {
        ch[i] = data[j];
      }
    }
    return AudioBuffer(out, sampleRate: sampleRate);
  }

  /// Maximum supported number of channels.
  static const int maxChannels = 8;

  final List<Float32List> _channels;

  /// Sample rate in Hz (frames per second).
  final int sampleRate;

  /// Number of channels (1 = mono, 2 = stereo).
  int get channelCount => _channels.length;

  /// Number of frames (samples per channel).
  int get frameCount => _channels.first.length;

  /// Duration in seconds (`frameCount / sampleRate`).
  double get durationSeconds => frameCount / sampleRate;

  /// The samples of channel [index] (live view, not a copy).
  Float32List channel(int index) => _channels[index];

  /// All channels (unmodifiable list of live views).
  List<Float32List> get channels => _channels;

  /// Converts seconds to the nearest frame index at this buffer's sample rate.
  int secondsToFrames(double seconds) => (seconds * sampleRate).round();

  /// Interleaved copy of the samples (`L R L R …`).
  Float32List toInterleaved() {
    final n = channelCount;
    final frames = frameCount;
    final out = Float32List(frames * n);
    for (var c = 0; c < n; c++) {
      final ch = _channels[c];
      for (var i = 0, j = c; i < frames; i++, j += n) {
        out[j] = ch[i];
      }
    }
    return out;
  }

  /// Interleaved 16-bit PCM copy, clamped to the int16 range.
  ///
  /// With [dither] = true, TPDF dither (±1 LSB) is added, seeded by [seed] so
  /// the result is reproducible.
  Int16List toInt16Interleaved({bool dither = false, int seed = 0}) {
    final n = channelCount;
    final frames = frameCount;
    final out = Int16List(frames * n);
    final rnd = math.Random(seed);
    for (var i = 0; i < frames; i++) {
      for (var c = 0; c < n; c++) {
        var v = _channels[c][i] * 32768.0;
        if (dither) v += rnd.nextDouble() - rnd.nextDouble();
        final r = v.round();
        out[i * n + c] = r > 32767 ? 32767 : (r < -32768 ? -32768 : r);
      }
    }
    return out;
  }

  /// Deep copy.
  AudioBuffer copy() =>
      AudioBuffer([for (final c in _channels) Float32List.fromList(c)],
          sampleRate: sampleRate);

  /// Copy of frames `[startFrame, endFrame)`; [endFrame] defaults to the end.
  AudioBuffer slice(int startFrame, [int? endFrame]) {
    final end = RangeError.checkValidRange(startFrame, endFrame, frameCount);
    return AudioBuffer([
      for (final c in _channels)
        Float32List.fromList(c.sublist(startFrame, end))
    ], sampleRate: sampleRate);
  }

  /// Encodes this buffer as a WAV file. See [WavCodec.encode].
  Uint8List toWavBytes({
    WavEncoding encoding = WavEncoding.pcm16,
    bool dither = false,
    int ditherSeed = 0,
    List<WavLoop> loops = const [],
    int? midiRootNote,
  }) =>
      WavCodec.encode(this,
          encoding: encoding,
          dither: dither,
          ditherSeed: ditherSeed,
          loops: loops,
          midiRootNote: midiRootNote);

  @override
  String toString() =>
      'AudioBuffer(${channelCount}ch, $sampleRate Hz, $frameCount frames, '
      '${durationSeconds.toStringAsFixed(3)} s)';
}
