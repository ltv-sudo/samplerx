/// Pure-Dart MPEG audio Layer III decoder, ported from minimp3
/// (https://github.com/lieff/minimp3, CC0 / public domain). Apps use it
/// through `Mp3Codec` (`mp3_codec.dart`).
///
/// Flutter has no portable MP3-to-PCM API. Decoding in Dart behaves
/// identically on the VM, dart2js and dart2wasm and needs no platform code.
/// The port follows minimp3's scalar code paths function by function (names
/// in comments), with the tables in `mp3_tables.dart`.
///
/// On the web, Dart's bit operators treat their operands as unsigned 32-bit
/// integers, so values that may be negative are unpacked arithmetically
/// here. Keep any new bit-twiddling non-negative, and run the tests under
/// dart2js and dart2wasm (`test/mp3_codec_test.dart` checks the output bit
/// for bit).
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'mp3_tables.dart';

/// Decoded audio: one [Float32List] per channel, samples in −1…+1.
class Mp3Audio {
  /// Wraps decoded [channels] at [sampleRate].
  const Mp3Audio({required this.sampleRate, required this.channels});

  /// Sample rate in Hz, from the first audio frame.
  final int sampleRate;

  /// One list per channel (1 or 2), all the same length.
  final List<Float32List> channels;

  /// Frames per channel.
  int get frameCount => channels.first.length;
}

/// Decodes the MP3 file in [bytes].
///
/// Skips an ID3v2 tag and a Xing/Info frame. When that frame carries LAME
/// gapless info, the encoder delay plus the 529-sample decoder delay are cut
/// from the start and the padding from the end, so the result is the encoded
/// audio exactly. [maxFrames] stops decoding once that many output frames
/// exist (the start of a long file decodes quickly); [maxSeconds] does the
/// same with `ceil(maxSeconds × sampleRate)` frames.
///
/// Throws [FormatException] if no MPEG Layer III audio is found.
Mp3Audio decodeMp3(Uint8List bytes, {int? maxFrames, double? maxSeconds}) =>
    _Mp3Decoder().decodeFile(
      bytes,
      maxFrames: maxFrames,
      maxSeconds: maxSeconds,
    );

const int _hdrSize = 4;
const int _maxFreeFormatFrameSize = 2304;
const int _maxFrameSyncMatches = 10;
const int _maxL3FramePayloadBytes = _maxFreeFormatFrameSize;
const int _maxBitReservoirBytes = 511;
const int _shortBlockType = 2;
const int _stopBlockType = 3;
const int _bitsDequantizerOut = -1;
const int _maxScf = 255 + _bitsDequantizerOut * 4 - 210;
const int _maxScfi = (_maxScf + 3) & ~3;

/// Layer III decoder delay (MDCT + filterbank), skipped together with the
/// encoder delay from a LAME tag.
const int _decoderDelay = 528 + 1;

// --- Frame header (4 bytes at h[o]) ------------------------------------------

bool _isMono(Uint8List h, int o) => (h[o + 3] & 0xC0) == 0xC0;
bool _isMsStereo(Uint8List h, int o) => (h[o + 3] & 0xE0) == 0x60;
bool _isFreeFormat(Uint8List h, int o) => (h[o + 2] & 0xF0) == 0;
bool _isCrc(Uint8List h, int o) => (h[o + 1] & 1) == 0;
bool _testPadding(Uint8List h, int o) => (h[o + 2] & 0x2) != 0;
bool _testMpeg1(Uint8List h, int o) => (h[o + 1] & 0x8) != 0;
bool _testNotMpeg25(Uint8List h, int o) => (h[o + 1] & 0x10) != 0;
bool _testIStereo(Uint8List h, int o) => (h[o + 3] & 0x10) != 0;
bool _testMsStereo(Uint8List h, int o) => (h[o + 3] & 0x20) != 0;
int _getLayer(Uint8List h, int o) => (h[o + 1] >> 1) & 3;
int _getBitrate(Uint8List h, int o) => h[o + 2] >> 4;
int _getSampleRate(Uint8List h, int o) => (h[o + 2] >> 2) & 3;
int _getMySampleRate(Uint8List h, int o) =>
    _getSampleRate(h, o) + (((h[o + 1] >> 3) & 1) + ((h[o + 1] >> 4) & 1)) * 3;
bool _isFrame576(Uint8List h, int o) => (h[o + 1] & 14) == 2;
bool _isLayer1(Uint8List h, int o) => (h[o + 1] & 6) == 6;

/// hdr_valid
bool _hdrValid(Uint8List h, int o) =>
    o >= 0 &&
    o + _hdrSize <= h.length &&
    h[o] == 0xff &&
    ((h[o + 1] & 0xF0) == 0xf0 || (h[o + 1] & 0xFE) == 0xe2) &&
    _getLayer(h, o) != 0 &&
    _getBitrate(h, o) != 15 &&
    _getSampleRate(h, o) != 3;

/// hdr_compare
bool _hdrCompare(Uint8List h1, int o1, Uint8List h2, int o2) =>
    _hdrValid(h2, o2) &&
    ((h1[o1 + 1] ^ h2[o2 + 1]) & 0xFE) == 0 &&
    ((h1[o1 + 2] ^ h2[o2 + 2]) & 0x0C) == 0 &&
    _isFreeFormat(h1, o1) == _isFreeFormat(h2, o2);

const List<List<List<int>>> _halfRate = [
  [
    [0, 4, 8, 12, 16, 20, 24, 28, 32, 40, 48, 56, 64, 72, 80],
    [0, 4, 8, 12, 16, 20, 24, 28, 32, 40, 48, 56, 64, 72, 80],
    [0, 16, 24, 28, 32, 40, 48, 56, 64, 72, 80, 88, 96, 112, 128],
  ],
  [
    [0, 16, 20, 24, 28, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160],
    [0, 16, 24, 28, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192],
    [0, 16, 32, 48, 64, 80, 96, 112, 128, 144, 160, 176, 192, 208, 224],
  ],
];

/// hdr_bitrate_kbps
int _hdrBitrateKbps(Uint8List h, int o) =>
    2 *
    _halfRate[_testMpeg1(h, o) ? 1 : 0][_getLayer(h, o) - 1][_getBitrate(h, o)];

/// hdr_sample_rate_hz
int _hdrSampleRateHz(Uint8List h, int o) {
  const hz = [44100, 48000, 32000];
  return hz[_getSampleRate(h, o)] >>
      (_testMpeg1(h, o) ? 0 : 1) >>
      (_testNotMpeg25(h, o) ? 0 : 1);
}

/// hdr_frame_samples
int _hdrFrameSamples(Uint8List h, int o) =>
    _isLayer1(h, o) ? 384 : (1152 >> (_isFrame576(h, o) ? 1 : 0));

/// hdr_frame_bytes
int _hdrFrameBytes(Uint8List h, int o, int freeFormatSize) {
  var frameBytes = _hdrFrameSamples(h, o) *
      _hdrBitrateKbps(h, o) *
      125 ~/
      _hdrSampleRateHz(h, o);
  if (_isLayer1(h, o)) frameBytes &= ~3;
  return frameBytes != 0 ? frameBytes : freeFormatSize;
}

