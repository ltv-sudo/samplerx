import 'dart:math' as math;
import 'dart:typed_data';

import '../audio_buffer.dart';
import 'analysis.dart';
import 'loudness.dart';
import 'resampler.dart';
import 'util.dart';

/// Shape of a fade or crossfade, as a gain curve g(t) for t in 0…1
/// (fade-in direction; fade-outs use the mirror image).
enum FadeCurve {
  /// g = t. Constant slope; sums to unity for correlated crossfades.
  linear,

  /// g = sin(t·π/2). Constant power; best for crossfading uncorrelated audio
  /// and the default for fades.
  equalPower,

  /// g = t². Slow start (fade-in) / fast drop (fade-out); sounds natural for
  /// fade-outs of decaying material.
  exponential,

  /// g = ½ − ½·cos(t·π). Smooth start and end (no slope discontinuity).
  sCurve;

  /// Gain at position [t] (clamped to 0…1).
  double gainAt(double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    return switch (this) {
      FadeCurve.linear => t,
      FadeCurve.equalPower => math.sin(t * math.pi / 2),
      FadeCurve.exponential => t * t,
      FadeCurve.sCurve => 0.5 - 0.5 * math.cos(t * math.pi),
    };
  }
}

/// How [AudioProcessor.downmixToMono] reduced a buffer to one channel.
enum MonoDownmix {
  /// It already was mono.
  mono,

  /// The channels were averaged.
  average,

  /// The left channel was kept (the louder of two that don't correlate).
  left,

  /// The right channel was kept.
  right,
}

/// Which measurement [AudioProcessor.normalize] uses.
enum NormalizationMode {
  /// Sample peak (dBFS). Target e.g. −1.0.
  peak,

  /// RMS over all channels (dBFS). Target e.g. −18.0.
  rms,

  /// Integrated loudness, ITU-R BS.1770-4 (LUFS). Target e.g. −14.0 or −23.0.
  lufs,
}

/// Offline audio processing functions.
///
/// Every function is **pure**: the input buffer is never modified and a new
/// [AudioBuffer] is returned.
///
/// ```dart
/// var b = WavCodec.decode(bytes);
/// b = AudioProcessor.trimSilence(b);
/// b = AudioProcessor.fadeIn(b, 0.005);
/// b = AudioProcessor.fadeOut(b, 0.050);
/// b = AudioProcessor.normalize(b, mode: NormalizationMode.lufs, targetDb: -16);
/// ```
abstract final class AudioProcessor {
  /// Multiplies every sample by `dbToGain(gainDb)`.
  static AudioBuffer applyGain(AudioBuffer buffer, double gainDb) {
    checkDb(gainDb, 'gainDb');
    final g = dbToGain(gainDb);
    return _map(buffer, (ch, out) {
      for (var i = 0; i < ch.length; i++) {
        out[i] = ch[i] * g;
      }
    });
  }

  /// Fades in the first [durationSeconds] (clamped to the buffer length).
  ///
  /// The first frame becomes exactly 0.
  static AudioBuffer fadeIn(AudioBuffer buffer, double durationSeconds,
      {FadeCurve curve = FadeCurve.equalPower}) {
    checkNonNegative(durationSeconds, 'durationSeconds');
    final n =
        math.min(buffer.frameCount, buffer.secondsToFrames(durationSeconds));
    return _map(buffer, (ch, out) {
      out.setAll(0, ch);
      for (var i = 0; i < n; i++) {
        out[i] = ch[i] * curve.gainAt(i / n);
      }
    });
  }

  /// Fades out the last [durationSeconds] (clamped to the buffer length).
  ///
  /// The last frame becomes exactly 0.
  static AudioBuffer fadeOut(AudioBuffer buffer, double durationSeconds,
      {FadeCurve curve = FadeCurve.equalPower}) {
    checkNonNegative(durationSeconds, 'durationSeconds');
    final len = buffer.frameCount;
    final n = math.min(len, buffer.secondsToFrames(durationSeconds));
    return _map(buffer, (ch, out) {
      out.setAll(0, ch);
      for (var j = 0; j < n; j++) {
        final i = len - n + j;
        out[i] = ch[i] * curve.gainAt((n - 1 - j) / n);
      }
    });
  }

