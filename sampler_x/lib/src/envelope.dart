import 'dart:math' as math;

import 'dsp/util.dart';

/// Shape of the decay and release stages of an [Envelope].
///
/// The attack stage is always linear.
enum EnvelopeCurve {
  /// Straight-line ramps.
  linear,

  /// Exponential-style ramps (fast at first, then slower), which sound like
  /// natural acoustic decay. Reaches the target exactly at the end of the
  /// stage, so there are no endless tails.
  exponential,
}

/// Amplitude envelope applied to every note (voice).
///
/// Two kinds exist:
///
/// * [Envelope.adsr] — Attack, Decay, Sustain, Release. Holds the sustain
///   level while the note is held; releases on note-off.
/// * [Envelope.adr] — Attack, Decay, Release. Decays to silence after the
///   attack even while the note is held (percussive); a note-off before the
///   decay ends starts the release from the current level.
///
/// All times are in **seconds** and must be ≥ 0. Levels are linear amplitude
/// factors (0…1). A release time of 0 is raised to the renderer's declick
/// time (default 2 ms) so notes never end with a click.
///
/// ```dart
/// const pad = Envelope.adsr(attackSeconds: 0.2, decaySeconds: 0.3,
///     sustainLevel: 0.7, releaseSeconds: 1.0);
/// const pluck = Envelope.adr(attackSeconds: 0.002, decaySeconds: 1.5,
///     releaseSeconds: 0.1);
/// ```
sealed class Envelope {
  const Envelope._({
    required this.attackSeconds,
    required this.decaySeconds,
    required this.releaseSeconds,
    required this.curve,
  });

  /// Attack-Decay-Sustain-Release envelope.
  ///
  /// Defaults give an organ-like gate: instant attack, full sustain and a
  /// 50 ms release.
  const factory Envelope.adsr({
    double attackSeconds,
    double decaySeconds,
    double sustainLevel,
    double releaseSeconds,
    EnvelopeCurve curve,
  }) = AdsrEnvelope;

  /// Attack-Decay-Release envelope (decays to 0, no sustain stage).
  const factory Envelope.adr({
    double attackSeconds,
    double decaySeconds,
    double releaseSeconds,
    EnvelopeCurve curve,
  }) = AdrEnvelope;

  /// Pass-through envelope: full level while sounding, minimal declick
  /// release. Use for one-shot samples that should play exactly as recorded.
  static const Envelope none = AdsrEnvelope(releaseSeconds: 0);

  /// Time from 0 to full level (linear).
  final double attackSeconds;

  /// ADSR: time from full level to the sustain level.
  /// ADR: time from full level to silence.
  final double decaySeconds;

  /// Time from the level at note-off to silence.
  final double releaseSeconds;

  /// Shape of decay and release.
  final EnvelopeCurve curve;

  /// Level held after decay (ADSR) or 0 (ADR).
  double get sustainLevel;

  /// Throws [ArgumentError] if any time is negative/non-finite or the sustain
  /// level is outside 0…1. Called by [Instrument] and [SampleZone].
  void validate() {
    checkNonNegative(attackSeconds, 'attackSeconds');
    checkNonNegative(decaySeconds, 'decaySeconds');
    checkNonNegative(releaseSeconds, 'releaseSeconds');
    if (!(sustainLevel >= 0 && sustainLevel <= 1)) {
      throw ArgumentError.value(sustainLevel, 'sustainLevel', 'must be 0..1');
    }
  }

  /// Envelope level at [seconds] after note-on, for a note released at
  /// [noteOffSeconds] (`null` = still held). Useful for plotting and tests.
  ///
  /// [minReleaseSeconds] is the declick floor applied to the release time.
  double levelAt(double seconds,
      {double? noteOffSeconds, double minReleaseSeconds = 0.002}) {
    if (seconds < 0) return 0;
    if (noteOffSeconds == null || seconds < noteOffSeconds) {
      return _heldLevel(seconds);
    }
    final from = _heldLevel(noteOffSeconds);
    final r = math.max(releaseSeconds, minReleaseSeconds);
    final t = (seconds - noteOffSeconds) / r;
    if (t >= 1) return 0;
    final c =
        releaseSeconds >= minReleaseSeconds ? curve : EnvelopeCurve.linear;
    return from * shape(c, t);
  }

  double _heldLevel(double s) {
    if (s < attackSeconds) return s / attackSeconds;
    final d = s - attackSeconds;
    if (decaySeconds == 0 || d >= decaySeconds) return sustainLevel;
    final t = d / decaySeconds;
    return sustainLevel + (1 - sustainLevel) * shape(curve, t);
  }

  /// Normalized falling shape f(t), f(0) = 1, f(1) = 0.
  static double shape(EnvelopeCurve curve, double t) {
    if (t <= 0) return 1;
    if (t >= 1) return 0;
    if (curve == EnvelopeCurve.linear) return 1 - t;
    return (math.exp(-expK * t) - _expEnd) / (1 - _expEnd);
  }

