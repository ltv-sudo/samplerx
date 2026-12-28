import 'dart:convert';
import '../audio_buffer.dart';
import '../dsp/processing.dart';
import '../dsp/resampler.dart';
import '../envelope.dart';
import '../humanize.dart';
import '../instrument.dart';
import '../sample.dart';
import '../sequence.dart';
import '../wav/wav_codec.dart';
import '../zone.dart';

/// Returns the audio for the reference [ref] written in a JSON document
/// (for example a file name or asset key). See [SamplerJson].
typedef AudioResolver = AudioBuffer Function(String ref);

/// Loads the audio for [ref] asynchronously (e.g. from a Flutter asset
/// bundle or over HTTP). See [SamplerJson.instrumentFromJsonAsync].
typedef AsyncAudioLoader = Future<AudioBuffer> Function(String ref);

/// Saves and loads [Instrument]s and [Sequence]s as JSON.
///
/// A document is a JSON object with `"format": "sampler_x"`, a `"version"`
/// ([formatVersion]) and a `"kind"` (`"instrument"` or `"sequence"`). The
/// full schema is in `doc/AGENT_GUIDE.md` and `SPEC.md` §5.11.
///
/// **Audio.** Every sample names its audio with a string reference
/// (`"audio": "kick_1.wav"`). By default the audio itself is *not* written:
/// the reference is the sample's [Sample.name] (or what [audioRef] returns),
/// and on load your [AudioResolver] turns each reference back into an
/// [AudioBuffer]. With `embedAudio: true` the audio is stored in the
/// document as base64 WAV under `"embeddedAudio"`, so the file is
/// self-contained (and about 1.4× the size of the WAV data).
///
/// ```dart
/// // Save (samples are referred to by their names):
/// final text = SamplerJson.encode(SamplerJson.instrumentToJson(piano));
///
/// // Load, resolving names to buffers you have already decoded:
/// final piano2 = SamplerJson.instrumentFromJson(SamplerJson.decode(text),
///     resolveAudio: (ref) => buffers[ref]!);
///
/// // Self-contained file, no resolver needed:
/// final json = SamplerJson.sequenceToJson(song, embedAudio: true);
/// final song2 = SamplerJson.sequenceFromJson(json);
/// ```
///
/// Saving and loading are exact: a loaded instrument or sequence renders
/// bit-identically to the original (with `embedAudio` and the default
/// [WavEncoding.float32], or with a resolver that returns the same audio).
///
/// Loading is strict: unknown keys, wrong types and out-of-range values
/// throw [FormatException] naming the JSON path (e.g.
/// `$.instrument.zones[2].samples[0].rootNote`). Missing optional keys take
/// the constructor defaults.
abstract final class SamplerJson {
  /// The document version this package writes and the newest it reads.
  static const int formatVersion = 1;

  /// The value of every document's `"format"` key.
  static const String formatName = 'sampler_x';

  // ---------------------------------------------------------------- save

  /// Converts [instrument] to a JSON document (`"kind": "instrument"`).
  ///
  /// * [embedAudio]: store the audio in the document (base64 WAV encoded
  ///   with [embedEncoding]; the default float32 is lossless).
  /// * [audioRef]: the reference written for a sample's audio. Defaults to
  ///   [Sample.name]. Samples that share one [AudioBuffer] share one
  ///   reference.
  ///
  /// Throws [ArgumentError] if a sample has no reference (no name and no
  /// [audioRef]) while [embedAudio] is false, or if two different buffers
  /// get the same reference. When embedding, clashing or missing
  /// references are made unique instead (`kick`, `kick_2`, …).
  static Map<String, Object?> instrumentToJson(
    Instrument instrument, {
    bool embedAudio = false,
    String Function(Sample sample)? audioRef,
    WavEncoding embedEncoding = WavEncoding.float32,
  }) {
    final w = _Writer(embedAudio, audioRef, embedEncoding);
    return {
      'format': formatName,
      'version': formatVersion,
      'kind': 'instrument',
      'instrument': w.instrument(instrument),
      if (embedAudio) 'embeddedAudio': w.embedded(),
    };
  }