  /// Returns the gain in dB that [normalize] would apply.
  ///
  /// The level is measured on frames `[measureStartFrame, measureEndFrame)`
  /// (by default the whole buffer); the peak ceiling uses the whole buffer.
  /// Returns 0 when the measured part is silent.
  static double normalizationGainDb(AudioBuffer buffer,
      {required NormalizationMode mode,
      required double targetDb,
      double? peakCeilingDb,
      int measureStartFrame = 0,
      int? measureEndFrame}) {
    final measured =
        measure(_window(buffer, measureStartFrame, measureEndFrame), mode);
    if (measured == double.negativeInfinity) return 0;
    var gain = targetDb - measured;
    if (peakCeilingDb != null) {
      final peak = LoudnessMeter.peakDb(buffer);
      if (peak + gain > peakCeilingDb) gain = peakCeilingDb - peak;
    }
    return gain;
  }

  /// Measures [buffer] in the unit of [mode] (dBFS for peak/RMS, LUFS).
  static double measure(AudioBuffer buffer, NormalizationMode mode) =>
      switch (mode) {
        NormalizationMode.peak => LoudnessMeter.peakDb(buffer),
        NormalizationMode.rms => LoudnessMeter.rmsDb(buffer),
        NormalizationMode.lufs => LoudnessMeter.integratedLufs(buffer),
      };

  /// Scales [buffer] so its [mode] measurement equals [targetDb].
  ///
  /// * peak: target in dBFS (e.g. −1.0).
  /// * rms: target in dBFS (e.g. −18.0).
  /// * lufs: target in LUFS (e.g. −14.0).
  ///
  /// The level is measured on frames `[measureStartFrame, measureEndFrame)`
  /// (by default the whole buffer, clamped to it), and the gain is applied
  /// to the whole buffer: level a sample's attack, say, with
  /// `measureEndFrame: buffer.secondsToFrames(0.4)`.
  ///
  /// RMS/LUFS normalization can push peaks above 0 dBFS; samples are floats,
  /// so nothing clips until encoding. Pass [peakCeilingDb] (e.g. −1.0) to
  /// reduce the gain so the resulting peak never exceeds it (the target may
  /// then not be reached). Silent buffers are returned unchanged (copied).
  static AudioBuffer normalize(AudioBuffer buffer,
      {required NormalizationMode mode,
      required double targetDb,
      double? peakCeilingDb,
      int measureStartFrame = 0,
      int? measureEndFrame}) {
    final gain = normalizationGainDb(buffer,
        mode: mode,
        targetDb: targetDb,
        peakCeilingDb: peakCeilingDb,
        measureStartFrame: measureStartFrame,
        measureEndFrame: measureEndFrame);
    return applyGain(buffer, gain);
  }

  /// One gain for several [buffers] that play together (an intro and a
  /// loop, say), so they keep their balance: [targetDb] minus the
  /// [mode] measurement of `buffers[referenceIndex]` (0 if that is
  /// silent), reduced when the loudest peak of all of them would pass
  /// [peakCeilingDb]. The ceiling applies even when the reference is
  /// silent.
  static double sharedNormalizationGainDb(List<AudioBuffer> buffers,
      {required int referenceIndex,
      required NormalizationMode mode,
      required double targetDb,
      double? peakCeilingDb}) {
    RangeError.checkValidIndex(referenceIndex, buffers, 'referenceIndex');
    var gain = 0.0;
    final measured = measure(buffers[referenceIndex], mode);
    if (measured.isFinite) gain = targetDb - measured;
    if (peakCeilingDb != null) {
      final peak = buffers.map(LoudnessMeter.peakDb).reduce(math.max);
      if (peak.isFinite && peak + gain > peakCeilingDb) {
        gain = peakCeilingDb - peak;
      }
    }
    return gain;
  }