/// hdr_padding
int _hdrPadding(Uint8List h, int o) =>
    _testPadding(h, o) ? (_isLayer1(h, o) ? 4 : 1) : 0;

// --- Bitstream (bs_t) ----------------------------------------------------------

class _Bs {
  _Bs(this.buf, this.start, int bytes) : limit = bytes * 8;

  Uint8List buf;
  int start;
  int pos = 0;
  int limit;

  /// bs_init
  void init(Uint8List b, int s, int bytes) {
    buf = b;
    start = s;
    pos = 0;
    limit = bytes * 8;
  }

  /// get_bits
  int getBits(int n) {
    final s = pos & 7;
    var shl = n + s;
    var p = start + (pos >> 3);
    if ((pos += n) > limit) return 0;
    var next = buf[p++] & (255 >> s);
    var cache = 0;
    while ((shl -= 8) > 0) {
      cache |= next << shl;
      next = buf[p++];
    }
    return cache | (next >> -shl);
  }
}

/// L3_gr_info_t
class _GrInfo {
  Uint8List sfbTab = scfLong;
  int sfbOff = 0;
  int part23Length = 0;
  int bigValues = 0;
  int scalefacCompress = 0;
  int globalGain = 0;
  int blockType = 0;
  int mixedBlockFlag = 0;
  int nLongSfb = 0;
  int nShortSfb = 0;
  final Int32List tableSelect = Int32List(3);
  final Int32List regionCount = Int32List(3);
  final Int32List subblockGain = Int32List(3);
  int preflag = 0;
  int scalefacScale = 0;
  int count1Table = 0;
  int scfsi = 0;
}

class _FrameInfo {
  int frameBytes = 0;
  int frameOffset = 0;
  int channels = 0;
  int hz = 0;
  int layer = 0;
  int bitrateKbps = 0;
}

/// L3_ldexp_q2: y · 2^(−expQ2/4).
double _ldexpQ2(double y, int expQ2) {
  int e;
  do {
    e = math.min(30 * 4, expQ2);
    y *= expFrac[e & 3] * ((1 << 30) >> (e >> 2));
  } while ((expQ2 -= e) > 0);
  return y;
}

/// L3_pow_43: x^(4/3) for x ≥ 0.
double _pow43(int x) {
  if (x < 129) return pow43[16 + x];
  var mult = 256;
  if (x < 1024) {
    mult = 16;
    x <<= 3;
  }
  final sign = 2 * x & 64;
  final frac = ((x & 63) - sign) / ((x & ~63) + sign);
  return pow43[16 + ((x + sign) >> 6)] *
      (1.0 + frac * ((4.0 / 3) + frac * (2.0 / 9))) *
      mult;
}

class _Mp3Decoder {
  // mp3dec_t
  final Float64List _mdctOverlap = Float64List(2 * 9 * 32);
  final Float64List _qmfState = Float64List(15 * 2 * 32);
  int _reserv = 0;
  int _freeFormatBytes = 0;
  final Uint8List _header = Uint8List(4);
  final Uint8List _reservBuf = Uint8List(_maxBitReservoirBytes);

  // mp3dec_scratch_t. maindata has slack because the Huffman reader looks a
  // few bytes past the end of the data.
  final Uint8List _maindata = Uint8List(
    _maxBitReservoirBytes + _maxL3FramePayloadBytes + 16,
  );
  late final _Bs _bs = _Bs(_maindata, 0, 0);
  final List<_GrInfo> _grInfo = List.generate(4, (_) => _GrInfo());
  final Float64List _grbuf = Float64List(2 * 576);
  final Float64List _scf = Float64List(40);
  final Float64List _syn = Float64List((18 + 15) * 2 * 32);
  final Uint8List _istPos = Uint8List(2 * 39);
  final Float64List _reorderScratch = Float64List(576);
  final Uint8List _iscf = Uint8List(40);
  final Int32List _scfSize = Int32List(4);
  final Int32List _maxBand = Int32List(3);

  /// Interleaved PCM of one frame.
  final Float32List _pcm = Float32List(1152 * 2);

  void _resetState() {
    _mdctOverlap.fillRange(0, _mdctOverlap.length, 0);
    _qmfState.fillRange(0, _qmfState.length, 0);
    _reserv = 0;
    _freeFormatBytes = 0;
    _header.fillRange(0, 4, 0);
    _reservBuf.fillRange(0, _reservBuf.length, 0);
  }

  // --- File level --------------------------------------------------------------

  Mp3Audio decodeFile(Uint8List bytes, {int? maxFrames, double? maxSeconds}) {
    var pos = _skipId3v2(bytes);
    var delay = 0;
    var padding = 0;

    final info = _FrameInfo();
    final first = _findFrame(bytes, pos, bytes.length - pos);
    if (first.$2 == 0) {
      throw const FormatException('No MPEG audio frames found.');
    }
    final tag = _readVbrTag(bytes, pos + first.$1, first.$2);
    if (tag != null) {
      delay = tag.$1;
      padding = tag.$2;
      pos += first.$1 + first.$2; // the tag frame holds no audio
    }

    final out = <_GrowableFloats>[];
    var channels = 0;
    var sampleRate = 0;
    var want = maxFrames == null ? null : maxFrames + delay;
    while (pos < bytes.length) {
      final samples = _decodeFrame(bytes, pos, bytes.length - pos, info);
      if (info.frameBytes == 0) break;
      pos += info.frameBytes;
      if (samples == 0) continue;
      if (channels == 0) {
        channels = info.channels;
        sampleRate = info.hz;
        if (maxSeconds != null) want = (maxSeconds * sampleRate).ceil() + delay;
        for (var c = 0; c < channels; c++) {
          out.add(_GrowableFloats(1 << 16));
        }
      }
      if (info.channels != channels || info.hz != sampleRate) continue;
      for (var c = 0; c < channels; c++) {
        out[c].addStrided(_pcm, c, channels, samples);
      }
      if (want != null && out[0].length >= want) break;
    }
    if (channels == 0) {
      throw const FormatException('No MPEG Layer III audio decoded.');
    }

    final total = out[0].length;
    final start = math.min(delay, total);
    var end = total - (want != null && total >= want ? 0 : padding);
    if (want != null) end = math.min(end, want);
    end = math.max(start, end);
    return Mp3Audio(
      sampleRate: sampleRate,
      channels: [for (final c in out) Float32List.fromList(c.view(start, end))],
    );
  }

  static int _skipId3v2(Uint8List b) {
    if (b.length < 10 || b[0] != 0x49 || b[1] != 0x44 || b[2] != 0x33) {
      return 0; // "ID3"
    }
    final size = ((b[6] & 0x7f) << 21) |
        ((b[7] & 0x7f) << 14) |
        ((b[8] & 0x7f) << 7) |
        (b[9] & 0x7f);
    final footer = (b[5] & 0x10) != 0 ? 10 : 0;
    return math.min(b.length, 10 + size + footer);
  }