  /// Converts [sequence] to a JSON document (`"kind": "sequence"`).
  ///
  /// Each distinct [Instrument] used by the tracks is written once under
  /// `"instruments"`, and a track refers to it by index. With
  /// [includeInstruments] false no instruments (and no audio) are written:
  /// each track refers to its instrument by [Instrument.name], and the
  /// loader must be given them in `instruments:`. Use that to store user
  /// songs for instruments your app builds in code.
  ///
  /// [embedAudio], [audioRef] and [embedEncoding] work as in
  /// [instrumentToJson]; references are unique across the whole document.
  static Map<String, Object?> sequenceToJson(
    Sequence sequence, {
    bool includeInstruments = true,
    bool embedAudio = false,
    String Function(Sample sample)? audioRef,
    WavEncoding embedEncoding = WavEncoding.float32,
  }) {
    final w =
        _Writer(embedAudio && includeInstruments, audioRef, embedEncoding);
    final instruments = <Instrument>[];
    final index = Map<Instrument, int>.identity();
    final tracks = <Object?>[];
    for (final t in sequence.tracks) {
      Object ref;
      if (includeInstruments) {
        ref = index.putIfAbsent(t.instrument, () {
          instruments.add(t.instrument);
          return instruments.length - 1;
        });
      } else {
        ref = t.instrument.name;
      }
      tracks.add({
        'name': t.name,
        'instrument': ref,
        'gainDb': _db(t.gainDb),
        'pan': t.pan,
        'muted': t.muted,
        if (t.humanize != null) 'humanize': _humanize(t.humanize!),
        'events': [
          for (final e in t.events)
            {
              'note': e.note,
              'startBeat': e.startBeat,
              'durationBeats': e.durationBeats,
              'velocity': e.velocity,
              'detuneCents': e.detuneCents,
              if (e.gainDb != 0) 'gainDb': _db(e.gainDb),
              if (e.humanize != null) 'humanize': _humanize(e.humanize!),
            }
        ],
      });
    }
    return {
      'format': formatName,
      'version': formatVersion,
      'kind': 'sequence',
      'sequence': {
        'tempoBpm': sequence.tempoBpm,
        if (sequence.explicitLengthBeats != null)
          'lengthBeats': sequence.explicitLengthBeats,
        'beatsPerBar': sequence.beatsPerBar,
        'tracks': tracks,
      },
      if (includeInstruments)
        'instruments': [for (final i in instruments) w.instrument(i)],
      if (embedAudio && includeInstruments) 'embeddedAudio': w.embedded(),
    };
  }

  /// Encodes a document as JSON text (indented by two spaces when [pretty]).
  static String encode(Map<String, Object?> json, {bool pretty = true}) =>
      pretty
          ? const JsonEncoder.withIndent('  ').convert(json)
          : jsonEncode(json);

  /// Parses JSON [text] into a document map.
  ///
  /// Throws [FormatException] if [text] is not JSON or not a JSON object.
  static Map<String, Object?> decode(String text) {
    final v = jsonDecode(text);
    if (v is! Map<String, Object?>) {
      throw const FormatException(
          'A sampler_x document must be a JSON object.');
    }
    return v;
  }

  // ---------------------------------------------------------------- load

  /// The audio references in document [json] that are not embedded, i.e.
  /// the ones a resolver must provide. Use it to load those files first.
  static Set<String> audioRefs(Map<String, Object?> json) {
    final r = _Reader(json, null, const {});
    return r.externalRefs();
  }

  /// Builds an [Instrument] from document [json] (`"kind": "instrument"`).
  ///
  /// [resolveAudio] returns the audio for each reference that is not
  /// embedded; it is called once per distinct reference. Throws
  /// [FormatException] for invalid documents (with the JSON path) and when
  /// audio is missing.
  static Instrument instrumentFromJson(Map<String, Object?> json,
      {AudioResolver? resolveAudio}) {
    final r = _Reader(json, resolveAudio, const {});
    r.header('instrument');
    r.allowKeys(_root, json,
        const {'format', 'version', 'kind', 'instrument', 'embeddedAudio'});
    return r.instrument(r.obj(json, 'instrument', _root), '$_root.instrument');
  }

