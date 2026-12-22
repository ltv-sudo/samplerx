import 'dart:math' as math;
import 'dart:typed_data';

import '../audio_buffer.dart';
import 'util.dart';

/// Level and loudness measurements.
///
/// All results are in dB relative to full scale (dBFS) or LUFS, and are
/// `double.negativeInfinity` for digital silence (or an empty buffer).
abstract final class LoudnessMeter {
  /// Sample peak: `20·log10(max |x|)` over all channels.
  ///
  /// A full-scale sine reads 0.0 dBFS.
  static double peakDb(AudioBuffer buffer) => gainToDb(peak(buffer));

  /// Linear sample peak (`max |x|`) over all channels.
  static double peak(AudioBuffer buffer) {
    var p = 0.0;
    for (final ch in buffer.channels) {
      for (var i = 0; i < ch.length; i++) {
        final v = ch[i].abs();
        if (v > p) p = v;
      }
    }
    return p;
  }

  /// RMS level: `20·log10(sqrt(mean(x²)))` over all samples of all channels.
  ///
  /// A full-scale sine reads −3.01 dBFS.
  static double rmsDb(AudioBuffer buffer) {
    var sum = 0.0;
    var n = 0;
    for (final ch in buffer.channels) {
      for (var i = 0; i < ch.length; i++) {
        sum += ch[i] * ch[i];
      }
      n += ch.length;
    }
    if (n == 0 || sum == 0) return double.negativeInfinity;
    return 10.0 * math.log(sum / n) / math.ln10;
  }

  /// Integrated loudness in LUFS according to ITU-R BS.1770-4 / EBU R128.
  ///
  /// Applies K-weighting, 400 ms blocks with 75 % overlap, an absolute gate
  /// at −70 LUFS and a relative gate at −10 LU. Channel weights are 1.0,
  /// except surround channels of 5-channel (indices 3, 4) and 6-channel 5.1
  /// (indices 4, 5; LFE index 3 is excluded) layouts, which use 1.41.
  /// Buffers shorter than 400 ms are measured as a single block.
  ///
  /// A stereo 1 kHz sine at −23 dBFS peak reads −23.0 LUFS. Note that a mono
  /// file reads about 3 dB lower than the same signal as dual-mono stereo, as
  /// specified by BS.1770.
  static double integratedLufs(AudioBuffer buffer) {
    final sr = buffer.sampleRate;
    final frames = buffer.frameCount;
    if (frames == 0) return double.negativeInfinity;
    final weights = _channelWeights(buffer.channelCount);
    final step = math.max(1, (0.1 * sr).round());
    final steps = (frames / step).ceil();
    // Weighted sum of squares per 100 ms step, summed over channels.
    final stepEnergy = Float64List(steps);
    for (var c = 0; c < buffer.channelCount; c++) {
      final g = weights[c];
      if (g == 0) continue;
      final k = _kWeight(buffer.channel(c), sr);
      for (var i = 0; i < frames; i++) {
        stepEnergy[i ~/ step] += g * k[i] * k[i];
      }
    }
    final blockSteps = 4;
    final blocks = <double>[]; // mean square per block
    if (steps < blockSteps || frames < blockSteps * step) {
      var s = 0.0;
      for (final e in stepEnergy) {
        s += e;
      }
      blocks.add(s / frames);
    } else {
      for (var b = 0; b + blockSteps <= frames ~/ step; b++) {
        var s = 0.0;
        for (var j = 0; j < blockSteps; j++) {
          s += stepEnergy[b + j];
        }
        blocks.add(s / (blockSteps * step));
      }
    }
    double lufs(double meanSquare) => meanSquare <= 0
        ? double.negativeInfinity
        : -0.691 + 10 * math.log(meanSquare) / math.ln10;

    final absGated = blocks.where((z) => lufs(z) > -70).toList();
    if (absGated.isEmpty) return double.negativeInfinity;
    final absMean = absGated.reduce((a, b) => a + b) / absGated.length;
    final relThreshold = lufs(absMean) - 10;
    final relGated = absGated.where((z) => lufs(z) > relThreshold).toList();
    if (relGated.isEmpty) return double.negativeInfinity;
    return lufs(relGated.reduce((a, b) => a + b) / relGated.length);
  }

  static List<double> _channelWeights(int n) {
    final w = List<double>.filled(n, 1.0);
    if (n == 5) {
      w[3] = 1.41;
      w[4] = 1.41;
    } else if (n == 6) {
      w[3] = 0; // LFE
      w[4] = 1.41;
      w[5] = 1.41;
    }
    return w;
  }

  /// K-weighting filter (pre-filter high shelf + RLB high-pass) for any
  /// sample rate, derived from the analog prototype as in libebur128.
  static Float64List _kWeight(Float32List x, int sr) {
    // Stage 1: high shelf.
    var f0 = 1681.974450955533;
    const g = 3.999843853973347;
    var q = 0.7071752369554196;
    var k = math.tan(math.pi * f0 / sr);
    final vh = math.pow(10.0, g / 20.0).toDouble();
    final vb = math.pow(vh, 0.4996667741545416).toDouble();
    var a0 = 1.0 + k / q + k * k;
    final pb0 = (vh + vb * k / q + k * k) / a0;
    final pb1 = 2.0 * (k * k - vh) / a0;
    final pb2 = (vh - vb * k / q + k * k) / a0;
    final pa1 = 2.0 * (k * k - 1.0) / a0;
    final pa2 = (1.0 - k / q + k * k) / a0;
    // Stage 2: high pass.
    f0 = 38.13547087602444;
    q = 0.5003270373238773;
    k = math.tan(math.pi * f0 / sr);
    a0 = 1.0 + k / q + k * k;
    final ra1 = 2.0 * (k * k - 1.0) / a0;
    final ra2 = (1.0 - k / q + k * k) / a0;

    final y = Float64List(x.length);
    double x1 = 0, x2 = 0, y1 = 0, y2 = 0; // stage 1 state
    double z1 = 0, z2 = 0, w1 = 0, w2 = 0; // stage 2 state
    for (var i = 0; i < x.length; i++) {
      final xi = x[i].toDouble();
      final s1 = pb0 * xi + pb1 * x1 + pb2 * x2 - pa1 * y1 - pa2 * y2;
      x2 = x1;
      x1 = xi;
      y2 = y1;
      y1 = s1;
      final s2 = s1 - 2.0 * z1 + z2 - ra1 * w1 - ra2 * w2;
      z2 = z1;
      z1 = s1;
      w2 = w1;
      w1 = s2;
      y[i] = s2;
    }
    return y;
  }
}