  /// Parses a Xing/Info frame at [o]. Returns (delay, padding) in samples to
  /// trim, or null when the frame is ordinary audio (mp3dec_check_vbrtag).
  (int, int)? _readVbrTag(Uint8List b, int o, int frameSize) {
    if (!_hdrValid(b, o) || _getLayer(b, o) != 1) return null; // Layer III
    final bs = _Bs(b, o + _hdrSize, frameSize - _hdrSize);
    if (_isCrc(b, o)) bs.getBits(16);
    if (_readSideInfo(bs, List.generate(4, (_) => _GrInfo()), b, o) < 0) {
      return null;
    }
    var t = o + _hdrSize + (bs.pos >> 3);
    if (t + 8 > b.length) return null;
    final id = String.fromCharCodes(b, t, t + 4);
    if (id != 'Xing' && id != 'Info') return null;
    final flags = b[t + 7];
    t += 8;
    if (flags & 1 != 0) t += 4; // frames
    if (flags & 2 != 0) t += 4; // bytes
    if (flags & 4 != 0) t += 100; // TOC
    if (flags & 8 != 0) t += 4; // VBR scale
    if (t + 24 > o + frameSize || t + 24 > b.length || b[t] == 0) {
      return (0, 0); // no LAME extension: keep everything
    }
    t += 21;
    final encoderDelay = (b[t] << 4) | (b[t + 1] >> 4);
    final encoderPadding = ((b[t + 1] & 0xF) << 8) | b[t + 2];
    return (
      encoderDelay + _decoderDelay,
      math.max(0, encoderPadding - _decoderDelay),
    );
  }

  /// mp3d_match_frame
  bool _matchFrame(Uint8List b, int o, int mp3Bytes, int frameBytes) {
    var i = 0;
    for (var nmatch = 0; nmatch < _maxFrameSyncMatches; nmatch++) {
      i += _hdrFrameBytes(b, o + i, frameBytes) + _hdrPadding(b, o + i);
      if (i + _hdrSize > mp3Bytes) return nmatch > 0;
      if (!_hdrCompare(b, o, b, o + i)) return false;
    }
    return true;
  }

  /// mp3d_find_frame: returns (offset from [o], frame bytes incl. padding).
  (int, int) _findFrame(Uint8List b, int o, int mp3Bytes) {
    for (var i = 0; i < mp3Bytes - _hdrSize; i++) {
      final p = o + i;
      if (!_hdrValid(b, p)) continue;
      var frameBytes = _hdrFrameBytes(b, p, _freeFormatBytes);
      var frameAndPadding = frameBytes + _hdrPadding(b, p);
      for (var k = _hdrSize;
          frameBytes == 0 &&
              k < _maxFreeFormatFrameSize &&
              i + 2 * k < mp3Bytes - _hdrSize;
          k++) {
        if (_hdrCompare(b, p, b, p + k)) {
          final fb = k - _hdrPadding(b, p);
          final nextfb = fb + _hdrPadding(b, p + k);
          if (i + k + nextfb + _hdrSize > mp3Bytes ||
              !_hdrCompare(b, p, b, p + k + nextfb)) {
            continue;
          }
          frameAndPadding = k;
          frameBytes = fb;
          _freeFormatBytes = fb;
        }
      }
      if ((frameBytes != 0 &&
              i + frameAndPadding <= mp3Bytes &&
              _matchFrame(b, p, mp3Bytes - i, frameBytes)) ||
          (i == 0 && frameAndPadding == mp3Bytes)) {
        return (i, frameAndPadding);
      }
      _freeFormatBytes = 0;
    }
    return (mp3Bytes, 0);
  }

  /// mp3dec_decode_frame: decodes one frame into [_pcm] (interleaved) and
  /// returns the samples per channel.
  int _decodeFrame(Uint8List mp3, int o, int mp3Bytes, _FrameInfo info) {
    var i = 0;
    var frameSize = 0;
    if (mp3Bytes > 4 && _header[0] == 0xff && _hdrCompare(_header, 0, mp3, o)) {
      frameSize =
          _hdrFrameBytes(mp3, o, _freeFormatBytes) + _hdrPadding(mp3, o);
      if (frameSize != mp3Bytes &&
          (frameSize + _hdrSize > mp3Bytes ||
              !_hdrCompare(mp3, o, mp3, o + frameSize))) {
        frameSize = 0;
      }
    }
    if (frameSize == 0) {
      _resetState();
      final found = _findFrame(mp3, o, mp3Bytes);
      i = found.$1;
      frameSize = found.$2;
      if (frameSize == 0 || i + frameSize > mp3Bytes) {
        info.frameBytes = i;
        return 0;
      }
    }

    final hdr = o + i;
    _header.setRange(0, 4, mp3, hdr);
    info.frameBytes = i + frameSize;
    info.frameOffset = i;
    info.channels = _isMono(mp3, hdr) ? 1 : 2;
    info.hz = _hdrSampleRateHz(mp3, hdr);
    info.layer = 4 - _getLayer(mp3, hdr);
    info.bitrateKbps = _hdrBitrateKbps(mp3, hdr);
    if (info.layer != 3) {
      throw FormatException('MPEG layer ${info.layer} is not supported.');
    }

    final bsFrame = _Bs(mp3, hdr + _hdrSize, frameSize - _hdrSize);
    if (_isCrc(mp3, hdr)) bsFrame.getBits(16);

    final mainDataBegin = _readSideInfo(bsFrame, _grInfo, mp3, hdr);
    if (mainDataBegin < 0 || bsFrame.pos > bsFrame.limit) {
      _header[0] = 0; // mp3dec_init
      return 0;
    }
    final success = _restoreReservoir(bsFrame, mainDataBegin);
    if (success) {
      final granules = _testMpeg1(mp3, hdr) ? 2 : 1;
      for (var igr = 0; igr < granules; igr++) {
        _grbuf.fillRange(0, 2 * 576, 0);
        _l3Decode(igr * info.channels, info.channels);
        _synthGranule(18, info.channels, igr * 576 * info.channels);
      }
    }
    _saveReservoir();
    return success ? _hdrFrameSamples(_header, 0) : 0;
  }

  // --- Side info and scale factors -----------------------------------------------