  /// Builds a [Sequence] from document [json] (`"kind": "sequence"`).
  ///
  /// A track's `"instrument"` is either an index into the document's
  /// `"instruments"` list or a name, looked up first in [instruments]
  /// (keyed by name) and then among the document's instruments.
  /// [resolveAudio] works as in [instrumentFromJson].
  static Sequence sequenceFromJson(Map<String, Object?> json,
      {AudioResolver? resolveAudio,
      Map<String, Instrument> instruments = const {}}) {
    final r = _Reader(json, resolveAudio, instruments);
    r.header('sequence');
    return r.sequence();
  }

  /// Like [instrumentFromJson], but loads every non-embedded reference with
  /// [loadAudio] first (all in parallel, each once).
  ///
  /// ```dart
  /// final inst = await SamplerJson.instrumentFromJsonAsync(json,
  ///     loadAudio: (ref) async => AudioDecoder.decode(
  ///         (await rootBundle.load('assets/samples/$ref')).buffer.asUint8List()));
  /// ```
  static Future<Instrument> instrumentFromJsonAsync(Map<String, Object?> json,
      {required AsyncAudioLoader loadAudio}) async {
    final buffers = await _loadAll(json, loadAudio);
    return instrumentFromJson(json, resolveAudio: (ref) => buffers[ref]!);
  }

  /// Like [sequenceFromJson], but loads every non-embedded reference with
  /// [loadAudio] first (all in parallel, each once).
  static Future<Sequence> sequenceFromJsonAsync(Map<String, Object?> json,
      {required AsyncAudioLoader loadAudio,
      Map<String, Instrument> instruments = const {}}) async {
    final buffers = await _loadAll(json, loadAudio);
    return sequenceFromJson(json,
        resolveAudio: (ref) => buffers[ref]!, instruments: instruments);
  }

  static Future<Map<String, AudioBuffer>> _loadAll(
      Map<String, Object?> json, AsyncAudioLoader loadAudio) async {
    final refs = audioRefs(json).toList();
    final list = await Future.wait(refs.map(loadAudio));
    return {for (var i = 0; i < refs.length; i++) refs[i]: list[i]};
  }
}

const String _root = r'$';

Object _db(double db) => db == double.negativeInfinity ? '-Infinity' : db;

Map<String, Object?> _humanize(Humanize h) => {
      'timingMs': h.timingMs,
      'levelDb': h.levelDb,
      'tuneCents': h.tuneCents,
      'keepFirstNote': h.keepFirstNote,
      'keepNoteEnds': h.keepNoteEnds,
    };

// ------------------------------------------------------------------ writer

final class _Writer {
  _Writer(this.embed, this.audioRef, this.encoding);

  final bool embed;
  final String Function(Sample)? audioRef;
  final WavEncoding encoding;
  final Map<AudioBuffer, String> _refOf = Map.identity();
  final Map<String, AudioBuffer> _bufferOf = {};

  Map<String, Object?> embedded() => {
        for (final e in _bufferOf.entries)
          e.key: {
            'wav': base64Encode(WavCodec.encode(e.value, encoding: encoding)),
          }
      };

  String _ref(Sample s) {
    final known = _refOf[s.buffer];
    if (known != null) return known;
    var ref = audioRef?.call(s) ?? s.name;
    if (embed) {
      final base = (ref == null || ref.isEmpty) ? 'audio' : ref;
      ref = base;
      for (var k = 2; _bufferOf.containsKey(ref); k++) {
        ref = '${base}_$k';
      }
    } else {
      if (ref == null || ref.isEmpty) {
        throw ArgumentError('Sample $s has no audio reference: give it a name, '
            'pass audioRef, or use embedAudio: true.');
      }
      if (_bufferOf.containsKey(ref)) {
        throw ArgumentError('Two different audio buffers have the reference '
            '"$ref". Give the samples distinct names, pass audioRef, or use '
            'embedAudio: true.');
      }
    }
    _refOf[s.buffer] = ref!;
    _bufferOf[ref] = s.buffer;
    return ref;
  }

