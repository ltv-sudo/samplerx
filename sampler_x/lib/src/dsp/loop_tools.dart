import 'dart:math' as math;
import 'dart:typed_data';

import '../audio_buffer.dart';
import 'processing.dart';

/// Tools for preparing seamless sample loops.
abstract final class LoopTools {
  /// Frame index of the zero crossing nearest to [frame] within
  /// ±[searchRadius] frames, on the sum of all channels.
  ///
  /// A zero crossing is a frame `i` where the signal changes sign between
  /// `i − 1` and `i` (or is exactly 0). Returns [frame] if none is found.
  static int nearestZeroCrossing(AudioBuffer buffer, int frame,
      {int searchRadius = 2048}) {
    RangeError.checkValueInInterval(frame, 0, buffer.frameCount, 'frame');
    double v(int i) {
      var s = 0.0;
      for (final ch in buffer.channels) {
        s += ch[i];
      }
      return s;
    }

    bool isCrossing(int i) {
      if (i <= 0 || i >= buffer.frameCount) return false;
      final a = v(i - 1), b = v(i);
      return b == 0 || (a < 0) != (b < 0);
    }

    for (var d = 0; d <= searchRadius; d++) {
      if (isCrossing(frame - d)) return frame - d;
      if (isCrossing(frame + d)) return frame + d;
    }
    return frame;
  }

  /// Bakes a crossfade into the loop `[loopStart, loopEnd)` so that jumping
  /// from frame `loopEnd − 1` back to `loopStart` is seamless.
  ///
  /// The [crossfadeFrames] frames ending at [loopEnd] are blended with the
  /// frames ending at [loopStart]: at the loop end the audio equals what
  /// originally preceded the loop start, so the wrap is sample-continuous.
  /// Use [FadeCurve.equalPower] (default) for noisy/uncorrelated material and
  /// [FadeCurve.linear] for strongly periodic material.
  ///
  /// Requires `0 < loopStart`, `loopStart < loopEnd ≤ frameCount`,
  /// `crossfadeFrames ≤ loopStart` and `crossfadeFrames ≤ loopEnd − loopStart`.
  /// The buffer length is unchanged; audio outside the crossfade zone is
  /// unchanged.
  static AudioBuffer crossfadeLoop(AudioBuffer buffer,
      {required int loopStart,
      required int loopEnd,
      required int crossfadeFrames,
      FadeCurve curve = FadeCurve.equalPower}) {
    validateLoop(buffer.frameCount, loopStart, loopEnd);
    final xf = crossfadeFrames;
    if (xf < 0 || xf > loopStart || xf > loopEnd - loopStart) {
      throw ArgumentError.value(xf, 'crossfadeFrames',
          'must be 0..min(loopStart ($loopStart), loop length (${loopEnd - loopStart}))');
    }
    final out = <Float32List>[];
    for (final ch in buffer.channels) {
      final o = Float32List.fromList(ch);
      for (var i = 0; i < xf; i++) {
        // t goes 0 → 1 across the crossfade; reaches 1 at the last frame.
        final t = (i + 1) / xf;
        final fadeInGain = curve.gainAt(t);
        final fadeOutGain = curve.gainAt(1 - t);
        final p = loopEnd - xf + i;
        o[p] = ch[p] * fadeOutGain + ch[loopStart - xf + i] * fadeInGain;
      }
      out.add(o);
    }
    return AudioBuffer(out, sampleRate: buffer.sampleRate);
  }

  /// Largest absolute sample-to-sample difference across the loop seam
  /// (`loopEnd − 1` → `loopStart`), over all channels. Useful to verify that
  /// a loop is click-free: compare against [maxStepInside].
  static double seamJump(AudioBuffer buffer, int loopStart, int loopEnd) {
    validateLoop(buffer.frameCount, loopStart, loopEnd);
    var m = 0.0;
    for (final ch in buffer.channels) {
      m = math.max(m, (ch[loopStart] - ch[loopEnd - 1]).abs());
    }
    return m;
  }

  /// Largest absolute sample-to-sample difference within `[start, end)`.
  static double maxStepInside(AudioBuffer buffer, int start, int end) {
    var m = 0.0;
    for (final ch in buffer.channels) {
      for (var i = start + 1; i < end; i++) {
        m = math.max(m, (ch[i] - ch[i - 1]).abs());
      }
    }
    return m;
  }

  /// Throws [ArgumentError] unless `0 ≤ start < end ≤ frameCount`.
  static void validateLoop(int frameCount, int start, int end) {
    if (start < 0 || end > frameCount || start >= end) {
      throw ArgumentError('Invalid loop [$start, $end) for $frameCount frames; '
          'need 0 <= start < end <= frameCount.');
    }
  }
}