  /// L3_read_side_info: returns main_data_begin, or −1 if corrupt.
  static int _readSideInfo(_Bs bs, List<_GrInfo> grInfo, Uint8List h, int o) {
    var scfsi = 0;
    int mainDataBegin;
    var part23Sum = 0;
    var srIdx = _getMySampleRate(h, o);
    srIdx -= srIdx != 0 ? 1 : 0;
    final mono = _isMono(h, o);
    final mpeg1 = _testMpeg1(h, o);
    var grCount = mono ? 1 : 2;

    if (mpeg1) {
      grCount *= 2;
      mainDataBegin = bs.getBits(9);
      scfsi = bs.getBits(7 + grCount);
    } else {
      mainDataBegin = bs.getBits(8 + grCount) >> grCount;
    }

    var g = 0;
    do {
      final gr = grInfo[g];
      if (mono) scfsi <<= 4;
      gr.part23Length = bs.getBits(12);
      part23Sum += gr.part23Length;
      gr.bigValues = bs.getBits(9);
      if (gr.bigValues > 288) return -1;
      gr.globalGain = bs.getBits(8);
      gr.scalefacCompress = bs.getBits(mpeg1 ? 4 : 9);
      gr.sfbTab = scfLong;
      gr.sfbOff = srIdx * 23;
      gr.nLongSfb = 22;
      gr.nShortSfb = 0;
      int tables;
      if (bs.getBits(1) != 0) {
        gr.blockType = bs.getBits(2);
        if (gr.blockType == 0) return -1;
        gr.mixedBlockFlag = bs.getBits(1);
        gr.regionCount[0] = 7;
        gr.regionCount[1] = 255;
        if (gr.blockType == _shortBlockType) {
          scfsi &= 0x0F0F;
          if (gr.mixedBlockFlag == 0) {
            gr.regionCount[0] = 8;
            gr.sfbTab = scfShort;
            gr.sfbOff = srIdx * 40;
            gr.nLongSfb = 0;
            gr.nShortSfb = 39;
          } else {
            gr.sfbTab = scfMixed;
            gr.sfbOff = srIdx * 40;
            gr.nLongSfb = mpeg1 ? 8 : 6;
            gr.nShortSfb = 30;
          }
        }
        tables = bs.getBits(10);
        tables <<= 5;
        gr.subblockGain[0] = bs.getBits(3);
        gr.subblockGain[1] = bs.getBits(3);
        gr.subblockGain[2] = bs.getBits(3);
      } else {
        gr.blockType = 0;
        gr.mixedBlockFlag = 0;
        tables = bs.getBits(15);
        gr.regionCount[0] = bs.getBits(4);
        gr.regionCount[1] = bs.getBits(3);
        gr.regionCount[2] = 255;
      }
      gr.tableSelect[0] = tables >> 10;
      gr.tableSelect[1] = (tables >> 5) & 31;
      gr.tableSelect[2] = tables & 31;
      gr.preflag = mpeg1 ? bs.getBits(1) : (gr.scalefacCompress >= 500 ? 1 : 0);
      gr.scalefacScale = bs.getBits(1);
      gr.count1Table = bs.getBits(1);
      gr.scfsi = (scfsi >> 12) & 15;
      scfsi <<= 4;
      g++;
    } while (--grCount > 0);

    if (part23Sum + bs.pos > bs.limit + mainDataBegin * 8) return -1;
    return mainDataBegin;
  }

  /// L3_read_scalefactors
  void _readScalefactors(
    Uint8List scf,
    int istOff,
    Uint8List partitions,
    int partOff,
    int scfsi,
  ) {
    var s = 0;
    var ist = istOff;
    for (var i = 0; i < 4 && partitions[partOff + i] != 0; i++, scfsi *= 2) {
      final cnt = partitions[partOff + i];
      if (scfsi & 8 != 0) {
        for (var k = 0; k < cnt; k++) {
          scf[s + k] = _istPos[ist + k];
        }
      } else {
        final bits = _scfSize[i];
        if (bits == 0) {
          for (var k = 0; k < cnt; k++) {
            scf[s + k] = 0;
            _istPos[ist + k] = 0;
          }
        } else {
          final maxScf = scfsi < 0 ? (1 << bits) - 1 : -1;
          for (var k = 0; k < cnt; k++) {
            final v = _bs.getBits(bits);
            _istPos[ist + k] = v == maxScf ? 255 : v;
            scf[s + k] = v;
          }
        }
      }
      ist += cnt;
      s += cnt;
    }
    scf[s] = 0;
    scf[s + 1] = 0;
    scf[s + 2] = 0;
  }

  /// L3_decode_scalefactors
  void _decodeScalefactors(_GrInfo gr, int ch) {
    final h = _header;
    final row = (gr.nShortSfb != 0 ? 1 : 0) + (gr.nLongSfb == 0 ? 1 : 0);
    var partOff = row * 28;
    final scfShift = gr.scalefacScale + 1;
    var scfsi = gr.scfsi;
    final iscf = _iscf..fillRange(0, 40, 0);

    if (_testMpeg1(h, 0)) {
      final part = scfcDecode[gr.scalefacCompress];
      _scfSize[1] = _scfSize[0] = part >> 2;
      _scfSize[3] = _scfSize[2] = part & 3;
    } else {
      final ist = _testIStereo(h, 0) && ch != 0 ? 1 : 0;
      var sfc = gr.scalefacCompress >> ist;
      var k = ist * 3 * 4;
      while (sfc >= 0) {
        var modprod = 1;
        for (var i = 3; i >= 0; i--) {
          _scfSize[i] = sfc ~/ modprod % scfMod[k + i];
          modprod *= scfMod[k + i];
        }
        sfc -= modprod;
        k += 4;
      }
      partOff += k;
      scfsi = -16;
    }
    _readScalefactors(iscf, ch * 39, scfPartitions, partOff, scfsi);

    if (gr.nShortSfb != 0) {
      final sh = 3 - scfShift;
      for (var i = 0; i < gr.nShortSfb; i += 3) {
        iscf[gr.nLongSfb + i + 0] += gr.subblockGain[0] << sh;
        iscf[gr.nLongSfb + i + 1] += gr.subblockGain[1] << sh;
        iscf[gr.nLongSfb + i + 2] += gr.subblockGain[2] << sh;
      }
    } else if (gr.preflag != 0) {
      for (var i = 0; i < 10; i++) {
        iscf[11 + i] += preamp[i];
      }
    }

    final gainExp = gr.globalGain +
        _bitsDequantizerOut * 4 -
        210 -
        (_isMsStereo(h, 0) ? 2 : 0);
    final gain = _ldexpQ2(
      (1 << (_maxScfi ~/ 4)).toDouble(),
      _maxScfi - gainExp,
    );
    final n = gr.nLongSfb + gr.nShortSfb;
    for (var i = 0; i < n; i++) {
      _scf[i] = _ldexpQ2(gain, iscf[i] << scfShift);
    }
  }

  // --- Huffman decoding (L3_huffman) -------------------------------------------