  Map<String, Object?> envelope(Envelope e) => switch (e) {
        AdsrEnvelope() => {
            'type': 'adsr',
            'attackSeconds': e.attackSeconds,
            'decaySeconds': e.decaySeconds,
            'sustainLevel': e.sustainLevel,
            'releaseSeconds': e.releaseSeconds,
            'curve': e.curve.name,
          },
        AdrEnvelope() => {
            'type': 'adr',
            'attackSeconds': e.attackSeconds,
            'decaySeconds': e.decaySeconds,
            'releaseSeconds': e.releaseSeconds,
            'curve': e.curve.name,
          },
      };

  Map<String, Object?> sample(Sample s) {
    final l = s.loop;
    return {
      'audio': _ref(s),
      if (s.name != null) 'name': s.name,
      'rootNote': s.rootNote,
      'tuneCents': s.tuneCents,
      'gainDb': _db(s.gainDb),
      'startFrame': s.startFrame,
      'endFrame': s.endFrame,
      if (s.id != null) 'id': s.id,
      if (s.attackFrame != null) 'attackFrame': s.attackFrame,
      if (l != null)
        'loop': {
          'startFrame': l.startFrame,
          'endFrame': l.endFrame,
          'crossfadeFrames': l.crossfadeFrames,
          'mode': l.mode.name,
          'crossfadeCurve': l.crossfadeCurve.name,
        },
    };
  }

  Map<String, Object?> zone(SampleZone z) => {
        if (z.name != null) 'name': z.name,
        'lowNote': z.lowNote,
        'highNote': z.highNote,
        'lowVelocity': z.lowVelocity,
        'highVelocity': z.highVelocity,
        if (z.rootNote != null) 'rootNote': z.rootNote,
        'pitchTracking': z.pitchTracking,
        'gainDb': _db(z.gainDb),
        'pan': z.pan,
        if (z.envelope != null) 'envelope': envelope(z.envelope!),
        'triggerMode': z.triggerMode.name,
        'roundRobinMode': z.roundRobinMode.name,
        if (z.chokeGroup != null) 'chokeGroup': z.chokeGroup,
        if (z.roundRobinKey != null) 'roundRobinKey': z.roundRobinKey,
        'samples': [for (final s in z.samples) sample(s)],
      };

  Map<String, Object?> instrument(Instrument i) => {
        'name': i.name,
        'envelope': envelope(i.envelope),
        'gainDb': _db(i.gainDb),
        'pan': i.pan,
        'maxPolyphony': i.maxPolyphony,
        'velocitySensitivity': i.velocityCurve.sensitivity,
        'chokeFadeSeconds': i.chokeFadeSeconds,
        'interpolation': i.interpolation.name,
        'zones': [for (final z in i.zones) zone(z)],
      };
}

// ------------------------------------------------------------------ reader

final class _Reader {
  _Reader(this.doc, this.resolve, this.given);

  final Map<String, Object?> doc;
  final AudioResolver? resolve;
  final Map<String, Instrument> given;
  final Map<String, AudioBuffer> _cache = {};

  Never fail(String path, String message) =>
      throw FormatException('$path: $message');

  void header(String kind) {
    final f = doc['format'];
    if (f != SamplerJson.formatName) {
      fail('$_root.format', 'expected "${SamplerJson.formatName}", got $f');
    }
    final v = integer(doc, 'version', _root);
    if (v < 1 || v > SamplerJson.formatVersion) {
      fail('$_root.version',
          'version $v is not supported (this package reads 1..${SamplerJson.formatVersion})');
    }
    final k = doc['kind'];
    if (k != kind) fail('$_root.kind', 'expected "$kind", got $k');
  }