  /// Copy of frames `[startFrame, endFrame)`.
  static AudioBuffer trim(AudioBuffer buffer,
          {int startFrame = 0, int? endFrame}) =>
      buffer.slice(startFrame, endFrame);

  /// Removes leading and trailing audio quieter than [thresholdDb] (on every
  /// channel), keeping [paddingSeconds] of margin on each side.
  ///
  /// A fully silent buffer yields a zero-length buffer.
  static AudioBuffer trimSilence(AudioBuffer buffer,
      {double thresholdDb = -60, double paddingSeconds = 0.002}) {
    final thr = dbToGain(thresholdDb);
    var first = -1, last = -1;
    for (var i = 0; i < buffer.frameCount; i++) {
      for (final ch in buffer.channels) {
        if (ch[i].abs() > thr) {
          if (first < 0) first = i;
          last = i;
          break;
        }
      }
    }
    if (first < 0) return buffer.slice(0, 0);
    final pad = buffer.secondsToFrames(paddingSeconds);
    return buffer.slice(
        math.max(0, first - pad), math.min(buffer.frameCount, last + 1 + pad));
  }

  /// Cuts what precedes the attack, so the sample sounds on the beat.
  ///
  /// The onset is [AudioAnalysis.onsetFrame] (relative to the buffer's own
  /// peak, so ghost notes and loud hits are treated alike); recording noise
  /// and MP3 pre-echo before it go. [preRollSeconds] of lead-in is kept and
  /// faded in, over at most [maxFadeInSeconds] and at least
  /// [minFadeInSeconds], so the sample starts at zero without a click; a
  /// sample that already starts at its attack gets only the shortest fade
  /// and keeps its transient. An empty or silent buffer comes back as is.
  static AudioBuffer trimLeadingSilence(AudioBuffer buffer,
      {double thresholdDbRelativeToPeak = -40,
      double preRollSeconds = 0.001,
      double maxFadeInSeconds = 0.001,
      double minFadeInSeconds = 0.0001}) {
    final onset = AudioAnalysis.onsetFrame(buffer,
        thresholdDbRelativeToPeak: thresholdDbRelativeToPeak);
    if (onset == null) return buffer;
    final start = math.max(0, onset - buffer.secondsToFrames(preRollSeconds));
    final fade = ((onset - start) / buffer.sampleRate)
        .clamp(minFadeInSeconds, maxFadeInSeconds)
        .toDouble();
    return fadeIn(start == 0 ? buffer : trim(buffer, startFrame: start), fade);
  }

  /// Cuts the inaudible tail: [marginSeconds] after the last frame above
  /// [AudioAnalysis.lastSoundingFrame]'s threshold (relative to the peak),
  /// then fades out over [fadeOutSeconds]. An empty or silent buffer comes
  /// back as is.
  static AudioBuffer trimTrailingSilence(AudioBuffer buffer,
      {double thresholdDbRelativeToPeak = -70,
      double marginSeconds = 0.02,
      double fadeOutSeconds = 0.05,
      FadeCurve curve = FadeCurve.equalPower}) {
    final last = AudioAnalysis.lastSoundingFrame(buffer,
        thresholdDbRelativeToPeak: thresholdDbRelativeToPeak);
    if (last == null) return buffer;
    final end = math.min(
        buffer.frameCount, last + 1 + buffer.secondsToFrames(marginSeconds));
    return fadeOut(trim(buffer, endFrame: end), fadeOutSeconds, curve: curve);
  }

