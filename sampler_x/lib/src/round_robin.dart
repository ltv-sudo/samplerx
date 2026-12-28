import 'dart:collection';
import 'dart:math' as math;

import 'zone.dart';

/// Remembers which round-robin variation each zone played last, across
/// renders. Owned by the caller and passed as
/// `RenderOptions.roundRobinMemory`.
///
/// Without a memory every render starts fresh (the 0.4.0 behaviour), so
/// "no repeat" and "cycle" only hold within one render. With one:
///
/// * [RoundRobinMode.randomNoRepeat] never plays the same variation twice in
///   a row for a zone, within a render or from one render to the next.
/// * [RoundRobinMode.cycle] continues where the last render stopped.
/// * With `RenderOptions.phraseKey`, rendering a phrase again also avoids the
///   variation that phrase used last time at the same place (the k-th note of
///   the phrase in that zone), even if other phrases were rendered in
///   between. If both rules can't be met, the phrase rule wins; a zone with
///   one variation always plays it.
/// * Every render also advances [takes], which is mixed into the random
///   seeds, so renders with the same `RenderOptions.seed` still differ.
///   The same input, seed and memory state give identical output.
///
/// **Keys.** Zones are remembered under [SampleZone.roundRobinKey] and
/// variations under `Sample.id`, so the memory survives zones and samples
/// that are rebuilt for every render and variation lists that change. A zone
/// without a key is remembered by object identity (only while the same
/// object is used, and not saved by [toJson]); a sample without an id by its
/// index in the zone.
///
/// The memory is plain data: [copy] it before rendering a take ahead of time
/// and [restore] the copy if that take is never played; save it with
/// [toJson]; send it to and from an isolate like any object
/// (`Isolate.run` returns a copy, so hand the updated memory back). Its size
/// is bounded by [maxEntries]: the least recently used entries go first.
///
/// ```dart
/// final memory = RoundRobinMemory();
/// for (var i = 0; i < 4; i++) {
///   final take = renderer.render(strum(), RenderOptions(
///       roundRobinMemory: memory, phraseKey: 'Em-strum'));
///   play(take.toWav());
/// }
/// ```
final class RoundRobinMemory {
  /// Creates an empty memory holding at most [maxEntries] entries (one per
  /// zone key, plus one per phrase and zone).
  RoundRobinMemory({this.maxEntries = 4096}) {
    if (maxEntries < 1) {
      throw ArgumentError.value(maxEntries, 'maxEntries', 'must be >= 1');
    }
  }

  /// Rebuilds a memory saved with [toJson]. Throws [FormatException] for
  /// malformed input.
  factory RoundRobinMemory.fromJson(Map<String, Object?> json) {
    Never bad(String what) =>
        throw FormatException('RoundRobinMemory.fromJson: $what');
    if (json['format'] != formatName) bad('format is not "$formatName"');
    if (json['version'] != 1) bad('unsupported version ${json['version']}');
    final max = json['maxEntries'];
    final takes = json['takes'];
    final entries = json['entries'];
    if (max is! int || max < 1) bad('maxEntries must be an integer >= 1');
    if (takes is! int || takes < 0) bad('takes must be an integer >= 0');
    if (entries is! List) bad('entries must be a list');
    final m = RoundRobinMemory(maxEntries: max).._takes = takes;
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      if (e is! Map) bad('entries[$i] must be an object');
      final zone = e['zone'];
      if (zone is! String) bad('entries[$i].zone must be a string');
      final phrase = e['phrase'];
      if (phrase == null) {
        final last = e['last'];
        if (last is! String) bad('entries[$i].last must be a string');
        m._put(('z', zone), last);
      } else {
        if (phrase is! String) bad('entries[$i].phrase must be a string');
        final picks = e['picks'];
        if (picks is! List || picks.any((p) => p is! String)) {
          bad('entries[$i].picks must be a list of strings');
        }
        m._put(('p', phrase, zone), List<String>.unmodifiable(picks.cast()));
      }
    }
    return m;
  }

  /// The value of the `"format"` key written by [toJson].
  static const String formatName = 'sampler_x_round_robin';

  /// Maximum number of entries kept.
  final int maxEntries;

  int _takes = 0;
  // Keys: ('z', key) | ('p', phrase, key or zone) | SampleZone (identity).
  // Values: a variation token (String) or the picks of a phrase.
  final LinkedHashMap<Object, Object> _entries = LinkedHashMap();

  /// Number of renders (takes) planned with this memory.
  int get takes => _takes;

  /// Number of entries currently stored.
  int get length => _entries.length;

  /// Whether nothing is remembered and no take was rendered.
  bool get isEmpty => _entries.isEmpty && _takes == 0;

  /// An independent copy (same entries, same [takes]).
  RoundRobinMemory copy() => RoundRobinMemory(maxEntries: maxEntries)
    .._takes = _takes
    .._entries.addAll(_entries);

  /// Replaces this memory's state with [snapshot]'s (for example a [copy]
  /// taken before rendering a take that was then dropped).
  void restore(RoundRobinMemory snapshot) {
    _takes = snapshot._takes;
    _entries
      ..clear()
      ..addAll(snapshot._entries);
    _evict();
  }

  /// Forgets everything (including [takes]).
  void clear() {
    _entries.clear();
    _takes = 0;
  }

  /// Index in `zone.samples` of the variation [zone] played last, or `null`
  /// if unknown (never played, or that variation is no longer in the zone).
  int? lastIndexFor(SampleZone zone) {
    final v = _entries[zoneKeyOf(zone)];
    return v is String ? resolveToken(v, zone) : null;
  }

  /// Saves the memory as JSON (zones with a [SampleZone.roundRobinKey] only;
  /// identity-keyed entries are left out). Entries are written least
  /// recently used first, so [RoundRobinMemory.fromJson] restores the order.
  Map<String, Object?> toJson() => {
        'format': formatName,
        'version': 1,
        'maxEntries': maxEntries,
        'takes': _takes,
        'entries': [
          for (final e in _entries.entries)
            if (e.key case ('z', final String zone))
              {'zone': zone, 'last': e.value}
            else if (e.key case ('p', final String phrase, final String zone))
              {'phrase': phrase, 'zone': zone, 'picks': e.value},
        ],
      };

  @override
  String toString() =>
      'RoundRobinMemory($length entries, $_takes takes, max $maxEntries)';

  // ------------------------------------------------------------ internal

  /// Key of [zone]'s last-pick entry (internal).
  static Object zoneKeyOf(SampleZone zone) {
    final k = zone.roundRobinKey;
    return k != null ? ('z', k) : zone;
  }

  /// Key of [zone]'s picks in [phrase] (internal).
  static Object phraseKeyOf(String phrase, SampleZone zone) =>
      ('p', phrase, zone.roundRobinKey ?? zone);

  /// Token naming variation [index] of [zone] (internal).
  static String tokenFor(SampleZone zone, int index) {
    final id = zone.samples[index].id;
    return id != null ? 'id:$id' : '#$index';
  }

  /// Index of [token] in [zone], or `null` (internal).
  static int? resolveToken(String token, SampleZone zone) {
    final s = zone.samples;
    if (token.startsWith('id:')) {
      final id = token.substring(3);
      for (var i = 0; i < s.length; i++) {
        if (s[i].id == id) return i;
      }
      return null;
    }
    if (token.startsWith('#')) {
      final i = int.tryParse(token.substring(1));
      return i != null && i >= 0 && i < s.length ? i : null;
    }
    return null;
  }

  Object? _get(Object key) {
    final v = _entries.remove(key);
    if (v != null) _entries[key] = v;
    return v;
  }

  void _put(Object key, Object value) {
    _entries.remove(key);
    _entries[key] = value;
    _evict();
  }

  void _evict() {
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }
}