  void _huffman(int dstOff, _GrInfo gr, int layer3grLimit) {
    final dst = _grbuf;
    final bs = _bs;
    final buf = bs.buf;
    final tabs = huffTabs;
    final sfbTab = gr.sfbTab;
    var sfb = gr.sfbOff;
    var scfi = 0;
    var d = dstOff;
    var one = 0.0;
    var ireg = 0;
    var bigValCnt = gr.bigValues;

    var next = bs.start + (bs.pos >> 3);
    final base = bs.start;
    var cache =
        ((((buf[next] * 256 + buf[next + 1]) * 256 + buf[next + 2]) * 256 +
                    buf[next + 3]) <<
                (bs.pos & 7)) &
            0xFFFFFFFF;
    var sh = (bs.pos & 7) - 8;
    next += 4;

    while (bigValCnt > 0) {
      final tabNum = gr.tableSelect[ireg];
      var sfbCnt = gr.regionCount[ireg++];
      final codebook = huffTabIndex[tabNum];
      final lb = linbits[tabNum];
      int np;
      do {
        np = sfbTab[sfb++] ~/ 2;
        var pairs = math.min(bigValCnt, np);
        one = _scf[scfi++];
        do {
          var w = 5;
          var leaf = tabs[codebook + (cache >> (32 - w))];
          while (leaf < 0) {
            cache = (cache << w) & 0xFFFFFFFF;
            sh += w;
            // A negative entry packs (subtable offset << 3) | peek width.
            // Bit operators on negative ints differ on the web (operands
            // become unsigned 32-bit), so unpack arithmetically.
            w = leaf % 8;
            leaf = tabs[codebook + (cache >> (32 - w)) - (leaf - w) ~/ 8];
          }
          final codeBits = leaf >> 8;
          cache = (cache << codeBits) & 0xFFFFFFFF;
          sh += codeBits;

          for (var j = 0; j < 2; j++, d++, leaf >>= 4) {
            var lsb = leaf & 0x0F;
            if (lb != 0 && lsb == 15) {
              lsb += cache >> (32 - lb);
              cache = (cache << lb) & 0xFFFFFFFF;
              sh += lb;
              while (sh >= 0) {
                cache |= buf[next++] << sh;
                sh -= 8;
              }
              dst[d] = one * _pow43(lsb) * (cache >= 0x80000000 ? -1 : 1);
            } else {
              dst[d] = pow43[16 + lsb - 16 * (cache >> 31)] * one;
            }
            if (lsb != 0) {
              cache = (cache << 1) & 0xFFFFFFFF;
              sh += 1;
            }
          }
          while (sh >= 0) {
            cache |= buf[next++] << sh;
            sh -= 8;
          }
        } while (--pairs > 0);
      } while ((bigValCnt -= np) > 0 && --sfbCnt >= 0);
    }

    final count1 = gr.count1Table != 0 ? huffTab33 : huffTab32;
    for (var np = 1 - bigValCnt;; d += 4) {
      var leaf = count1[cache >> 28];
      if (leaf & 8 == 0) {
        leaf = count1[
            (leaf >> 3) + (((cache << 4) & 0xFFFFFFFF) >> (32 - (leaf & 3)))];
      }
      final skip = leaf & 7;
      cache = (cache << skip) & 0xFFFFFFFF;
      sh += skip;
      if ((next - base) * 8 - 24 + sh > layer3grLimit) break;

      // RELOAD_SCALEFACTOR
      if (--np == 0) {
        np = sfbTab[sfb++] ~/ 2;
        if (np == 0) break;
        one = _scf[scfi++];
      }
      // DEQ_COUNT1(0), DEQ_COUNT1(1)
      if (leaf & 128 != 0) {
        dst[d] = cache >= 0x80000000 ? -one : one;
        cache = (cache << 1) & 0xFFFFFFFF;
        sh += 1;
      }
      if (leaf & 64 != 0) {
        dst[d + 1] = cache >= 0x80000000 ? -one : one;
        cache = (cache << 1) & 0xFFFFFFFF;
        sh += 1;
      }
      if (--np == 0) {
        np = sfbTab[sfb++] ~/ 2;
        if (np == 0) break;
        one = _scf[scfi++];
      }
      if (leaf & 32 != 0) {
        dst[d + 2] = cache >= 0x80000000 ? -one : one;
        cache = (cache << 1) & 0xFFFFFFFF;
        sh += 1;
      }
      if (leaf & 16 != 0) {
        dst[d + 3] = cache >= 0x80000000 ? -one : one;
        cache = (cache << 1) & 0xFFFFFFFF;
        sh += 1;
      }
      while (sh >= 0) {
        cache |= buf[next++] << sh;
        sh -= 8;
      }
    }
    bs.pos = layer3grLimit;
  }

  // --- Stereo ----------------------------------------------------------------------

  /// L3_midside_stereo (right channel at +576).
  void _midsideStereo(int left, int n) {
    final g = _grbuf;
    for (var i = 0; i < n; i++) {
      final a = g[left + i];
      final b = g[left + 576 + i];
      g[left + i] = a + b;
      g[left + 576 + i] = a - b;
    }
  }

  /// L3_intensity_stereo_band
  void _intensityStereoBand(int left, int n, double kl, double kr) {
    final g = _grbuf;
    for (var i = 0; i < n; i++) {
      g[left + i + 576] = g[left + i] * kr;
      g[left + i] = g[left + i] * kl;
    }
  }

  /// L3_stereo_top_band
  void _stereoTopBand(int right, Uint8List sfb, int sfbOff, int nbands) {
    final g = _grbuf;
    _maxBand[0] = _maxBand[1] = _maxBand[2] = -1;
    for (var i = 0; i < nbands; i++) {
      final width = sfb[sfbOff + i];
      for (var k = 0; k < width; k += 2) {
        if (g[right + k] != 0 || g[right + k + 1] != 0) {
          _maxBand[i % 3] = i;
          break;
        }
      }
      right += width;
    }
  }

  /// L3_stereo_process
  void _stereoProcess(int istOff, Uint8List sfb, int sfbOff, int mpeg2Sh) {
    final h = _header;
    final mpeg1 = _testMpeg1(h, 0);
    final ms = _testMsStereo(h, 0);
    final maxPos = mpeg1 ? 7 : 64;
    var left = 0;
    for (var i = 0; sfb[sfbOff + i] != 0; i++) {
      final width = sfb[sfbOff + i];
      final ipos = _istPos[istOff + i];
      if (i > _maxBand[i % 3] && ipos < maxPos) {
        final s = ms ? 1.41421356 : 1.0;
        double kl, kr;
        if (mpeg1) {
          kl = isPan[2 * ipos];
          kr = isPan[2 * ipos + 1];
        } else {
          kl = 1;
          kr = _ldexpQ2(1, ((ipos + 1) >> 1) << mpeg2Sh);
          if (ipos & 1 != 0) {
            kl = kr;
            kr = 1;
          }
        }
        _intensityStereoBand(left, width, kl * s, kr * s);
      } else if (ms) {
        _midsideStereo(left, width);
      }
      left += width;
    }
  }