  /// Keeps at most [maxSeconds] (rounded to frames). A longer buffer is cut
  /// and faded out over its last [fadeOutSeconds]; a shorter one is
  /// returned as is, or also faded when [fadeOnlyIfCut] is false. No fade
  /// when [fadeOutSeconds] is 0.
  static AudioBuffer limitLength(AudioBuffer buffer, double maxSeconds,
      {double fadeOutSeconds = 0,
      FadeCurve curve = FadeCurve.exponential,
      bool fadeOnlyIfCut = true}) {
    checkNonNegative(maxSeconds, 'maxSeconds');
    checkNonNegative(fadeOutSeconds, 'fadeOutSeconds');
    final keep = buffer.secondsToFrames(maxSeconds);
    final cut = buffer.frameCount > keep;
    if (!cut && fadeOnlyIfCut) return buffer;
    final b = cut ? trim(buffer, endFrame: keep) : buffer;
    return fadeOutSeconds == 0 ? b : fadeOut(b, fadeOutSeconds, curve: curve);
  }

  /// One channel from [buffer]: as it is when mono; the average of two
  /// channels that correlate at [averageMinCorrelation] or more; otherwise
  /// the louder one (by RMS; left on a tie), since averaging slightly
  /// anti-correlated recordings, such as stereo cymbals, comb-filters them.
  /// More than two channels are averaged.
  static ({AudioBuffer buffer, MonoDownmix downmix}) downmixToMono(
      AudioBuffer buffer,
      {double averageMinCorrelation = 0.5}) {
    if (buffer.channelCount == 1) {
      return (buffer: buffer, downmix: MonoDownmix.mono);
    }
    if (buffer.channelCount > 2 ||
        AudioAnalysis.channelCorrelation(buffer) >= averageMinCorrelation) {
      return (buffer: toMono(buffer), downmix: MonoDownmix.average);
    }
    double rms(int c) => LoudnessMeter.rmsDb(
        AudioBuffer.mono(buffer.channel(c), sampleRate: buffer.sampleRate));
    final left = rms(0) >= rms(1);
    return (
      buffer: AudioBuffer.mono(
          Float32List.fromList(buffer.channel(left ? 0 : 1)),
          sampleRate: buffer.sampleRate),
      downmix: left ? MonoDownmix.left : MonoDownmix.right,
    );
  }

  /// The first [frames] frames of [buffer], padded with silence when it is
  /// shorter. [buffer] itself when it already has that length.
  static AudioBuffer fitLength(AudioBuffer buffer, int frames) {
    RangeError.checkNotNegative(frames, 'frames');
    if (buffer.frameCount == frames) return buffer;
    return AudioBuffer([
      for (final ch in buffer.channels)
        Float32List(frames)..setRange(0, math.min(frames, ch.length), ch),
    ], sampleRate: buffer.sampleRate);
  }

  /// [parts] back to back, every sample scaled by `dbToGain(gainDb)`.
  ///
  /// Throws [ArgumentError] when [parts] is empty or the parts differ in
  /// sample rate or channel count.
  static AudioBuffer concat(List<AudioBuffer> parts, {double gainDb = 0}) {
    if (parts.isEmpty) throw ArgumentError('concat() needs at least one part.');
    final first = parts.first;
    for (final b in parts) {
      if (b.sampleRate != first.sampleRate ||
          b.channelCount != first.channelCount) {
        throw ArgumentError(
            'All parts must have the same sample rate and channel count.');
      }
    }
    final gain = dbToGain(gainDb);
    final frames = parts.fold(0, (n, b) => n + b.frameCount);
    return AudioBuffer([
      for (var c = 0; c < first.channelCount; c++)
        () {
          final out = Float32List(frames);
          var o = 0;
          for (final b in parts) {
            final ch = b.channel(c);
            for (var i = 0; i < ch.length; i++) {
              out[o + i] = ch[i] * gain;
            }
            o += ch.length;
          }
          return out;
        }(),
    ], sampleRate: first.sampleRate);
  }

