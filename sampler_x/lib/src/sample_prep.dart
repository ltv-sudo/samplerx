import 'dart:typed_data';

import 'audio_buffer.dart';
import 'audio_decoder.dart';
import 'dsp/analysis.dart';
import 'dsp/loudness.dart';
import 'dsp/processing.dart';
import 'sample.dart';

/// Reduce to one channel ([AudioProcessor.downmixToMono]).
final class MonoConversion {
  /// Averages channels that correlate at [averageMinCorrelation] or more,
  /// otherwise keeps the louder one.
  const MonoConversion({this.averageMinCorrelation = 0.5});

  /// Correlation at or above which two channels are averaged.
  final double averageMinCorrelation;

  @override
  bool operator ==(Object other) =>
      other is MonoConversion &&
      other.averageMinCorrelation == averageMinCorrelation;

  @override
  int get hashCode => averageMinCorrelation.hashCode;

  @override
  String toString() => 'MonoConversion($averageMinCorrelation)';
}

/// Cut what precedes the attack ([AudioProcessor.trimLeadingSilence]).
final class OnsetTrim {
  /// See [AudioProcessor.trimLeadingSilence] for the first four;
  /// [decodeMarginSeconds] is how much more [SamplePrep.decode] decodes than
  /// asked, so a partial decode still lasts that long after the trim.
  const OnsetTrim({
    this.thresholdDbRelativeToPeak = -40,
    this.preRollSeconds = 0.001,
    this.maxFadeInSeconds = 0.001,
    this.minFadeInSeconds = 0.0001,
    this.decodeMarginSeconds = 0.05,
  });

  /// Threshold below the peak, in dB (negative).
  final double thresholdDbRelativeToPeak;

  /// Lead-in kept before the attack.
  final double preRollSeconds;

  /// Longest fade over the lead-in.
  final double maxFadeInSeconds;

  /// Shortest fade, even with no lead-in.
  final double minFadeInSeconds;

  /// Extra decoded for the cut onset (see [SamplePrep.decode]).
  final double decodeMarginSeconds;

  @override
  bool operator ==(Object other) =>
      other is OnsetTrim &&
      other.thresholdDbRelativeToPeak == thresholdDbRelativeToPeak &&
      other.preRollSeconds == preRollSeconds &&
      other.maxFadeInSeconds == maxFadeInSeconds &&
      other.minFadeInSeconds == minFadeInSeconds &&
      other.decodeMarginSeconds == decodeMarginSeconds;

  @override
  int get hashCode => Object.hash(thresholdDbRelativeToPeak, preRollSeconds,
      maxFadeInSeconds, minFadeInSeconds, decodeMarginSeconds);

  @override
  String toString() => 'OnsetTrim($thresholdDbRelativeToPeak dB)';
}

/// Keep at most [maxSeconds] ([AudioProcessor.limitLength]).
final class LengthLimit {
  /// See [AudioProcessor.limitLength].
  const LengthLimit({
    required this.maxSeconds,
    this.fadeOutSeconds = 0,
    this.curve = FadeCurve.exponential,
    this.fadeOnlyIfCut = true,
  });

  /// The longest the sample may be.
  final double maxSeconds;

  /// Fade at the end; 0 for none.
  final double fadeOutSeconds;

  /// Shape of the fade.
  final FadeCurve curve;

  /// Fade only a sample that was cut (else always).
  final bool fadeOnlyIfCut;

  @override
  bool operator ==(Object other) =>
      other is LengthLimit &&
      other.maxSeconds == maxSeconds &&
      other.fadeOutSeconds == fadeOutSeconds &&
      other.curve == curve &&
      other.fadeOnlyIfCut == fadeOnlyIfCut;

  @override
  int get hashCode =>
      Object.hash(maxSeconds, fadeOutSeconds, curve, fadeOnlyIfCut);

  @override
  String toString() => 'LengthLimit($maxSeconds s)';
}

/// Cut the inaudible tail ([AudioProcessor.trimTrailingSilence]).
final class TailTrim {
  /// See [AudioProcessor.trimTrailingSilence].
  const TailTrim({
    this.thresholdDbRelativeToPeak = -70,
    this.marginSeconds = 0.02,
    this.fadeOutSeconds = 0.05,
    this.curve = FadeCurve.equalPower,
  });