  void allowKeys(String path, Map<String, Object?> m, Set<String> keys) {
    for (final k in m.keys) {
      if (!keys.contains(k)) {
        fail('$path.$k', 'unknown key (allowed: ${keys.join(', ')})');
      }
    }
  }

  // Typed accessors. Missing keys return the fallback, or fail when none.
  Object? _get(Map<String, Object?> m, String key, String path,
      {required bool required}) {
    final v = m[key];
    if (v == null && required) fail('$path.$key', 'missing');
    return v;
  }

  Map<String, Object?> obj(Map<String, Object?> m, String key, String path) {
    final v = _get(m, key, path, required: true);
    if (v is! Map<String, Object?>) fail('$path.$key', 'expected an object');
    return v;
  }

  List<Object?> list(Map<String, Object?> m, String key, String path,
      {bool required = true}) {
    final v = _get(m, key, path, required: required);
    if (v == null) return const [];
    if (v is! List<Object?>) fail('$path.$key', 'expected a list');
    return v;
  }

  Map<String, Object?> item(Object? v, String path) {
    if (v is! Map<String, Object?>) fail(path, 'expected an object');
    return v;
  }

  int integer(Map<String, Object?> m, String key, String path, [int? def]) {
    final v = _get(m, key, path, required: def == null);
    if (v == null) return def!;
    if (v is! num || !v.isFinite || v != v.truncate()) {
      fail('$path.$key', 'expected an integer, got ${jsonEncode(v)}');
    }
    return v.toInt();
  }

  int? optInt(Map<String, Object?> m, String key, String path) =>
      m[key] == null ? null : integer(m, key, path);

  double number(Map<String, Object?> m, String key, String path, double def,
      {bool allowNegInf = false}) {
    final v = m[key];
    if (v == null) return def;
    if (allowNegInf && v == '-Infinity') return double.negativeInfinity;
    if (v is! num) {
      fail('$path.$key',
          'expected a number${allowNegInf ? ' or "-Infinity"' : ''}, got ${jsonEncode(v)}');
    }
    return v.toDouble();
  }

  double? optNumber(Map<String, Object?> m, String key, String path) =>
      m[key] == null ? null : number(m, key, path, 0);

  double db(Map<String, Object?> m, String key, String path) =>
      number(m, key, path, 0, allowNegInf: true);

  String string(Map<String, Object?> m, String key, String path) {
    final v = _get(m, key, path, required: true);
    if (v is! String) fail('$path.$key', 'expected a string');
    return v;
  }

  String? optString(Map<String, Object?> m, String key, String path) =>
      m[key] == null ? null : string(m, key, path);

  bool boolean(Map<String, Object?> m, String key, String path, bool def) {
    final v = m[key];
    if (v == null) return def;
    if (v is! bool) fail('$path.$key', 'expected true or false');
    return v;
  }

  T enumValue<T extends Enum>(
      Map<String, Object?> m, String key, String path, List<T> values, T def) {
    final v = m[key];
    if (v == null) return def;
    for (final e in values) {
      if (e.name == v) return e;
    }
    fail('$path.$key',
        'expected one of ${values.map((e) => '"${e.name}"').join(', ')}, got ${jsonEncode(v)}');
  }

  /// Runs a constructor, turning its validation errors into
  /// [FormatException]s at [path].
  T build<T>(String path, T Function() f) {
    try {
      return f();
    } on ArgumentError catch (e) {
      fail(
          path,
          '${e.message ?? e}'
          '${e.name != null ? ' (${e.name}: ${e.invalidValue})' : ''}');
    }
  }

  // Audio ---------------------------------------------------------------

  Map<String, Object?> get _embedded {
    final v = doc['embeddedAudio'];
    if (v == null) return const {};
    if (v is! Map<String, Object?>) {
      fail('$_root.embeddedAudio', 'expected an object');
    }
    return v;
  }

