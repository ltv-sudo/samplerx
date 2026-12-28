import 'dart:math' as math;
import 'dart:typed_data';

import '../dsp/resampler.dart';
import '../envelope.dart';
import '../sample.dart';
import '../zone.dart';

/// One sounding note of one sample (internal to the renderer).
final class Voice {
  /// Creates a voice that starts at output frame [startFrame].
  Voice({
    required this.sample,
    required this.zone,
    required this.startFrame,
    required int? noteOffFrame,
    required double rate,
    required Envelope envelope,
    required int outputSampleRate,
    required double declickSeconds,
    required double gain,
    required double pan,
    required Interpolation quality,
    required this.order,
    ResampledSource? cache,
    int skipFrames = 0,
    double fineRate = 1.0,
  })  : _cache = cache,
        _data = cache != null ? cache.channels : sample.playbackBuffer.channels,
        _rate = fineRate != 1.0 ? fineRate : (cache != null ? 1.0 : rate),
        _pos = cache != null ? 0.0 : sample.startFrame.toDouble(),
        _end = cache != null ? cache.length : sample.endFrame,
        _fine = fineRate != 1.0,
        _noteOff = noteOffFrame ?? -1,
        _env = EnvelopeGenerator(envelope, outputSampleRate,
            minReleaseSeconds: declickSeconds),
        _declick = math.max(1, (declickSeconds * outputSampleRate).round()),
        _interp = Interpolator(quality),
        _fast = fineRate == 1.0 && (cache != null || rate == 1.0) {
    assert(!_fine || cache != null || rate == 1.0,
        'the fine step reads audio already at the output rate');
    final l = sample.loop;
    if (cache == null && l != null && l.mode != SampleLoopMode.none) {
      _looping = true;
      _loopMode = l.mode;
      _loopStart = l.startFrame;
      _loopEnd = l.endFrame;
    }
    if (skipFrames > 0) {
      // The beginning was trimmed (its lead-in did not fit before time 0).
      _pos += skipFrames * _rate;
      if (_looping && _pos >= _loopEnd) {
        _pos = _loopStart + (_pos - _loopEnd) % (_loopEnd - _loopStart);
      }
    }
    // Starting inside the audio (offset > 0) gets a declick fade-in.
    _startRamp = sample.startFrame > 0 || skipFrames > 0 ? _declick : 0;
    // Constant-power pan with unity gain at centre (each side capped at 1).
    final theta = (pan.clamp(-1.0, 1.0) + 1) * math.pi / 4;
    _gainL = gain * math.min(1.0, math.sqrt2 * math.cos(theta));
    _gainR = gain * math.min(1.0, math.sqrt2 * math.sin(theta));
    _gainMono = gain;
  }

  /// The sample being played.
  final Sample sample;

  /// The zone that triggered it.
  final SampleZone zone;

  /// Output frame of note-on.
  final int startFrame;

  /// Monotonic creation order (for voice stealing: lowest = oldest).
  final int order;

  final ResampledSource? _cache;
  List<Float32List> _data;
  final double _rate;
  double _pos;
  final int _end;
  final int _noteOff;
  final EnvelopeGenerator _env;
  final int _declick;
  final Interpolator _interp;
  final bool _fast;
  final bool _fine;
  bool _looping = false;
  SampleLoopMode _loopMode = SampleLoopMode.none;
  int _loopStart = 0, _loopEnd = 0;
  int _startRamp = 0;
  int _rampPos = 0;
  late final double _gainL, _gainR, _gainMono;
  bool _done = false;

  // Fine-step scratch. Plain Float64Lists that only this class creates, so
  // the compiler can access them directly (no typed-data dispatch).
  Float64List _fineL = Float64List(0);
  Float64List _fineR = Float64List(0);
  Float64List _window = Float64List(0);

