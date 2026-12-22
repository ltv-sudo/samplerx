import 'dart:math' as math;
import 'dart:typed_data';

import '../audio_buffer.dart';

/// Sample encodings that [WavCodec.encode] can write.
enum WavEncoding {
  /// 8-bit unsigned integer PCM.
  pcm8(8, false),

  /// 16-bit signed integer PCM (CD quality; the most widely supported).
  pcm16(16, false),

  /// 24-bit signed integer PCM.
  pcm24(24, false),

  /// 32-bit signed integer PCM.
  pcm32(32, false),

  /// 32-bit IEEE float (lossless for this package's internal format).
  float32(32, true);

  const WavEncoding(this.bitsPerSample, this.isFloat);

  /// Bits per sample of one channel.
  final int bitsPerSample;

  /// Whether samples are IEEE floats (format tag 3) instead of integers.
  final bool isFloat;
}

/// A loop region stored in (or read from) a WAV `smpl` chunk.
///
/// [endFrame] is **exclusive** (the first frame after the loop). Note that
/// the WAV `smpl` chunk itself stores an inclusive end; [WavCodec] converts.
class WavLoop {
  /// Creates a forward loop over frames `[startFrame, endFrame)`.
  const WavLoop({required this.startFrame, required this.endFrame});

  /// First frame of the loop.
  final int startFrame;

  /// Frame after the last frame of the loop (exclusive).
  final int endFrame;

  @override
  String toString() => 'WavLoop($startFrame..$endFrame)';
}

/// Header information of a WAV file, returned by [WavCodec.inspect].
class WavInfo {
  /// Creates a header description.
  const WavInfo({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.isFloat,
    required this.frameCount,
    required this.loops,
    required this.midiRootNote,
  });

  /// Sample rate in Hz.
  final int sampleRate;

  /// Channel count.
  final int channels;

  /// Bits per sample of one channel as stored in the file.
  final int bitsPerSample;

  /// Whether samples are stored as IEEE floats.
  final bool isFloat;

  /// Number of frames present in the `data` chunk.
  final int frameCount;

  /// Loops found in a `smpl` chunk (empty if none).
  final List<WavLoop> loops;

  /// MIDI unity note from a `smpl` chunk, or `null` if absent.
  final int? midiRootNote;

  /// Duration in seconds.
  double get durationSeconds => frameCount / sampleRate;
}

/// Reads and writes RIFF/WAVE audio.
///
/// Decoding supports PCM 8/16/24/32-bit, IEEE float 32/64-bit and
/// WAVE_FORMAT_EXTENSIBLE, any chunk order, and `smpl` loop metadata. Encoding
/// writes a canonical little-endian WAV readable by every player.
///
/// ```dart
/// final buffer = WavCodec.decode(bytes);          // Uint8List -> AudioBuffer
/// final out = WavCodec.encode(buffer);            // 16-bit PCM WAV bytes
/// ```
abstract final class WavCodec {
  /// Returns the header information of [bytes] without decoding samples.
  ///
  /// Throws [FormatException] if [bytes] is not a supported WAV file.
  static WavInfo inspect(Uint8List bytes) => _parse(bytes).info;

  /// Decodes WAV [bytes] into an [AudioBuffer] with float samples in −1…+1.
  ///
  /// Throws [FormatException] if [bytes] is not a supported WAV file. A
  /// truncated `data` chunk is decoded up to the last complete frame.
  static AudioBuffer decode(Uint8List bytes) {
    final p = _parse(bytes);
    final info = p.info;
    final n = info.channels;
    final frames = info.frameCount;
    final bps = info.bitsPerSample ~/ 8;
    final bd = ByteData.sublistView(bytes);
    final out = List.generate(n, (_) => Float32List(frames));
    var o = p.dataOffset;
    if (info.isFloat) {
      for (var i = 0; i < frames; i++) {
        for (var c = 0; c < n; c++) {
          out[c][i] = bps == 4
              ? bd.getFloat32(o, Endian.little)
              : bd.getFloat64(o, Endian.little);
          o += bps;
        }
      }
    } else {
      switch (bps) {
        case 1:
          for (var i = 0; i < frames; i++) {
            for (var c = 0; c < n; c++) {
              out[c][i] = (bytes[o++] - 128) / 128.0;
            }
          }
        case 2:
          for (var i = 0; i < frames; i++) {
            for (var c = 0; c < n; c++) {
              out[c][i] = bd.getInt16(o, Endian.little) / 32768.0;
              o += 2;
            }
          }
        case 3:
          for (var i = 0; i < frames; i++) {
            for (var c = 0; c < n; c++) {
              var v = bytes[o] | (bytes[o + 1] << 8) | (bytes[o + 2] << 16);
              if (v & 0x800000 != 0) v -= 0x1000000;
              out[c][i] = v / 8388608.0;
              o += 3;
            }
          }
        case 4:
          for (var i = 0; i < frames; i++) {
            for (var c = 0; c < n; c++) {
              out[c][i] = bd.getInt32(o, Endian.little) / 2147483648.0;
              o += 4;
            }
          }
      }
    }
    return AudioBuffer(out, sampleRate: info.sampleRate);
  }