  Set<String> externalRefs() {
    final out = <String>{};
    final emb = _embedded;
    void inst(Object? i) {
      if (i is! Map<String, Object?>) return;
      final zones = i['zones'];
      if (zones is! List) return;
      for (final z in zones) {
        if (z is! Map) continue;
        final samples = z['samples'];
        if (samples is! List) continue;
        for (final s in samples) {
          if (s is Map &&
              s['audio'] is String &&
              !emb.containsKey(s['audio'])) {
            out.add(s['audio'] as String);
          }
        }
      }
    }

    inst(doc['instrument']);
    final list = doc['instruments'];
    if (list is List) list.forEach(inst);
    return out;
  }

  AudioBuffer audio(String ref, String path) {
    final cached = _cache[ref];
    if (cached != null) return cached;
    AudioBuffer b;
    final e = _embedded[ref];
    if (e != null) {
      final p = '$_root.embeddedAudio.$ref';
      final m = item(e, p);
      allowKeys(p, m, const {'wav'});
      try {
        b = WavCodec.decode(base64Decode(string(m, 'wav', p)));
      } on FormatException catch (x) {
        fail('$p.wav', 'not base64 WAV data (${x.message})');
      }
    } else {
      final r = resolve;
      if (r == null) {
        fail(path, 'audio "$ref" is not embedded; pass resolveAudio');
      }
      b = r(ref);
    }
    return _cache[ref] = b;
  }

  // Model ---------------------------------------------------------------

  Envelope envelope(Map<String, Object?> m, String path) {
    final type = string(m, 'type', path);
    final curve = enumValue(
        m, 'curve', path, EnvelopeCurve.values, EnvelopeCurve.exponential);
    final Envelope e;
    switch (type) {
      case 'adsr':
        allowKeys(path, m, const {
          'type',
          'attackSeconds',
          'decaySeconds',
          'sustainLevel',
          'releaseSeconds',
          'curve'
        });
        e = AdsrEnvelope(
          attackSeconds: number(m, 'attackSeconds', path, 0),
          decaySeconds: number(m, 'decaySeconds', path, 0),
          sustainLevel: number(m, 'sustainLevel', path, 1),
          releaseSeconds: number(m, 'releaseSeconds', path, 0.05),
          curve: curve,
        );
      case 'adr':
        allowKeys(path, m, const {
          'type',
          'attackSeconds',
          'decaySeconds',
          'releaseSeconds',
          'curve'
        });
        e = AdrEnvelope(
          attackSeconds: number(m, 'attackSeconds', path, 0),
          decaySeconds: number(m, 'decaySeconds', path, 1),
          releaseSeconds: number(m, 'releaseSeconds', path, 0.05),
          curve: curve,
        );
      default:
        fail('$path.type', 'expected "adsr" or "adr", got ${jsonEncode(type)}');
    }
    build(path, e.validate);
    return e;
  }

  Humanize? humanize(Map<String, Object?> parent, String parentPath) {
    if (parent['humanize'] == null) return null;
    final path = '$parentPath.humanize';
    final m = item(parent['humanize'], path);
    allowKeys(path, m, const {
      'timingMs',
      'levelDb',
      'tuneCents',
      'keepFirstNote',
      'keepNoteEnds'
    });
    final h = Humanize(
      timingMs: number(m, 'timingMs', path, 0),
      levelDb: number(m, 'levelDb', path, 0),
      tuneCents: number(m, 'tuneCents', path, 0),
      keepFirstNote: boolean(m, 'keepFirstNote', path, false),
      keepNoteEnds: boolean(m, 'keepNoteEnds', path, false),
    );
    build(path, h.validate);
    return h;
  }