  /// L3_intensity_stereo
  void _intensityStereo(int grIndex) {
    final gr = _grInfo[grIndex];
    const istOff = 39; // ist_pos[1]
    final nSfb = gr.nLongSfb + gr.nShortSfb;
    final maxBlocks = gr.nShortSfb != 0 ? 3 : 1;
    _stereoTopBand(576, gr.sfbTab, gr.sfbOff, nSfb);
    if (gr.nLongSfb != 0) {
      final m = math.max(math.max(_maxBand[0], _maxBand[1]), _maxBand[2]);
      _maxBand[0] = _maxBand[1] = _maxBand[2] = m;
    }
    final defaultPos = _testMpeg1(_header, 0) ? 3 : 0;
    for (var i = 0; i < maxBlocks; i++) {
      final itop = nSfb - maxBlocks + i;
      final prev = itop - maxBlocks;
      _istPos[istOff + itop] =
          _maxBand[i] >= prev ? defaultPos : _istPos[istOff + prev];
    }
    _stereoProcess(
      istOff,
      gr.sfbTab,
      gr.sfbOff,
      _grInfo[grIndex + 1].scalefacCompress & 1,
    );
  }

  // --- Reorder, antialias, IMDCT -------------------------------------------------

  /// L3_reorder
  void _reorder(int grOff, Uint8List sfb, int sfbOff) {
    final g = _grbuf;
    final tmp = _reorderScratch;
    var src = grOff;
    var dst = 0;
    for (var len = sfb[sfbOff]; len != 0; len = sfb[sfbOff]) {
      for (var i = 0; i < len; i++, src++) {
        tmp[dst++] = g[src];
        tmp[dst++] = g[src + len];
        tmp[dst++] = g[src + 2 * len];
      }
      sfbOff += 3;
      src += 2 * len;
    }
    for (var i = 0; i < dst; i++) {
      g[grOff + i] = tmp[i];
    }
  }

  /// L3_antialias
  void _antialias(int off, int nbands) {
    final g = _grbuf;
    for (; nbands > 0; nbands--, off += 18) {
      for (var i = 0; i < 8; i++) {
        final u = g[off + 18 + i];
        final d = g[off + 17 - i];
        g[off + 18 + i] = u * antialias[i] - d * antialias[8 + i];
        g[off + 17 - i] = u * antialias[8 + i] + d * antialias[i];
      }
    }
  }

  final Float64List _co = Float64List(9);
  final Float64List _si = Float64List(9);

  /// L3_dct3_9
  static void _dct3x9(Float64List y) {
    var s0 = y[0], s2 = y[2], s4 = y[4], s6 = y[6], s8 = y[8];
    var t0 = s0 + s6 * 0.5;
    s0 -= s6;
    var t4 = (s4 + s2) * 0.93969262;
    var t2 = (s8 + s2) * 0.76604444;
    s6 = (s4 - s8) * 0.17364818;
    s4 += s8 - s2;

    s2 = s0 - s4 * 0.5;
    y[4] = s4 + s0;
    s8 = t0 - t2 + s6;
    s0 = t0 - t4 + t2;
    s4 = t0 + t4 - s6;

    var s1 = y[1], s3 = y[3], s5 = y[5], s7 = y[7];

    s3 *= 0.86602540;
    t0 = (s5 + s1) * 0.98480775;
    t4 = (s5 - s7) * 0.34202014;
    t2 = (s1 + s7) * 0.64278761;
    s1 = (s1 - s5 - s7) * 0.86602540;

    s5 = t0 - s3 - t2;
    s7 = t4 - s3 - t0;
    s3 = t4 + s3 - t2;

    y[0] = s4 - s7;
    y[1] = s2 + s1;
    y[2] = s0 - s3;
    y[3] = s8 + s5;
    y[5] = s8 - s5;
    y[6] = s0 + s3;
    y[7] = s2 - s1;
    y[8] = s4 + s7;
  }

  /// L3_imdct36. [window] is row [windowRow] of mdctWindow.
  void _imdct36(int g0, int ov0, int windowRow, int nbands) {
    final g = _grbuf;
    final ov = _mdctOverlap;
    final co = _co;
    final si = _si;
    final w = windowRow * 18;
    for (var j = 0; j < nbands; j++) {
      final gb = g0 + j * 18;
      final o = ov0 + j * 9;
      co[0] = -g[gb + 0];
      si[0] = g[gb + 17];
      for (var i = 0; i < 4; i++) {
        si[8 - 2 * i] = g[gb + 4 * i + 1] - g[gb + 4 * i + 2];
        co[1 + 2 * i] = g[gb + 4 * i + 1] + g[gb + 4 * i + 2];
        si[7 - 2 * i] = g[gb + 4 * i + 4] - g[gb + 4 * i + 3];
        co[2 + 2 * i] = -(g[gb + 4 * i + 3] + g[gb + 4 * i + 4]);
      }
      _dct3x9(co);
      _dct3x9(si);

      si[1] = -si[1];
      si[3] = -si[3];
      si[5] = -si[5];
      si[7] = -si[7];

      for (var i = 0; i < 9; i++) {
        final ovl = ov[o + i];
        final sum = co[i] * twid9[9 + i] + si[i] * twid9[i];
        ov[o + i] = co[i] * twid9[i] - si[i] * twid9[9 + i];
        g[gb + i] = ovl * mdctWindow[w + i] - sum * mdctWindow[w + 9 + i];
        g[gb + 17 - i] = ovl * mdctWindow[w + 9 + i] + sum * mdctWindow[w + i];
      }
    }
  }

  /// L3_idct3 into [dst] at [d].
  static void _idct3(double x0, double x1, double x2, Float64List dst, int d) {
    final m1 = x1 * 0.86602540;
    final a1 = x0 - x2 * 0.5;
    dst[d + 1] = x0 + x2;
    dst[d + 0] = a1 + m1;
    dst[d + 2] = a1 - m1;
  }

  final Float64List _co3 = Float64List(3);
  final Float64List _si3 = Float64List(3);

  /// L3_imdct12: reads x[0, 3, …, 15] from [x] at [xo], writes 6 values to
  /// [dst] at [d], updates the overlap at [ovOff].
  void _imdct12(Float64List x, int xo, Float64List dst, int d, int ovOff) {
    final ov = _mdctOverlap;
    final co = _co3;
    final si = _si3;
    _idct3(-x[xo], x[xo + 6] + x[xo + 3], x[xo + 12] + x[xo + 9], co, 0);
    _idct3(x[xo + 15], x[xo + 12] - x[xo + 9], x[xo + 6] - x[xo + 3], si, 0);
    si[1] = -si[1];
    for (var i = 0; i < 3; i++) {
      final ovl = ov[ovOff + i];
      final sum = co[i] * twid3[3 + i] + si[i] * twid3[i];
      ov[ovOff + i] = co[i] * twid3[i] - si[i] * twid3[3 + i];
      dst[d + i] = ovl * twid3[2 - i] - sum * twid3[5 - i];
      dst[d + 5 - i] = ovl * twid3[5 - i] + sum * twid3[2 - i];
    }
  }

  final Float64List _tmp18 = Float64List(18);