  /// Averages all channels into one.
  static AudioBuffer toMono(AudioBuffer buffer) {
    if (buffer.channelCount == 1) return buffer.copy();
    final out = Float32List(buffer.frameCount);
    final inv = 1.0 / buffer.channelCount;
    for (final ch in buffer.channels) {
      for (var i = 0; i < out.length; i++) {
        out[i] += ch[i] * inv;
      }
    }
    return AudioBuffer.mono(out, sampleRate: buffer.sampleRate);
  }

  /// Mono → duplicated to two channels; stereo → copy; more channels → the
  /// first two channels.
  static AudioBuffer toStereo(AudioBuffer buffer) {
    if (buffer.channelCount == 1) {
      final c = buffer.channel(0);
      return AudioBuffer([Float32List.fromList(c), Float32List.fromList(c)],
          sampleRate: buffer.sampleRate);
    }
    return AudioBuffer([
      Float32List.fromList(buffer.channel(0)),
      Float32List.fromList(buffer.channel(1))
    ], sampleRate: buffer.sampleRate);
  }

  /// Converts [buffer] to [targetSampleRate] (duration and pitch preserved).
  static AudioBuffer resample(AudioBuffer buffer, int targetSampleRate,
      {Interpolation quality = Interpolation.sinc}) {
    if (targetSampleRate == buffer.sampleRate) return buffer.copy();
    final rate = buffer.sampleRate / targetSampleRate;
    final frames = (buffer.frameCount / rate).round();
    final interp = Interpolator(quality);
    final out = List.generate(buffer.channelCount, (_) => Float32List(frames));
    for (var c = 0; c < buffer.channelCount; c++) {
      final src = buffer.channel(c);
      final dst = out[c];
      for (var i = 0; i < frames; i++) {
        dst[i] = interp.read(src, i * rate, rate);
      }
    }
    return AudioBuffer(out, sampleRate: targetSampleRate);
  }

  /// Sums [buffers] (all must share one sample rate). The result has the
  /// largest channel count and length among them; mono inputs are copied to
  /// every output channel.
  static AudioBuffer mix(List<AudioBuffer> buffers) {
    if (buffers.isEmpty) {
      throw ArgumentError('mix() needs at least one buffer.');
    }
    final sr = buffers.first.sampleRate;
    var chans = 1, frames = 0;
    for (final b in buffers) {
      if (b.sampleRate != sr) {
        throw ArgumentError('All buffers must have the same sample rate.');
      }
      chans = math.max(chans, b.channelCount);
      frames = math.max(frames, b.frameCount);
    }
    final out = List.generate(chans, (_) => Float32List(frames));
    for (final b in buffers) {
      for (var c = 0; c < chans; c++) {
        if (b.channelCount != 1 && c >= b.channelCount) continue;
        final src = b.channel(b.channelCount == 1 ? 0 : c);
        final dst = out[c];
        for (var i = 0; i < src.length; i++) {
          dst[i] += src[i];
        }
      }
    }
    return AudioBuffer(out, sampleRate: sr);
  }

  /// Reverses the buffer in time.
  static AudioBuffer reverse(AudioBuffer buffer) => _map(buffer, (ch, out) {
        for (var i = 0, j = ch.length - 1; i < ch.length; i++, j--) {
          out[i] = ch[j];
        }
      });

  /// Frames `[start, min(end ?? frameCount, frameCount))` of [b], or [b]
  /// itself when that is all of it.
  static AudioBuffer _window(AudioBuffer b, int start, int? end) {
    final e = math.min(end ?? b.frameCount, b.frameCount);
    if (start == 0 && e == b.frameCount) return b;
    return b.slice(start, e);
  }

  static AudioBuffer _map(
      AudioBuffer b, void Function(Float32List src, Float32List dst) f) {
    final out = <Float32List>[];
    for (final ch in b.channels) {
      final o = Float32List(ch.length);
      f(ch, o);
      out.add(o);
    }
    return AudioBuffer(out, sampleRate: b.sampleRate);
  }
}