  Sample sample(Map<String, Object?> m, String path) {
    allowKeys(path, m, const {
      'audio',
      'name',
      'rootNote',
      'tuneCents',
      'gainDb',
      'startFrame',
      'endFrame',
      'loop',
      'id',
      'attackFrame'
    });
    final buffer = audio(string(m, 'audio', path), '$path.audio');
    SampleLoop? loop;
    final lm = m['loop'];
    if (lm != null) {
      final lp = '$path.loop';
      final l = item(lm, lp);
      allowKeys(lp, l, const {
        'startFrame',
        'endFrame',
        'crossfadeFrames',
        'mode',
        'crossfadeCurve'
      });
      loop = SampleLoop(
        startFrame: integer(l, 'startFrame', lp),
        endFrame: integer(l, 'endFrame', lp),
        crossfadeFrames: integer(l, 'crossfadeFrames', lp, 0),
        mode: enumValue(
            l, 'mode', lp, SampleLoopMode.values, SampleLoopMode.continuous),
        crossfadeCurve: enumValue(
            l, 'crossfadeCurve', lp, FadeCurve.values, FadeCurve.equalPower),
      );
    }
    return build(
        path,
        () => Sample(
              buffer,
              name: optString(m, 'name', path),
              rootNote: integer(m, 'rootNote', path, 60),
              tuneCents: number(m, 'tuneCents', path, 0),
              gainDb: db(m, 'gainDb', path),
              startFrame: integer(m, 'startFrame', path, 0),
              endFrame: optInt(m, 'endFrame', path),
              loop: loop,
              id: optString(m, 'id', path),
              attackFrame: optInt(m, 'attackFrame', path),
            ));
  }

  SampleZone zone(Map<String, Object?> m, String path) {
    allowKeys(path, m, const {
      'name',
      'lowNote',
      'highNote',
      'lowVelocity',
      'highVelocity',
      'rootNote',
      'pitchTracking',
      'gainDb',
      'pan',
      'envelope',
      'triggerMode',
      'roundRobinMode',
      'chokeGroup',
      'roundRobinKey',
      'samples'
    });
    final raw = list(m, 'samples', path);
    final samples = [
      for (var i = 0; i < raw.length; i++)
        sample(item(raw[i], '$path.samples[$i]'), '$path.samples[$i]')
    ];
    final env = m['envelope'] == null
        ? null
        : envelope(item(m['envelope'], '$path.envelope'), '$path.envelope');
    return build(
        path,
        () => SampleZone(
              samples: samples,
              name: optString(m, 'name', path),
              lowNote: integer(m, 'lowNote', path, 0),
              highNote: integer(m, 'highNote', path, 127),
              lowVelocity: integer(m, 'lowVelocity', path, 1),
              highVelocity: integer(m, 'highVelocity', path, 127),
              rootNote: optInt(m, 'rootNote', path),
              pitchTracking: number(m, 'pitchTracking', path, 1),
              gainDb: db(m, 'gainDb', path),
              pan: number(m, 'pan', path, 0),
              envelope: env,
              triggerMode: enumValue(
                  m, 'triggerMode', path, TriggerMode.values, TriggerMode.gate),
              roundRobinMode: enumValue(m, 'roundRobinMode', path,
                  RoundRobinMode.values, RoundRobinMode.cycle),
              chokeGroup: optInt(m, 'chokeGroup', path),
              roundRobinKey: optString(m, 'roundRobinKey', path),
            ));
  }

  Instrument instrument(Map<String, Object?> m, String path) {
    allowKeys(path, m, const {
      'name',
      'envelope',
      'gainDb',
      'pan',
      'maxPolyphony',
      'velocitySensitivity',
      'chokeFadeSeconds',
      'interpolation',
      'zones'
    });
    final raw = list(m, 'zones', path);
    final zones = [
      for (var i = 0; i < raw.length; i++)
        zone(item(raw[i], '$path.zones[$i]'), '$path.zones[$i]')
    ];
    final env = m['envelope'] == null
        ? const Envelope.adsr()
        : envelope(item(m['envelope'], '$path.envelope'), '$path.envelope');
    return build(
        path,
        () => Instrument(
              name: string(m, 'name', path),
              zones: zones,
              envelope: env,
              gainDb: db(m, 'gainDb', path),
              pan: number(m, 'pan', path, 0),
              maxPolyphony: integer(m, 'maxPolyphony', path, 64),
              velocityCurve: VelocityCurve(
                  sensitivity: number(m, 'velocitySensitivity', path, 1)),
              chokeFadeSeconds: number(m, 'chokeFadeSeconds', path, 0.01),
              interpolation: enumValue(m, 'interpolation', path,
                  Interpolation.values, Interpolation.sinc),
            ));
  }