  /// L3_imdct_short
  void _imdctShort(int g0, int ov0, int nbands) {
    final g = _grbuf;
    final ov = _mdctOverlap;
    final tmp = _tmp18;
    for (; nbands > 0; nbands--, ov0 += 9, g0 += 18) {
      for (var i = 0; i < 18; i++) {
        tmp[i] = g[g0 + i];
      }
      for (var i = 0; i < 6; i++) {
        g[g0 + i] = ov[ov0 + i];
      }
      _imdct12(tmp, 0, g, g0 + 6, ov0 + 6);
      _imdct12(tmp, 1, g, g0 + 12, ov0 + 6);
      _imdct12(tmp, 2, ov, ov0, ov0 + 6);
    }
  }

  /// L3_change_sign
  void _changeSign(int g0) {
    final g = _grbuf;
    var p = g0 + 18;
    for (var b = 0; b < 32; b += 2, p += 36) {
      for (var i = 1; i < 18; i += 2) {
        g[p + i] = -g[p + i];
      }
    }
  }

  /// L3_imdct_gr
  void _imdctGr(int g0, int ov0, int blockType, int nLongBands) {
    if (nLongBands != 0) {
      _imdct36(g0, ov0, 0, nLongBands);
      g0 += 18 * nLongBands;
      ov0 += 9 * nLongBands;
    }
    if (blockType == _shortBlockType) {
      _imdctShort(g0, ov0, 32 - nLongBands);
    } else {
      _imdct36(g0, ov0, blockType == _stopBlockType ? 1 : 0, 32 - nLongBands);
    }
  }

  // --- Bit reservoir ---------------------------------------------------------------

  /// L3_save_reservoir
  void _saveReservoir() {
    var pos = (_bs.pos + 7) ~/ 8;
    var remains = _bs.limit ~/ 8 - pos;
    if (remains > _maxBitReservoirBytes) {
      pos += remains - _maxBitReservoirBytes;
      remains = _maxBitReservoirBytes;
    }
    if (remains > 0) {
      _reservBuf.setRange(0, remains, _maindata, pos);
    }
    _reserv = math.max(0, remains);
  }

  /// L3_restore_reservoir
  bool _restoreReservoir(_Bs bs, int mainDataBegin) {
    final frameBytes = (bs.limit - bs.pos) ~/ 8;
    final bytesHave = math.min(_reserv, mainDataBegin);
    _maindata.setRange(
      0,
      bytesHave,
      _reservBuf,
      math.max(0, _reserv - mainDataBegin),
    );
    _maindata.setRange(
      bytesHave,
      bytesHave + frameBytes,
      bs.buf,
      bs.start + (bs.pos >> 3),
    );
    _maindata.fillRange(
      bytesHave + frameBytes,
      math.min(_maindata.length, bytesHave + frameBytes + 16),
      0,
    );
    _bs.init(_maindata, 0, bytesHave + frameBytes);
    return _reserv >= mainDataBegin;
  }

  /// L3_decode for the granule whose channel-0 info is [_grInfo][grIndex].
  void _l3Decode(int grIndex, int nch) {
    for (var ch = 0; ch < nch; ch++) {
      final gr = _grInfo[grIndex + ch];
      final limit = _bs.pos + gr.part23Length;
      _decodeScalefactors(gr, ch);
      _huffman(ch * 576, gr, limit);
    }

    if (_testIStereo(_header, 0)) {
      _intensityStereo(grIndex);
    } else if (_isMsStereo(_header, 0)) {
      _midsideStereo(0, 576);
    }

    for (var ch = 0; ch < nch; ch++) {
      final gr = _grInfo[grIndex + ch];
      final g0 = ch * 576;
      var aaBands = 31;
      final nLongBands = (gr.mixedBlockFlag != 0 ? 2 : 0) <<
          (_getMySampleRate(_header, 0) == 2 ? 1 : 0);
      if (gr.nShortSfb != 0) {
        aaBands = nLongBands - 1;
        _reorder(g0 + nLongBands * 18, gr.sfbTab, gr.sfbOff + gr.nLongSfb);
      }
      _antialias(g0, aaBands);
      _imdctGr(g0, ch * 9 * 32, gr.blockType, nLongBands);
      _changeSign(g0);
    }
  }

  // --- Synthesis filterbank --------------------------------------------------------

  final Float64List _t = Float64List(4 * 8);

  /// mp3d_DCT_II on the 32 subbands of each of the first [n] time slots.
  void _dctII(int g0, int n) {
    final g = _grbuf;
    final t = _t;
    for (var k = 0; k < n; k++) {
      final y0 = g0 + k;
      for (var i = 0; i < 8; i++) {
        final x0 = g[y0 + i * 18];
        final x1 = g[y0 + (15 - i) * 18];
        final x2 = g[y0 + (16 + i) * 18];
        final x3 = g[y0 + (31 - i) * 18];
        final t0 = x0 + x3;
        final t1 = x1 + x2;
        final t2 = (x1 - x2) * dctSec[3 * i + 0];
        final t3 = (x0 - x3) * dctSec[3 * i + 1];
        t[i] = t0 + t1;
        t[8 + i] = (t0 - t1) * dctSec[3 * i + 2];
        t[16 + i] = t3 + t2;
        t[24 + i] = (t3 - t2) * dctSec[3 * i + 2];
      }
      for (var x = 0; x < 32; x += 8) {
        var x0 = t[x], x1 = t[x + 1], x2 = t[x + 2], x3 = t[x + 3];
        var x4 = t[x + 4], x5 = t[x + 5], x6 = t[x + 6], x7 = t[x + 7];
        var xt = x0 - x7;
        x0 += x7;
        x7 = x1 - x6;
        x1 += x6;
        x6 = x2 - x5;
        x2 += x5;
        x5 = x3 - x4;
        x3 += x4;
        x4 = x0 - x3;
        x0 += x3;
        x3 = x1 - x2;
        x1 += x2;
        t[x] = x0 + x1;
        t[x + 4] = (x0 - x1) * 0.70710677;
        x5 = x5 + x6;
        x6 = (x6 + x7) * 0.70710677;
        x7 = x7 + xt;
        x3 = (x3 + x4) * 0.70710677;
        x5 -= x7 * 0.198912367; // rotate by PI/8
        x7 += x5 * 0.382683432;
        x5 -= x7 * 0.198912367;
        x0 = xt - x6;
        xt += x6;
        t[x + 1] = (xt + x7) * 0.50979561;
        t[x + 2] = (x4 + x3) * 0.54119611;
        t[x + 3] = (x0 - x5) * 0.60134488;
        t[x + 5] = (x0 + x5) * 0.89997619;
        t[x + 6] = (x4 - x3) * 1.30656302;
        t[x + 7] = (xt - x7) * 2.56291556;
      }
      var y = y0;
      for (var i = 0; i < 7; i++, y += 4 * 18) {
        g[y + 0 * 18] = t[i];
        g[y + 1 * 18] = t[16 + i] + t[24 + i] + t[24 + i + 1];
        g[y + 2 * 18] = t[8 + i] + t[8 + i + 1];
        g[y + 3 * 18] = t[16 + i + 1] + t[24 + i] + t[24 + i + 1];
      }
      g[y + 0 * 18] = t[7];
      g[y + 1 * 18] = t[16 + 7] + t[24 + 7];
      g[y + 2 * 18] = t[8 + 7];
      g[y + 3 * 18] = t[24 + 7];
    }
  }