  // Computes the next [n] frames of the fine step (reading [data] at
  // `_pos`, `_pos + _rate`, …) into [_fineL] / [_fineR], in tight loops.
  void _fillFine(List<Float32List> data, int n) {
    if (_fineL.length < n) {
      _fineL = Float64List(n);
      _fineR = Float64List(n);
    }
    const taps = FineInterpolator.taps;
    const first = FineInterpolator.firstOffset;
    const phases = FineInterpolator.phases;
    final ft = FineInterpolator.table;
    final end = _end;
    final rate = _rate;
    final lo = _pos.toInt() + first;
    final hi = (_pos + (n - 1) * rate).toInt() + first + taps + 1;
    final width = hi - lo;
    if (_window.length < width) _window = Float64List(width + 64);
    final win = _window;
    for (var c = 0; c < data.length && c < 2; c++) {
      // Copy the source window once (zero outside the playable range).
      final src = data[c];
      final a = math.max(lo, 0), b = math.min(hi, end);
      for (var i = lo; i < a; i++) {
        win[i - lo] = 0;
      }
      for (var i = a; i < b; i++) {
        win[i - lo] = src[i];
      }
      for (var i = math.max(b, lo); i < hi; i++) {
        win[i - lo] = 0;
      }
      final dst = c == 0 ? _fineL : _fineR;
      var pos = _pos;
      for (var k = 0; k < n; k++) {
        final i0 = pos.toInt();
        final row = ((pos - i0) * phases + 0.5).toInt() * taps;
        final s = i0 + first - lo;
        var acc = 0.0;
        for (var t = 0; t < taps; t++) {
          acc += ft[row + t] * win[s + t];
        }
        dst[k] = acc;
        pos += rate;
      }
    }
  }

  /// Whether the voice has finished and can be discarded.
  bool get done => _done;

  /// Whether the voice is fading/releasing (lower priority when stealing).
  bool get releasing => _env.releasing;

  /// Fades the voice out over [frames] frames (choke / stealing / render end).
  void kill(int frames) => _env.forceRelease(frames);

  /// Mixes frames `[from, to)` (absolute output frames) into [out].
  /// Returns the last output frame written + 1 (or [from] if none).
  int render(List<Float32List> out, int from, int to) {
    if (!_fine) return _render(out, from, to);
    // The fine step is computed in short blocks that stay in the CPU cache.
    var last = from;
    for (var f = from; f < to && !_done; f += _fineBlock) {
      final w = _render(out, f, math.min(to, f + _fineBlock));
      if (w > f) last = w;
    }
    return last;
  }

  static const int _fineBlock = 256;

  int _render(List<Float32List> out, int from, int to) {
    if (_done) return from;
    final cache = _cache;
    if (cache != null) {
      cache.ensure(_fine
          ? (_pos + (to - from) * _rate).toInt() + FineInterpolator.taps + 2
          : _pos.toInt() + (to - from) + 1);
      _data = cache.channels; // may have been reallocated
    }
    final data = _data;
    final srcChannels = data.length;
    final outChannels = out.length;
    final stereoOut = outChannels == 2;
    final l0 = data[0];
    final r0 = srcChannels > 1 ? data[1] : l0;
    final outL = out[0];
    final outR = stereoOut ? out[1] : out[0];
    final gL = stereoOut ? _gainL : _gainMono;
    final gR = stereoOut ? _gainR : _gainMono;
    final monoSrc = srcChannels == 1;
    final env = _env;
    final interp = _interp;
    final w = interp.weights;
    var lastWritten = from;
    if (_fine) _fillFine(data, to - from);
    final fineL = _fineL;
    final fineR = srcChannels > 1 ? _fineR : _fineL;

    for (var f = from; f < to; f++) {
      if (f == _noteOff) {
        env.noteOff();
        if (_loopMode == SampleLoopMode.sustain) _looping = false;
      }
      var e = env.next();
      if (env.finished) {
        _done = true;
        break;
      }
      if (_startRamp > 0 && _rampPos < _startRamp) {
        e *= _rampPos / _startRamp;
        _rampPos++;
      }
      // Declick before a hard sample end (non-looping).
      if (!_looping) {
        final remaining = (_end - _pos) / _rate;
        if (remaining <= 0) {
          _done = true;
          break;
        }
        if (remaining < _declick) e *= remaining / _declick;
      }

      double sl, sr;
      if (_fast) {
        final i = _pos.toInt();
        sl = l0[i];
        sr = r0[i];
      } else if (_fine) {
        final k = f - from;
        sl = fineL[k];
        sr = fineR[k];
      } else {
        final i0 = _pos.floor();
        interp.prepare(_pos - i0, _rate);
        final start = i0 + interp.firstOffset;
        final taps = interp.tapCount;
        sl = 0;
        sr = 0;
        final limit = _looping ? _loopEnd : _end;
        if (start >= 0 && start + taps <= limit) {
          if (monoSrc) {
            for (var t = 0; t < taps; t++) {
              sl += w[t] * l0[start + t];
            }
          } else {
            for (var t = 0; t < taps; t++) {
              final wt = w[t];
              sl += wt * l0[start + t];
              sr += wt * r0[start + t];
            }
          }
        } else {
          for (var t = 0; t < taps; t++) {
            var idx = start + t;
            if (_looping && idx >= _loopEnd) {
              idx = _loopStart + (idx - _loopEnd) % (_loopEnd - _loopStart);
            }
            if (idx < 0 || idx >= _end) continue;
            final wt = w[t];
            sl += wt * l0[idx];
            if (!monoSrc) sr += wt * r0[idx];
          }
        }
        if (monoSrc) sr = sl;
      }

      if (stereoOut) {
        outL[f] += sl * gL * e;
        outR[f] += sr * gR * e;
      } else {
        outL[f] += (monoSrc ? sl : 0.5 * (sl + sr)) * gL * e;
      }
      lastWritten = f + 1;

      _pos += _rate;
      if (_looping && _pos >= _loopEnd) {
        _pos -= _loopEnd - _loopStart;
      }
    }
    return lastWritten;
  }
}