  Sequence sequence() {
    allowKeys(_root, doc, const {
      'format',
      'version',
      'kind',
      'sequence',
      'instruments',
      'embeddedAudio'
    });
    const ip = '$_root.instruments';
    final rawInst = list(doc, 'instruments', _root, required: false);
    final insts = [
      for (var i = 0; i < rawInst.length; i++)
        instrument(item(rawInst[i], '$ip[$i]'), '$ip[$i]')
    ];
    const sp = '$_root.sequence';
    final s = obj(doc, 'sequence', _root);
    allowKeys(
        sp, s, const {'tempoBpm', 'lengthBeats', 'beatsPerBar', 'tracks'});
    final rawTracks = list(s, 'tracks', sp);
    final tracks = <Track>[];
    for (var i = 0; i < rawTracks.length; i++) {
      final tp = '$sp.tracks[$i]';
      final t = item(rawTracks[i], tp);
      allowKeys(tp, t, const {
        'name',
        'instrument',
        'gainDb',
        'pan',
        'muted',
        'humanize',
        'events'
      });
      final ref = t['instrument'];
      Instrument inst;
      if (ref is num) {
        final k = integer(t, 'instrument', tp);
        if (k < 0 || k >= insts.length) {
          fail('$tp.instrument',
              'index $k is out of range (the document has ${insts.length} instrument(s))');
        }
        inst = insts[k];
      } else if (ref is String) {
        final found = given[ref] ?? _byName(insts, ref, tp);
        if (found == null) {
          fail('$tp.instrument',
              'no instrument named "$ref" (pass it in instruments:)');
        }
        inst = found;
      } else {
        fail('$tp.instrument', 'expected an index or an instrument name');
      }
      final rawEvents = list(t, 'events', tp, required: false);
      final events = <NoteEvent>[];
      for (var j = 0; j < rawEvents.length; j++) {
        final ep = '$tp.events[$j]';
        final e = item(rawEvents[j], ep);
        allowKeys(ep, e, const {
          'note',
          'startBeat',
          'durationBeats',
          'velocity',
          'detuneCents',
          'gainDb',
          'humanize'
        });
        final ev = NoteEvent(
          note: integer(e, 'note', ep),
          startBeat: number(e, 'startBeat', ep, double.nan),
          durationBeats: number(e, 'durationBeats', ep, double.nan),
          velocity: integer(e, 'velocity', ep, 100),
          detuneCents: number(e, 'detuneCents', ep, 0),
          gainDb: db(e, 'gainDb', ep),
          humanize: humanize(e, ep),
        );
        if (e['startBeat'] == null) fail('$ep.startBeat', 'missing');
        if (e['durationBeats'] == null) fail('$ep.durationBeats', 'missing');
        build(ep, ev.validate);
        events.add(ev);
      }
      tracks.add(build(
          tp,
          () => Track(
                instrument: inst,
                events: events,
                name: optString(t, 'name', tp),
                gainDb: db(t, 'gainDb', tp),
                pan: number(t, 'pan', tp, 0),
                muted: boolean(t, 'muted', tp, false),
                humanize: humanize(t, tp),
              )));
    }
    return build(
        sp,
        () => Sequence(
              tracks: tracks,
              tempoBpm: number(s, 'tempoBpm', sp, 120),
              lengthBeats: optNumber(s, 'lengthBeats', sp),
              beatsPerBar: integer(s, 'beatsPerBar', sp, 4),
            ));
  }

  Instrument? _byName(List<Instrument> insts, String name, String path) {
    final hits = insts.where((i) => i.name == name).toList();
    if (hits.length > 1) {
      fail('$path.instrument',
          '${hits.length} instruments are named "$name"; use an index');
    }
    return hits.isEmpty ? null : hits.single;
  }
}
