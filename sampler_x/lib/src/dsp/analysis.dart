import 'dart:math' as math;

import '../audio_buffer.dart';
import 'loudness.dart';
import 'util.dart';

/// Measurements that prepare a recorded sample: where its sound starts and
/// ends, how alike its channels are, and how far it is from its pitch.
///
/// Thresholds here are **relative to the buffer's own peak**
/// (`thresholdDbRelativeToPeak`, below 0), so a quiet ghost note and a loud
/// kick are treated alike. That differs from [AudioProcessor.trimSilence],
/// whose threshold is absolute dBFS.
abstract final class AudioAnalysis {
  /// The first frame where any channel's |x| exceeds
  /// `peak · dbToGain(thresholdDbRelativeToPeak)`: where the sound starts.
  /// Null for an empty or silent buffer.
  static int? onsetFrame(
    AudioBuffer buffer, {
    double thresholdDbRelativeToPeak = -40,
  }) {
    final threshold = _threshold(buffer, thresholdDbRelativeToPeak);
    if (threshold == null) return null;
    for (var i = 0; i < buffer.frameCount; i++) {
      for (final ch in buffer.channels) {
        if (ch[i].abs() > threshold) return i;
      }
    }
    return null;
  }

  /// The last frame where any channel's |x| exceeds
  /// `peak · dbToGain(thresholdDbRelativeToPeak)`: where the sound ends
  /// (frame 0 at the latest). Null for an empty or silent buffer.
  static int? lastSoundingFrame(
    AudioBuffer buffer, {
    double thresholdDbRelativeToPeak = -70,
  }) {
    final threshold = _threshold(buffer, thresholdDbRelativeToPeak);
    if (threshold == null) return null;
    var last = buffer.frameCount - 1;
    bool quiet(int i) =>
        buffer.channels.every((ch) => ch[i].abs() <= threshold);
    while (last > 0 && quiet(last)) {
      last--;
    }
    return last;
  }

  /// How alike channels 0 and 1 are: `Σlr / √(Σll·Σrr)` (no mean removed),
  /// 1 for identical channels, −1 for inverted ones. 1 when either channel
  /// is silent.
  ///
  /// Throws [ArgumentError] unless [buffer] has exactly two channels.
  static double channelCorrelation(AudioBuffer buffer) {
    if (buffer.channelCount != 2) {
      throw ArgumentError.value(
        buffer.channelCount,
        'buffer.channelCount',
        'needs exactly 2 channels',
      );
    }
    final l = buffer.channel(0), r = buffer.channel(1);
    var lr = 0.0, ll = 0.0, rr = 0.0;
    for (var i = 0; i < l.length; i++) {
      lr += l[i] * r[i];
      ll += l[i] * l[i];
      rr += r[i] * r[i];
    }
    return ll == 0 || rr == 0 ? 1 : lr / math.sqrt(ll * rr);
  }

  /// How many cents channel [channel] of [buffer] is sharp of [midiNote]
  /// (negative: flat), or null when its pitch isn't clear.
  ///
  /// Autocorrelation over [windowFrames] frames from [fromFrame], at lags
  /// within [searchRatio] of the note's period (1.06: about a semitone each
  /// way), refined by a parabola through the peak. Null when there is too
  /// little audio, the peak sits at the edge of the range, its correlation
  /// is under [minCorrelation], or the result is more than [maxCents] off.
  static double? pitchOffsetCents(
    AudioBuffer buffer, {
    required int midiNote,
    int channel = 0,
    int fromFrame = 0,
    int windowFrames = 4096,
    double searchRatio = 1.06,
    double minCorrelation = 0.8,
    double maxCents = 50,
    double a4Hz = 440,
  }) {
    checkMidiNote(midiNote, 'midiNote');
    final x = buffer.channel(channel);
    final sampleRate = buffer.sampleRate;
    final n = windowFrames;
    final f0 = a4Hz * math.pow(2, (midiNote - 69) / 12);
    final period = sampleRate / f0;
    final minLag = (period / searchRatio).floor() - 1;
    final maxLag = (period * searchRatio).ceil() + 1;
    if (minLag < 2 || fromFrame + n + maxLag + 1 > x.length) return null;
    final corr = <int, double>{};
    for (var lag = minLag; lag <= maxLag; lag++) {
      var s = 0.0, e1 = 0.0, e2 = 0.0;
      for (var i = fromFrame; i < fromFrame + n; i++) {
        s += x[i] * x[i + lag];
        e1 += x[i] * x[i];
        e2 += x[i + lag] * x[i + lag];
      }
      corr[lag] = s / math.sqrt(e1 * e2 + 1e-20);
    }
    var best = minLag + 1;
    for (var lag = minLag + 1; lag < maxLag; lag++) {
      if (corr[lag]! > corr[best]!) best = lag;
    }
    if (corr[best]! < minCorrelation ||
        best == minLag + 1 ||
        best == maxLag - 1) {
      return null;
    }
    final a = corr[best - 1]!, b = corr[best]!, c = corr[best + 1]!;
    final denom = a - 2 * b + c;
    final p = denom == 0 ? 0.0 : 0.5 * (a - c) / denom;
    final measured = sampleRate / (best + p);
    final cents = 1200 * math.log(measured / f0) / math.ln2;
    return cents.abs() > maxCents ? null : cents;
  }

  /// `peak · dbToGain(db)`, or null for an empty or silent buffer.
  static double? _threshold(AudioBuffer buffer, double db) {
    if (!(db < 0)) {
      throw ArgumentError.value(
        db,
        'thresholdDbRelativeToPeak',
        'must be below 0 dB',
      );
    }
    final peak = LoudnessMeter.peak(buffer);
    if (peak == 0 || buffer.frameCount == 0) return null;
    return peak * dbToGain(db);
  }
}