/// Lazily pitch-shifted copy of a non-looping sample at one playback rate,
/// shared by all voices of a render that play the same sample at the same
/// rate (internal). Produces exactly what direct interpolation would.
final class ResampledSource {
  /// Creates a source for [sample] read at [rate] with [quality].
  ResampledSource(Sample sample, this.rate, Interpolation quality)
      : _src = sample.playbackBuffer.channels,
        _start = sample.startFrame,
        _end = sample.endFrame,
        _interp = Interpolator(quality),
        length = ((sample.endFrame - sample.startFrame) / rate).ceil(),
        channels = [
          for (final _ in sample.playbackBuffer.channels) Float32List(0)
        ];

  /// Source frames advanced per output frame.
  final double rate;

  /// Output frames available in total.
  final int length;

  /// Bytes held by [channels].
  int get bytes => channels.length * channels.first.length * 4;

  /// Rendered data (grows on demand; read up to [filled]).
  List<Float32List> channels;

  final List<Float32List> _src;
  final int _start, _end;
  final Interpolator _interp;

  /// Frames computed so far.
  int filled = 0;

  /// Makes sure at least [frames] frames (capped at [length]) are computed.
  void ensure(int frames) {
    final want = math.min(length, frames);
    if (want <= filled) return;
    if (want > channels.first.length) {
      final cap = math.min(
          length, math.max(want, math.max(8192, channels.first.length * 2)));
      channels = [
        for (final c in channels) Float32List(cap)..setRange(0, filled, c),
      ];
    }
    final interp = _interp;
    final w = interp.weights;
    final nCh = _src.length;
    for (var k = filled; k < want; k++) {
      final pos = _start + k * rate;
      final i0 = pos.floor();
      interp.prepare(pos - i0, rate);
      final start = i0 + interp.firstOffset;
      final taps = interp.tapCount;
      for (var c = 0; c < nCh; c++) {
        final src = _src[c];
        var acc = 0.0;
        if (start >= 0 && start + taps <= _end) {
          for (var t = 0; t < taps; t++) {
            acc += w[t] * src[start + t];
          }
        } else {
          for (var t = 0; t < taps; t++) {
            final idx = start + t;
            if (idx >= 0 && idx < _end) acc += w[t] * src[idx];
          }
        }
        channels[c][k] = acc;
      }
    }
    filled = want;
  }
}
