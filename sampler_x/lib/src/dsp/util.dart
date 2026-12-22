import 'dart:math' as math;

/// Converts decibels to a linear amplitude factor.
///
/// `dbToGain(0) == 1.0`, `dbToGain(-6.0206) ≈ 0.5`,
/// `dbToGain(double.negativeInfinity) == 0.0`.
double dbToGain(double db) {
  if (db == double.negativeInfinity) return 0.0;
  return math.pow(10.0, db / 20.0).toDouble();
}

/// Converts a linear amplitude factor to decibels.
///
/// Returns `double.negativeInfinity` for `gain <= 0`.
double gainToDb(double gain) {
  if (gain <= 0) return double.negativeInfinity;
  return 20.0 * math.log(gain) / math.ln10;
}

/// Frequency in Hz of a MIDI [note] (may be fractional), with A4 (69) = [a4Hz].
double midiNoteToFrequency(num note, {double a4Hz = 440.0}) =>
    a4Hz * math.pow(2.0, (note - 69) / 12.0).toDouble();

/// Fractional MIDI note number of [frequencyHz], with A4 (69) = [a4Hz].
double frequencyToMidiNote(double frequencyHz, {double a4Hz = 440.0}) =>
    69.0 + 12.0 * math.log(frequencyHz / a4Hz) / math.ln2;

/// Playback-rate multiplier for a pitch shift of [semitones] (may be fractional).
///
/// `semitonesToRatio(12) == 2.0`.
double semitonesToRatio(double semitones) =>
    math.pow(2.0, semitones / 12.0).toDouble();

/// Helpers for converting between MIDI note numbers and note names.
///
/// Uses the convention where middle C (MIDI 60) is `C4`, so MIDI 0 is `C-1`
/// and MIDI 127 is `G9`.
abstract final class NoteNames {
  static const List<String> _sharpNames = [
    'C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B', //
  ];
  static const Map<String, int> _letters = {
    'C': 0, 'D': 2, 'E': 4, 'F': 5, 'G': 7, 'A': 9, 'B': 11, //
  };

  /// Name of MIDI [note] using sharps, e.g. `name(61) == 'C#4'`.
  static String name(int note) {
    checkMidiNote(note, 'note');
    return '${_sharpNames[note % 12]}${note ~/ 12 - 1}';
  }

  /// Parses a note name into a MIDI note number.
  ///
  /// Accepts a letter `A`–`G` (case-insensitive), any number of accidentals
  /// (`#`, `s` for sharp, `b` for flat), and an octave (`-1`…`9`).
  /// Examples: `parse('C4') == 60`, `parse('Cs4') == 61`, `parse('Db4') == 61`,
  /// `parse('A-1') == 9`. Throws [FormatException] for invalid names or
  /// results outside 0…127.
  static int parse(String name) {
    final m = RegExp(r'^\s*([A-Ga-g])([#sb]*)(-?\d+)\s*$').firstMatch(name);
    if (m == null) {
      throw FormatException(
          'Invalid note name "$name". Expected e.g. C4, F#3, Bb2.');
    }
    var pc = _letters[m.group(1)!.toUpperCase()]!;
    for (final c in m.group(2)!.split('')) {
      pc += (c == 'b') ? -1 : 1;
    }
    final octave = int.parse(m.group(3)!);
    final note = (octave + 1) * 12 + pc;
    if (note < 0 || note > 127) {
      throw FormatException('Note "$name" is outside the MIDI range 0..127.');
    }
    return note;
  }
}

/// Throws [RangeError] unless [note] is a valid MIDI note (0…127).
void checkMidiNote(int note, String name) =>
    RangeError.checkValueInInterval(note, 0, 127, name);

/// Throws [RangeError] unless [velocity] is a valid note-on velocity (1…127).
void checkVelocity(int velocity, String name) =>
    RangeError.checkValueInInterval(velocity, 1, 127, name);

/// Throws [ArgumentError] unless [value] is finite and `>= 0`.
void checkNonNegative(double value, String name) {
  if (!value.isFinite || value < 0) {
    throw ArgumentError.value(value, name, 'must be a finite number >= 0');
  }
}

/// Throws [ArgumentError] unless [pan] is within −1…+1.
void checkPan(double pan, String name) {
  if (!pan.isFinite || pan < -1 || pan > 1) {
    throw ArgumentError.value(pan, name, 'must be between -1.0 and 1.0');
  }
}

/// Throws [ArgumentError] unless [db] is a finite number or negative infinity.
void checkDb(double db, String name) {
  if (db.isNaN || db == double.infinity) {
    throw ArgumentError.value(
        db, name, 'must be finite or double.negativeInfinity');
  }
}