  static const double _pcmScale = 1 / 32768;

  /// mp3d_synth_pair: writes pcm[p] and pcm[p + 16·nch] from z at [z].
  void _synthPair(int p, int nch, int z) {
    final l = _syn;
    final pcm = _pcm;
    var a = (l[z + 14 * 64] - l[z]) * 29;
    a += (l[z + 1 * 64] + l[z + 13 * 64]) * 213;
    a += (l[z + 12 * 64] - l[z + 2 * 64]) * 459;
    a += (l[z + 3 * 64] + l[z + 11 * 64]) * 2037;
    a += (l[z + 10 * 64] - l[z + 4 * 64]) * 5153;
    a += (l[z + 5 * 64] + l[z + 9 * 64]) * 6574;
    a += (l[z + 8 * 64] - l[z + 6 * 64]) * 37489;
    a += l[z + 7 * 64] * 75038;
    pcm[p] = a * _pcmScale;

    z += 2;
    a = l[z + 14 * 64] * 104;
    a += l[z + 12 * 64] * 1567;
    a += l[z + 10 * 64] * 9727;
    a += l[z + 8 * 64] * 64019;
    a += l[z + 6 * 64] * -9975;
    a += l[z + 4 * 64] * -45;
    a += l[z + 2 * 64] * 146;
    a += l[z + 0 * 64] * -5;
    pcm[p + 16 * nch] = a * _pcmScale;
  }

  final Float64List _a = Float64List(4);
  final Float64List _b = Float64List(4);

  /// mp3d_synth: two time slots starting at grbuf[xl]; output at pcm[dstl];
  /// history in syn[lins…].
  void _synth(int xl, int dstl, int nch, int lins) {
    final g = _grbuf;
    final l = _syn;
    final pcm = _pcm;
    final xr = xl + 576 * (nch - 1);
    final dstr = dstl + (nch - 1);
    final zlin = lins + 15 * 64;
    final a = _a;
    final b = _b;
    // For mono both "channels" read the same data and left overwrites right,
    // so only the left lanes (0 and 2) are computed.
    final lanes = nch == 1 ? 2 : 1;

    l[zlin + 4 * 15] = g[xl + 18 * 16];
    l[zlin + 4 * 15 + 1] = g[xr + 18 * 16];
    l[zlin + 4 * 15 + 2] = g[xl];
    l[zlin + 4 * 15 + 3] = g[xr];

    l[zlin + 4 * 31] = g[xl + 1 + 18 * 16];
    l[zlin + 4 * 31 + 1] = g[xr + 1 + 18 * 16];
    l[zlin + 4 * 31 + 2] = g[xl + 1];
    l[zlin + 4 * 31 + 3] = g[xr + 1];

    if (nch == 2) {
      _synthPair(dstr, nch, lins + 4 * 15 + 1);
      _synthPair(dstr + 32 * nch, nch, lins + 4 * 15 + 64 + 1);
    }
    _synthPair(dstl, nch, lins + 4 * 15);
    _synthPair(dstl + 32 * nch, nch, lins + 4 * 15 + 64);

    var w = 0;
    for (var i = 14; i >= 0; i--) {
      l[zlin + 4 * i] = g[xl + 18 * (31 - i)];
      l[zlin + 4 * i + 1] = g[xr + 18 * (31 - i)];
      l[zlin + 4 * i + 2] = g[xl + 1 + 18 * (31 - i)];
      l[zlin + 4 * i + 3] = g[xr + 1 + 18 * (31 - i)];
      l[zlin + 4 * (i + 16)] = g[xl + 1 + 18 * (1 + i)];
      l[zlin + 4 * (i + 16) + 1] = g[xr + 1 + 18 * (1 + i)];
      l[zlin + 4 * (i - 16) + 2] = g[xl + 18 * (1 + i)];
      l[zlin + 4 * (i - 16) + 3] = g[xr + 18 * (1 + i)];

      // S0(0) S2(1) S1(2) S2(3) S1(4) S2(5) S1(6) S2(7)
      for (var k = 0; k < 8; k++) {
        final w0 = synthWindow[w++];
        final w1 = synthWindow[w++];
        final vz = zlin + 4 * i - k * 64;
        final vy = zlin + 4 * i - (15 - k) * 64;
        for (var j = 0; j < 4; j += lanes) {
          final z = l[vz + j];
          final y = l[vy + j];
          if (k == 0) {
            b[j] = z * w1 + y * w0;
            a[j] = z * w0 - y * w1;
          } else if (k.isOdd) {
            b[j] += z * w1 + y * w0;
            a[j] += y * w1 - z * w0;
          } else {
            b[j] += z * w1 + y * w0;
            a[j] += z * w0 - y * w1;
          }
        }
      }

      if (nch == 2) {
        pcm[dstr + (15 - i) * nch] = a[1] * _pcmScale;
        pcm[dstr + (17 + i) * nch] = b[1] * _pcmScale;
        pcm[dstr + (47 - i) * nch] = a[3] * _pcmScale;
        pcm[dstr + (49 + i) * nch] = b[3] * _pcmScale;
      }
      pcm[dstl + (15 - i) * nch] = a[0] * _pcmScale;
      pcm[dstl + (17 + i) * nch] = b[0] * _pcmScale;
      pcm[dstl + (47 - i) * nch] = a[2] * _pcmScale;
      pcm[dstl + (49 + i) * nch] = b[2] * _pcmScale;
    }
  }

  /// mp3d_synth_granule: 18 time slots of 32 subbands → 576 samples per
  /// channel at pcm[pcmOff].
  void _synthGranule(int nbands, int nch, int pcmOff) {
    for (var ch = 0; ch < nch; ch++) {
      _dctII(576 * ch, nbands);
    }
    _syn.setRange(0, 15 * 64, _qmfState);
    for (var i = 0; i < nbands; i += 2) {
      _synth(i, pcmOff + 32 * nch * i, nch, i * 64);
    }
    if (nch == 1) {
      for (var i = 0; i < 15 * 64; i += 2) {
        _qmfState[i] = _syn[nbands * 64 + i];
      }
    } else {
      _qmfState.setRange(0, 15 * 64, _syn, nbands * 64);
    }
  }
}

/// Append-only float buffer.
class _GrowableFloats {
  _GrowableFloats(int capacity) : _data = Float32List(capacity);

  Float32List _data;
  int length = 0;

  void addStrided(Float32List src, int offset, int stride, int count) {
    if (length + count > _data.length) {
      final grown = Float32List(math.max(_data.length * 2, length + count));
      grown.setRange(0, length, _data);
      _data = grown;
    }
    for (var i = 0, s = offset; i < count; i++, s += stride) {
      _data[length + i] = src[s];
    }
    length += count;
  }

  Float32List view(int start, int end) =>
      Float32List.sublistView(_data, start, end);
}