  /// Steepness of [EnvelopeCurve.exponential] (≈ −43 dB at half the stage).
  static const double expK = 5.0;
  static final double _expEnd = math.exp(-expK);
}

/// Attack-Decay-Sustain-Release envelope. See [Envelope].
final class AdsrEnvelope extends Envelope {
  /// Creates an ADSR envelope.
  const AdsrEnvelope({
    super.attackSeconds = 0,
    super.decaySeconds = 0,
    this.sustainLevel = 1,
    super.releaseSeconds = 0.05,
    super.curve = EnvelopeCurve.exponential,
  }) : super._();

  @override
  final double sustainLevel;

  @override
  String toString() =>
      'Envelope.adsr(A $attackSeconds s, D $decaySeconds s, S $sustainLevel, R $releaseSeconds s, ${curve.name})';
}

/// Attack-Decay-Release envelope. See [Envelope].
final class AdrEnvelope extends Envelope {
  /// Creates an ADR envelope.
  const AdrEnvelope({
    super.attackSeconds = 0,
    super.decaySeconds = 1,
    super.releaseSeconds = 0.05,
    super.curve = EnvelopeCurve.exponential,
  }) : super._();

  @override
  double get sustainLevel => 0;

  @override
  String toString() =>
      'Envelope.adr(A $attackSeconds s, D $decaySeconds s, R $releaseSeconds s, ${curve.name})';
}

/// Per-sample envelope generator (internal to the renderer).
final class EnvelopeGenerator {
  /// Creates a generator for [envelope] at [sampleRate].
  EnvelopeGenerator(Envelope envelope, int sampleRate,
      {required double minReleaseSeconds})
      : _attack = (envelope.attackSeconds * sampleRate).round(),
        _decay = (envelope.decaySeconds * sampleRate).round(),
        _release = math.max(
            1,
            (math.max(envelope.releaseSeconds, minReleaseSeconds) * sampleRate)
                .round()),
        _sustain = envelope.sustainLevel,
        _exp = envelope.curve == EnvelopeCurve.exponential,
        // A release raised to the declick floor is linear: an exponential
        // curve that short would start too steeply.
        _expRelease = envelope.curve == EnvelopeCurve.exponential &&
            envelope.releaseSeconds >= minReleaseSeconds,
        _isAdr = envelope is AdrEnvelope;

  final int _attack, _decay, _release;
  final double _sustain;
  final bool _exp, _isAdr;
  final bool _expRelease;
  bool _stageExp = false;

  int _stage = 0; // 0 attack, 1 decay, 2 sustain, 3 release, 4 done
  int _pos = 0;
  int _stageLen = 0;
  double _from = 0, _to = 0, _level = 0;
  double _e = 1, _r = 1; // exponential state
  static final double _expEnd = math.exp(-Envelope.expK);

  /// Whether the envelope has reached 0 permanently.
  bool get finished => _stage == 4;

  /// Whether note-off (or a forced fade) has started.
  bool get releasing => _stage >= 3;

  /// Current level.
  double get level => _level;

  void _enterFall(int stage, double from, double to, int len,
      {required bool exp}) {
    _stage = stage;
    _stageExp = exp;
    _pos = 0;
    _stageLen = len;
    _from = from;
    _to = to;
    _e = 1;
    _r = math.exp(-Envelope.expK / len);
  }

  /// Starts the release stage from the current level.
  void noteOff() {
    if (_stage >= 3) return;
    _enterFall(3, _level, 0, _release, exp: _expRelease);
  }

  /// Forces a linear release over [frames] (choke / voice stealing), never
  /// longer than an ongoing release.
  void forceRelease(int frames) {
    final f = math.max(1, frames);
    if (_stage == 4 || (_stage == 3 && _stageLen - _pos <= f)) return;
    _enterFall(3, _level, 0, f, exp: false);
  }

  /// Returns the level for the current frame and advances by one frame.
  double next() {
    switch (_stage) {
      case 0:
        if (_pos < _attack) {
          _level = _pos / _attack;
          _pos++;
          return _level;
        }
        _level = 1;
        if (_decay > 0) {
          _enterFall(1, 1, _sustain, _decay, exp: _exp);
        } else {
          _stage = 2;
          _level = _sustain;
          if (_isAdr) {
            _stage = 4;
            _level = 0;
          }
        }
        return next();
      case 1:
      case 3:
        if (_pos >= _stageLen) {
          if (_stage == 1) {
            _level = _to;
            _stage = _isAdr ? 4 : 2;
          } else {
            _level = 0;
            _stage = 4;
          }
          return _level;
        }
        final t = _pos / _stageLen;
        double s;
        if (_stageExp) {
          s = (_e - _expEnd) / (1 - _expEnd);
          _e *= _r;
        } else {
          s = 1 - t;
        }
        _level = _to + (_from - _to) * s;
        _pos++;
        return _level;
      case 2:
        return _level;
      default:
        return 0;
    }
  }
}
