import 'dart:math' as math;
import 'dart:typed_data';

/// Interpolation algorithm used when audio is read at a fractional position
/// (pitch-shifting, sample-rate conversion).
enum Interpolation {
  /// 2-point linear. Fastest, audibly dull/aliased; for previews only.
  linear,

  /// 4-point Hermite (Catmull-Rom). Fast and decent for small shifts; does
  /// not band-limit upward shifts.
  cubic,

  /// Kaiser-windowed sinc, 32 taps, band-limited (anti-aliased) for upward
  /// shifts. Highest quality and the default.
  sinc,
}

/// Computes interpolation weights for one fractional read position.
///
/// Internal building block used by voices and [AudioProcessor.resample].
/// After [prepare], read `tapCount` source frames starting at
/// `floor(position) + firstOffset` and weight them by [weights].
final class Interpolator {
  /// Creates an interpolator of the given [quality].
  Interpolator(this.quality) : weights = Float64List(_maxTaps);

  /// The algorithm.
  final Interpolation quality;

  /// Weights of the taps computed by the last [prepare] call.
  final Float64List weights;

  /// Number of valid entries in [weights].
  int tapCount = 0;

  /// Offset (relative to `floor(position)`) of the first tap.
  int firstOffset = 0;

  /// Zero crossings of the prototype sinc on each side (32 taps at rate ≤ 1).
  static const int sincZeroCrossings = 16;
  static const int _resolution = 512;
  static const double _kaiserBeta = 9.0;
  // Cutoff relative to the (lower) Nyquist frequency: keeps the transition
  // band below Nyquist so aliasing is suppressed.
  static const double _cutoffScale = 0.94;
  // Upward shifts above this rate stop widening the kernel (CPU bound).
  static const double _maxRateForWidening = 4.0;
  static final int _maxTaps =
      2 * (sincZeroCrossings * _maxRateForWidening / _cutoffScale).ceil() + 4;
  static final Float64List _table = _buildTable();

  static Float64List _buildTable() {
    const n = sincZeroCrossings;
    final t = Float64List(n * _resolution + 2);
    final i0Beta = _besselI0(_kaiserBeta);
    for (var i = 0; i < t.length; i++) {
      final x = i / _resolution;
      if (x >= n) {
        t[i] = 0;
        continue;
      }
      final sinc = x == 0 ? 1.0 : math.sin(math.pi * x) / (math.pi * x);
      final r = x / n;
      final w = _besselI0(_kaiserBeta * math.sqrt(1 - r * r)) / i0Beta;
      t[i] = sinc * w;
    }
    return t;
  }

  static double _besselI0(double x) {
    var sum = 1.0, term = 1.0;
    final q = x * x / 4;
    for (var k = 1; k < 64; k++) {
      term *= q / (k * k);
      sum += term;
      if (term < 1e-12 * sum) break;
    }
    return sum;
  }

  static const int _phases = 256;
  static final Map<int, _WeightBank> _banks = {};

  // Weight banks are cached per quantized rate (1/1024 steps above 1.0).
  static _WeightBank _bankFor(double rate) {
    final r = math.min(_maxRateForWidening, math.max(1.0, rate));
    final key = ((r - 1.0) * 1024).round();
    return _banks[key] ??= _WeightBank.build(1.0 + key / 1024, _table);
  }

  /// Number of source frames needed before and after the read position for
  /// a playback [rate] (source frames advanced per output frame).
  static int marginFor(Interpolation quality, double rate) => switch (quality) {
        Interpolation.linear => 2,
        Interpolation.cubic => 3,
        Interpolation.sinc => (sincZeroCrossings /
                    (_cutoffScale /
                        math.min(_maxRateForWidening, math.max(1.0, rate))))
                .ceil() +
            2,
      };

  /// Computes weights for fractional part [frac] (0 ≤ frac < 1) when the
  /// source is read at [rate] source frames per output frame.
  void prepare(double frac, double rate) {
    final w = weights;
    switch (quality) {
      case Interpolation.linear:
        firstOffset = 0;
        tapCount = 2;
        w[0] = 1 - frac;
        w[1] = frac;
      case Interpolation.cubic:
        final t = frac, t2 = t * t, t3 = t2 * t;
        firstOffset = -1;
        tapCount = 4;
        w[0] = -0.5 * t3 + t2 - 0.5 * t;
        w[1] = 1.5 * t3 - 2.5 * t2 + 1;
        w[2] = -1.5 * t3 + 2 * t2 + 0.5 * t;
        w[3] = 0.5 * t3 - 0.5 * t2;
      case Interpolation.sinc:
        final bank = _bankFor(rate);
        final taps = bank.taps;
        firstOffset = bank.firstOffset;
        tapCount = taps;
        final p = frac * _phases;
        final pi = p.floor();
        final pf = p - pi;
        final rows = bank.rows;
        var a = pi * taps;
        var b = a + taps;
        for (var t = 0; t < taps; t++, a++, b++) {
          final wa = rows[a];
          w[t] = wa + (rows[b] - wa) * pf;
        }
    }
  }

  /// Reads [data] at fractional [position] with zero padding outside
  /// `[0, data.length)`. Calls [prepare] internally.
  double read(Float32List data, double position, double rate) {
    final i0 = position.floor();
    prepare(position - i0, rate);
    final start = i0 + firstOffset;
    var acc = 0.0;
    if (start >= 0 && start + tapCount <= data.length) {
      for (var t = 0; t < tapCount; t++) {
        acc += weights[t] * data[start + t];
      }
    } else {
      for (var t = 0; t < tapCount; t++) {
        final i = start + t;
        if (i >= 0 && i < data.length) acc += weights[t] * data[i];
      }
    }
    return acc;
  }
}

/// Precomputed, DC-normalized sinc weights for `_phases + 1` fractional
/// positions at one cutoff.
final class _WeightBank {
  _WeightBank(this.taps, this.firstOffset, this.rows);

  factory _WeightBank.build(double rate, Float64List table) {
    const res = Interpolator._resolution;
    final c = Interpolator._cutoffScale / rate;
    final half = (Interpolator.sincZeroCrossings / c).ceil();
    final taps = 2 * half;
    final first = -half + 1;
    const phases = Interpolator._phases;
    final rows = Float64List((phases + 1) * taps);
    final scale = c * res;
    const limit = Interpolator.sincZeroCrossings * res;
    for (var ph = 0; ph <= phases; ph++) {
      final frac = ph / phases;
      var sum = 0.0;
      for (var t = 0; t < taps; t++) {
        var x = (first + t) - frac;
        if (x < 0) x = -x;
        final p = x * scale;
        double v;
        if (p >= limit) {
          v = 0;
        } else {
          final idx = p.floor();
          final f = p - idx;
          v = table[idx] + (table[idx + 1] - table[idx]) * f;
        }
        rows[ph * taps + t] = v;
        sum += v;
      }
      for (var t = 0; t < taps; t++) {
        rows[ph * taps + t] /= sum;
      }
    }
    return _WeightBank(taps, first, rows);
  }

  final int taps;
  final int firstOffset;
  final Float64List rows;
}