  /// Encodes [buffer] as a WAV file.
  ///
  /// * [encoding]: sample format (default 16-bit PCM). Integer encodings clamp
  ///   samples outside −1…+1.
  /// * [dither]: add TPDF dither when quantizing to 8/16-bit (ignored for
  ///   24/32-bit and float). [ditherSeed] makes the dither reproducible.
  /// * [loops]: written to a `smpl` chunk so samplers/players can loop.
  /// * [midiRootNote]: MIDI unity note written to the `smpl` chunk.
  static Uint8List encode(
    AudioBuffer buffer, {
    WavEncoding encoding = WavEncoding.pcm16,
    bool dither = false,
    int ditherSeed = 0,
    List<WavLoop> loops = const [],
    int? midiRootNote,
  }) {
    final n = buffer.channelCount;
    final frames = buffer.frameCount;
    final bps = encoding.bitsPerSample ~/ 8;
    final dataSize = frames * n * bps;
    final dataPad = dataSize.isOdd ? 1 : 0;
    final writeSmpl = loops.isNotEmpty || midiRootNote != null;
    final smplSize = writeSmpl ? 36 + 24 * loops.length : 0;
    final total =
        12 + 24 + 8 + dataSize + dataPad + (writeSmpl ? 8 + smplSize : 0);
    final bytes = Uint8List(total);
    final bd = ByteData.sublistView(bytes);
    var o = 0;
    void tag(String s) {
      for (var i = 0; i < 4; i++) {
        bytes[o++] = s.codeUnitAt(i);
      }
    }

    void u32(int v) {
      bd.setUint32(o, v, Endian.little);
      o += 4;
    }

    void u16(int v) {
      bd.setUint16(o, v, Endian.little);
      o += 2;
    }

    tag('RIFF');
    u32(total - 8);
    tag('WAVE');
    tag('fmt ');
    u32(16);
    u16(encoding.isFloat ? 3 : 1);
    u16(n);
    u32(buffer.sampleRate);
    u32(buffer.sampleRate * n * bps);
    u16(n * bps);
    u16(encoding.bitsPerSample);
    tag('data');
    u32(dataSize);

    final rnd = math.Random(ditherSeed);
    final useDither = dither && bps <= 2;
    final chans = buffer.channels;
    for (var i = 0; i < frames; i++) {
      for (var c = 0; c < n; c++) {
        final s = chans[c][i];
        switch (encoding) {
          case WavEncoding.float32:
            bd.setFloat32(o, s, Endian.little);
            o += 4;
          case WavEncoding.pcm8:
            var v = s * 128.0;
            if (useDither) v += rnd.nextDouble() - rnd.nextDouble();
            bytes[o++] = _clamp(v.round(), -128, 127) + 128;
          case WavEncoding.pcm16:
            var v = s * 32768.0;
            if (useDither) v += rnd.nextDouble() - rnd.nextDouble();
            bd.setInt16(o, _clamp(v.round(), -32768, 32767), Endian.little);
            o += 2;
          case WavEncoding.pcm24:
            final v = _clamp((s * 8388608.0).round(), -8388608, 8388607);
            bytes[o++] = v & 0xff;
            bytes[o++] = (v >> 8) & 0xff;
            bytes[o++] = (v >> 16) & 0xff;
          case WavEncoding.pcm32:
            final v =
                _clamp((s * 2147483648.0).round(), -2147483648, 2147483647);
            bd.setInt32(o, v, Endian.little);
            o += 4;
        }
      }
    }
    o += dataPad;

    if (writeSmpl) {
      tag('smpl');
      u32(smplSize);
      u32(0); // manufacturer
      u32(0); // product
      u32((1e9 / buffer.sampleRate).round()); // sample period in ns
      u32(midiRootNote ?? 60);
      u32(0); // pitch fraction
      u32(0); // SMPTE format
      u32(0); // SMPTE offset
      u32(loops.length);
      u32(0); // sampler data
      for (var i = 0; i < loops.length; i++) {
        final l = loops[i];
        u32(i); // cue point id
        u32(0); // forward loop
        u32(l.startFrame);
        u32(math.max(l.startFrame, l.endFrame - 1)); // inclusive end
        u32(0); // fraction
        u32(0); // play count: infinite
      }
    }
    return bytes;
  }