/// Picks round-robin variations during one render (internal).
final class RoundRobinPicker {
  /// Creates a picker reading and updating [memory].
  RoundRobinPicker(this.memory, this.random, this.phraseKey);

  /// The memory (a private one when the caller gave none).
  final RoundRobinMemory memory;

  /// Random stream for the random modes.
  final math.Random random;

  /// Phrase key of the render, or `null`.
  final String? phraseKey;

  final Map<Object, int> _occurrence = {};
  final Map<Object, List<String>> _previous = {};
  final Map<Object, List<String>> _current = {};

  /// Index in `zone.samples` of the next variation of [zone].
  int pick(SampleZone zone) {
    final n = zone.samples.length;
    final zk = RoundRobinMemory.zoneKeyOf(zone);
    final phrase = phraseKey;
    Object? pk;
    int? prev;
    if (phrase != null) {
      pk = RoundRobinMemory.phraseKeyOf(phrase, zone);
      final k = _occurrence[pk] ?? 0;
      _occurrence[pk] = k + 1;
      final list = _previous[pk] ??=
          (memory._get(pk) as List<String>?) ?? const <String>[];
      if (k < list.length) prev = RoundRobinMemory.resolveToken(list[k], zone);
    }
    int i;
    if (n == 1) {
      i = 0;
    } else {
      final lastToken = memory._get(zk);
      final last = lastToken is String
          ? RoundRobinMemory.resolveToken(lastToken, zone)
          : null;
      switch (zone.roundRobinMode) {
        case RoundRobinMode.cycle:
          i = last == null ? 0 : (last + 1) % n;
        case RoundRobinMode.random:
          i = random.nextInt(n);
        case RoundRobinMode.randomNoRepeat:
          if (last == null && prev == null) {
            i = random.nextInt(n);
          } else {
            var allowed = [
              for (var j = 0; j < n; j++)
                if (j != last && j != prev) j
            ];
            // The phrase rule wins when both can't be met.
            if (allowed.isEmpty) {
              allowed = [
                for (var j = 0; j < n; j++)
                  if (j != prev) j
              ];
            }
            i = allowed[random.nextInt(allowed.length)];
          }
      }
    }
    final token = RoundRobinMemory.tokenFor(zone, i);
    memory._put(zk, token);
    if (pk != null) (_current[pk] ??= []).add(token);
    return i;
  }

  /// Stores this render's phrase picks in the memory.
  void commit() {
    for (final e in _current.entries) {
      memory._put(e.key, List<String>.unmodifiable(e.value));
    }
  }

  /// Advances the memory's take counter.
  void finishTake() => memory._takes++;
}

/// Derives an independent 32-bit seed for random [stream] of render [take]
/// from the user [seed] (internal). Gives the same result on the VM, JS and
/// Wasm.
int mixSeed(int seed, int stream, int take) {
  const m = 0xFFFFFFFF;
  int xs(int h) {
    h ^= (h << 13) & m;
    h ^= h >> 17;
    h ^= (h << 5) & m;
    return h & m;
  }

  var h = xs((seed & m) ^ 0x9E3779B9);
  h = xs(h ^ ((seed ~/ 0x100000000) & m));
  h = xs(h ^ ((stream * 0x2545F491) & m));
  h = xs(xs(h ^ (take & m)));
  h = xs(h ^ ((take ~/ 0x100000000) & m));
  return h;
}