  /// Threshold below the peak, in dB (negative).
  final double thresholdDbRelativeToPeak;

  /// Kept after the last sounding frame.
  final double marginSeconds;

  /// Fade at the end; 0 for none.
  final double fadeOutSeconds;

  /// Shape of the fade.
  final FadeCurve curve;

  @override
  bool operator ==(Object other) =>
      other is TailTrim &&
      other.thresholdDbRelativeToPeak == thresholdDbRelativeToPeak &&
      other.marginSeconds == marginSeconds &&
      other.fadeOutSeconds == fadeOutSeconds &&
      other.curve == curve;

  @override
  int get hashCode => Object.hash(
      thresholdDbRelativeToPeak, marginSeconds, fadeOutSeconds, curve);

  @override
  String toString() => 'TailTrim($thresholdDbRelativeToPeak dB)';
}

/// Set the level ([AudioProcessor.normalize]), measured over the first
/// [measureSeconds] (the whole sample when null).
final class LevelTarget {
  /// Levels [mode] to [targetDb], under [peakCeilingDb] when given.
  const LevelTarget({
    required this.targetDb,
    this.mode = NormalizationMode.rms,
    this.measureSeconds,
    this.peakCeilingDb,
  });

  /// The level to reach, in dBFS (LUFS for loudness).
  final double targetDb;

  /// What is measured.
  final NormalizationMode mode;

  /// Measure only the start this long; null for all of it.
  final double? measureSeconds;

  /// The peak the gain may not push past.
  final double? peakCeilingDb;

  @override
  bool operator ==(Object other) =>
      other is LevelTarget &&
      other.targetDb == targetDb &&
      other.mode == mode &&
      other.measureSeconds == measureSeconds &&
      other.peakCeilingDb == peakCeilingDb;

  @override
  int get hashCode =>
      Object.hash(targetDb, mode, measureSeconds, peakCeilingDb);

  @override
  String toString() => 'LevelTarget($targetDb dB ${mode.name})';
}

/// Correct the tuning: measure how far the prepared sample is from its
/// root note ([AudioAnalysis.pitchOffsetCents]) and set
/// [Sample.tuneCents] to the opposite.
final class TuningCorrection {
  /// Measures [windowFrames] frames from [fromSeconds] into the prepared
  /// sample; see [AudioAnalysis.pitchOffsetCents] for the rest.
  const TuningCorrection({
    this.fromSeconds = 0.15,
    this.windowFrames = 4096,
    this.minCorrelation = 0.8,
    this.maxCents = 50,
  });

  /// Where the measurement starts in the prepared sample.
  final double fromSeconds;

  /// How many frames are measured.
  final int windowFrames;

  /// Weakest pitch peak still believed.
  final double minCorrelation;

  /// Largest correction trusted.
  final double maxCents;

  @override
  bool operator ==(Object other) =>
      other is TuningCorrection &&
      other.fromSeconds == fromSeconds &&
      other.windowFrames == windowFrames &&
      other.minCorrelation == minCorrelation &&
      other.maxCents == maxCents;

  @override
  int get hashCode =>
      Object.hash(fromSeconds, windowFrames, minCorrelation, maxCents);

  @override
  String toString() => 'TuningCorrection(from $fromSeconds s)';
}

/// How to prepare one kind of recorded sample, as data: which stages run
/// and with what values. Stages that are null are skipped; the others run
/// in a fixed order: [mono], [onset], [length], [tail], [level]. [tuning]
/// then sets the sample's fine tune.
///
/// ```dart
/// const kick = SamplePrep(
///   onset: OnsetTrim(),
///   length: LengthLimit(maxSeconds: 0.8, fadeOutSeconds: 0.8 / 3),
/// );
/// final sample = kick.decode(bytes, name: 'kick', rootNote: 36);
/// ```
final class SamplePrep {
  /// A recipe; every stage is optional.
  const SamplePrep({
    this.mono,
    this.onset,
    this.length,
    this.tail,
    this.level,
    this.tuning,
  });

  /// Reduce to one channel.
  final MonoConversion? mono;