  static int _clamp(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

  static ({WavInfo info, int dataOffset}) _parse(Uint8List bytes) {
    String tagAt(int o) => String.fromCharCodes(bytes, o, o + 4);
    if (bytes.length < 12 || tagAt(0) != 'RIFF' || tagAt(8) != 'WAVE') {
      throw const FormatException('Not a RIFF/WAVE file.');
    }
    final bd = ByteData.sublistView(bytes);
    int? format, channels, sampleRate, bits;
    int? dataOffset, dataSize;
    var loops = <WavLoop>[];
    int? rootNote;
    var o = 12;
    while (o + 8 <= bytes.length) {
      final id = tagAt(o);
      final size = bd.getUint32(o + 4, Endian.little);
      final body = o + 8;
      final available = math.min(size, bytes.length - body);
      if (id == 'fmt ') {
        if (available < 16) throw const FormatException('fmt chunk too short.');
        format = bd.getUint16(body, Endian.little);
        channels = bd.getUint16(body + 2, Endian.little);
        sampleRate = bd.getUint32(body + 4, Endian.little);
        bits = bd.getUint16(body + 14, Endian.little);
        if (format == 0xFFFE) {
          if (available < 40) {
            throw const FormatException(
                'WAVE_FORMAT_EXTENSIBLE chunk too short.');
          }
          // The sub-format GUID starts with the real format tag.
          format = bd.getUint16(body + 24, Endian.little);
        }
      } else if (id == 'data') {
        dataOffset = body;
        dataSize = available;
      } else if (id == 'smpl' && available >= 36) {
        rootNote = bd.getUint32(body + 12, Endian.little);
        if (rootNote > 127) rootNote = null;
        final count = bd.getUint32(body + 28, Endian.little);
        loops = [];
        for (var i = 0; i < count; i++) {
          final lo = body + 36 + i * 24;
          if (lo + 24 > body + available) break;
          final start = bd.getUint32(lo + 8, Endian.little);
          final end = bd.getUint32(lo + 12, Endian.little);
          loops.add(WavLoop(startFrame: start, endFrame: end + 1));
        }
      }
      o = body + size + (size.isOdd ? 1 : 0);
    }
    if (format == null ||
        channels == null ||
        sampleRate == null ||
        bits == null) {
      throw const FormatException('WAV file has no fmt chunk.');
    }
    if (dataOffset == null || dataSize == null) {
      throw const FormatException('WAV file has no data chunk.');
    }
    final isFloat = format == 3;
    if (format != 1 && format != 3) {
      throw FormatException(
          'Unsupported WAV format tag $format (only PCM and IEEE float).');
    }
    if (isFloat
        ? !(bits == 32 || bits == 64)
        : !(bits == 8 || bits == 16 || bits == 24 || bits == 32)) {
      throw FormatException(
          'Unsupported bit depth $bits for format tag $format.');
    }
    if (channels < 1 || channels > AudioBuffer.maxChannels) {
      throw FormatException('Unsupported channel count $channels.');
    }
    if (sampleRate < 1) throw const FormatException('Invalid sample rate.');
    final frameBytes = channels * bits ~/ 8;
    final frames = dataSize ~/ frameBytes;
    return (
      info: WavInfo(
        sampleRate: sampleRate,
        channels: channels,
        bitsPerSample: bits,
        isFloat: isFloat,
        frameCount: frames,
        loops: List.unmodifiable(loops),
        midiRootNote: rootNote,
      ),
      dataOffset: dataOffset,
    );
  }
}