  /// Cut the silence before the attack.
  final OnsetTrim? onset;

  /// Keep at most so long.
  final LengthLimit? length;

  /// Cut the inaudible tail.
  final TailTrim? tail;

  /// Set the level.
  final LevelTarget? level;

  /// Correct the tuning (in [toSample] and [decode]).
  final TuningCorrection? tuning;

  /// [buffer] through every stage that is set. An empty or silent buffer
  /// comes back unchanged.
  AudioBuffer apply(AudioBuffer buffer) {
    if (buffer.frameCount == 0 || LoudnessMeter.peak(buffer) == 0) {
      return buffer;
    }
    var b = buffer;
    final mono = this.mono;
    if (mono != null) {
      b = AudioProcessor.downmixToMono(b,
              averageMinCorrelation: mono.averageMinCorrelation)
          .buffer;
    }
    final onset = this.onset;
    if (onset != null) {
      b = AudioProcessor.trimLeadingSilence(b,
          thresholdDbRelativeToPeak: onset.thresholdDbRelativeToPeak,
          preRollSeconds: onset.preRollSeconds,
          maxFadeInSeconds: onset.maxFadeInSeconds,
          minFadeInSeconds: onset.minFadeInSeconds);
    }
    final length = this.length;
    if (length != null) {
      b = AudioProcessor.limitLength(b, length.maxSeconds,
          fadeOutSeconds: length.fadeOutSeconds,
          curve: length.curve,
          fadeOnlyIfCut: length.fadeOnlyIfCut);
    }
    final tail = this.tail;
    if (tail != null) {
      b = AudioProcessor.trimTrailingSilence(b,
          thresholdDbRelativeToPeak: tail.thresholdDbRelativeToPeak,
          marginSeconds: tail.marginSeconds,
          fadeOutSeconds: tail.fadeOutSeconds,
          curve: tail.curve);
    }
    final level = this.level;
    if (level != null) {
      final window = level.measureSeconds;
      b = AudioProcessor.normalize(b,
          mode: level.mode,
          targetDb: level.targetDb,
          peakCeilingDb: level.peakCeilingDb,
          measureEndFrame: window == null ? null : b.secondsToFrames(window));
    }
    return b;
  }

  /// A [Sample] of [buffer] prepared by [apply], tuned by [tuning] (its
  /// pitch measured against [rootNote]; no correction when it isn't clear).
  Sample toSample(AudioBuffer buffer, {String? name, int rootNote = 60}) {
    final prepared = apply(buffer);
    final tuning = this.tuning;
    final offset = tuning == null
        ? null
        : AudioAnalysis.pitchOffsetCents(prepared,
            midiNote: rootNote,
            fromFrame: prepared.secondsToFrames(tuning.fromSeconds),
            windowFrames: tuning.windowFrames,
            minCorrelation: tuning.minCorrelation,
            maxCents: tuning.maxCents);
    return Sample(prepared,
        name: name,
        rootNote: rootNote,
        tuneCents: offset == null ? 0 : -offset);
  }

  /// Decodes [bytes] (WAV or MP3, via [AudioDecoder]) and prepares them.
  /// With [minSeconds], only the start is decoded: [minSeconds] plus the
  /// onset's `decodeMarginSeconds`, so the sample lasts [minSeconds] after
  /// its leading silence is cut.
  Sample decode(Uint8List bytes,
      {String? name, int rootNote = 60, double? minSeconds}) {
    final maxSeconds = minSeconds == null
        ? null
        : minSeconds + (onset?.decodeMarginSeconds ?? 0);
    return toSample(AudioDecoder.decode(bytes, maxSeconds: maxSeconds),
        name: name, rootNote: rootNote);
  }

  @override
  bool operator ==(Object other) =>
      other is SamplePrep &&
      other.mono == mono &&
      other.onset == onset &&
      other.length == length &&
      other.tail == tail &&
      other.level == level &&
      other.tuning == tuning;

  @override
  int get hashCode => Object.hash(mono, onset, length, tail, level, tuning);

  @override
  String toString() => 'SamplePrep(${[
        mono,
        onset,
        length,
        tail,
        level,
        tuning
      ].whereType<Object>().join(', ')})';
}
