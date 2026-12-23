import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:test/test.dart';

const sr = 22050;

AudioBuffer sine(double hz, double seconds, {int channels = 1}) {
  final n = (seconds * sr).round();
  return AudioBuffer([
    for (var c = 0; c < channels; c++)
      Float32List.fromList(List.generate(
          n, (i) => 0.4 * math.sin(2 * math.pi * hz * i / sr + c))),
  ], sampleRate: sr);
}

AudioBuffer hit(int seed) {
  final r = math.Random(seed);
  final d = Float32List(2000);
  for (var i = 0; i < d.length; i++) {
    d[i] = (r.nextDouble() * 2 - 1) * (1 - i / d.length);
  }
  return AudioBuffer.mono(d, sampleRate: sr);
}

late Map<String, AudioBuffer> buffers;
late Instrument drums, keys;
late Sequence song;

void build() {
  buffers = {
    'kick_1': hit(1),
    'kick_2': hit(2),
    'hat': hit(3),
    'c4': sine(261.63, 1.0, channels: 2),
    'g4': sine(392.0, 1.0, channels: 2),
  };
  Sample s(String n, {int root = 60, SampleLoop? loop}) =>
      Sample(buffers[n]!, name: n, rootNote: root, loop: loop);
  drums = Instrument(
    name: 'Drums',
    zones: KeyMapper.drumKit({
      GmDrums.kick: [s('kick_1'), s('kick_2')],
      GmDrums.closedHiHat: [s('hat')],
      GmDrums.openHiHat: [s('hat').copyWith(gainDb: -3, tuneCents: 20)],
    }, chokeGroups: {
      42: 1,
      46: 1
    }, names: {
      36: 'Kick'
    }, pan: {
      42: 0.3
    }),
    envelope: Envelope.none,
    maxPolyphony: 16,
  );
  keys = Instrument(
    name: 'Keys',
    zones: [
      ...KeyMapper.spread({
        60: [
          s('c4',
              loop: const SampleLoop(
                  startFrame: 4410,
                  endFrame: 15435,
                  crossfadeFrames: 2205,
                  mode: SampleLoopMode.sustain,
                  crossfadeCurve: FadeCurve.sCurve))
        ],
        67: [s('g4', root: 67)],
      }, lowNote: 48, highNote: 84, highVelocity: 90),
      SampleZone(
        samples: [s('g4', root: 67).copyWith(startFrame: 100, endFrame: 20000)],
        lowVelocity: 91,
        gainDb: double.negativeInfinity,
        envelope: const Envelope.adr(
            attackSeconds: 0.01,
            decaySeconds: 0.5,
            curve: EnvelopeCurve.linear),
      ),
    ],
    envelope: const Envelope.adsr(
        attackSeconds: 0.005,
        decaySeconds: 0.2,
        sustainLevel: 0.6,
        releaseSeconds: 0.3),
    gainDb: -2,
    pan: -0.1,
    velocityCurve: const VelocityCurve(sensitivity: 0.5),
    chokeFadeSeconds: 0.02,
    interpolation: Interpolation.cubic,
  );
  song = Sequence(tempoBpm: 132, lengthBeats: 8, beatsPerBar: 4, tracks: [
    Track(instrument: drums, events: [
      ...StepPattern.parse('x...x...x...x.x.|x...x...x...x...', note: 36),
      ...StepPattern.parse('xxxxxxxxxxxxxxxo|xxxxxxxxxxxxxxXx', note: 42),
      const NoteEvent(note: 46, startBeat: 3.5, durationBeats: 0.5),
    ]),
    Track(instrument: keys, gainDb: -4, pan: 0.2, events: [
      ...StepPattern.chord([60, 64, 67], startBeat: 0, durationBeats: 3),
      const NoteEvent(
          note: 72,
          startBeat: 4,
          durationBeats: 1.5,
          velocity: 120,
          detuneCents: -7),
    ]),
    Track(instrument: keys, name: 'Keys 2', muted: true, events: [
      const NoteEvent(note: 55, startBeat: 1, durationBeats: 1),
    ]),
  ]);
}

Float32List render(Sequence s) => const SequenceRenderer()
    .render(s, const RenderOptions(sampleRate: sr))
    .buffer
    .channel(0);

void expectSameAudio(Float32List a, Float32List b) {
  expect(a.length, b.length);
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) fail('frame $i differs: ${a[i]} vs ${b[i]}');
  }
}

void main() {
  setUp(build);

  group('round trip', () {
    test('sequence with references renders bit-identically', () {
      final json = SamplerJson.sequenceToJson(song);
      final text = SamplerJson.encode(json);
      expect(text, isNot(contains('embeddedAudio')));
      final doc = SamplerJson.decode(text);
      expect(SamplerJson.audioRefs(doc), buffers.keys.toSet());
      final calls = <String>[];
      final loaded = SamplerJson.sequenceFromJson(doc, resolveAudio: (r) {
        calls.add(r);
        return buffers[r]!;
      });
      expect(calls.toSet().length, calls.length, reason: 'once per ref');
      expect(loaded.tracks, hasLength(3));
      expect(
          identical(loaded.tracks[1].instrument, loaded.tracks[2].instrument),
          isTrue);
      expect(loaded.tracks[2].muted, isTrue);
      expect(loaded.explicitLengthBeats, 8);
      expectSameAudio(render(loaded), render(song));
      // Saving again gives the same document.
      expect(SamplerJson.encode(SamplerJson.sequenceToJson(loaded)), text);
    });

    test('embedded audio is self-contained and exact', () {
      final json = SamplerJson.sequenceToJson(song, embedAudio: true);
      final doc = SamplerJson.decode(SamplerJson.encode(json, pretty: false));
      expect(SamplerJson.audioRefs(doc), isEmpty);
      final loaded = SamplerJson.sequenceFromJson(doc);
      expectSameAudio(render(loaded), render(song));
      final st = loaded.tracks[1].instrument.zones.first.samples.first;
      expect(st.buffer.channelCount, 2);
      expect(st.loop!.crossfadeCurve, FadeCurve.sCurve);
    });

    test('instrument round trip keeps every setting', () {
      final json = SamplerJson.instrumentToJson(keys);
      final k = SamplerJson.instrumentFromJson(
          SamplerJson.decode(SamplerJson.encode(json)),
          resolveAudio: (r) => buffers[r]!);
      expect(k.name, 'Keys');
      expect(k.gainDb, -2);
      expect(k.pan, -0.1);
      expect(k.velocityCurve.sensitivity, 0.5);
      expect(k.chokeFadeSeconds, 0.02);
      expect(k.interpolation, Interpolation.cubic);
      expect(k.envelope, isA<AdsrEnvelope>());
      expect(k.envelope.sustainLevel, 0.6);
      final last = k.zones.last;
      expect(last.gainDb, double.negativeInfinity);
      expect(last.envelope, isA<AdrEnvelope>());
      expect(last.envelope!.curve, EnvelopeCurve.linear);
      expect(last.samples.single.startFrame, 100);
      expect(last.samples.single.endFrame, 20000);
      final d = SamplerJson.instrumentFromJson(
          SamplerJson.instrumentToJson(drums),
          resolveAudio: (r) => buffers[r]!);
      expect(d.zones.map((z) => z.chokeGroup), [null, 1, 1]);
      expect(d.zones.first.name, 'Kick');
      expect(d.zones.first.roundRobinMode, RoundRobinMode.randomNoRepeat);
      expect(d.zones[2].samples.single.tuneCents, 20);
      expectSameAudio(
          const SequenceRenderer()
              .renderNote(d,
                  note: 36,
                  durationSeconds: 0.1,
                  options: const RenderOptions(sampleRate: sr))
              .channel(0),
          const SequenceRenderer()
              .renderNote(drums,
                  note: 36,
                  durationSeconds: 0.1,
                  options: const RenderOptions(sampleRate: sr))
              .channel(0));
    });

    test('async loader loads each reference once', () async {
      final json = SamplerJson.sequenceToJson(song);
      final seen = <String>[];
      final loaded =
          await SamplerJson.sequenceFromJsonAsync(json, loadAudio: (r) async {
        seen.add(r);
        return buffers[r]!;
      });
      expect(seen..sort(), buffers.keys.toList()..sort());
      expectSameAudio(render(loaded), render(song));
      final inst = await SamplerJson.instrumentFromJsonAsync(
          SamplerJson.instrumentToJson(drums),
          loadAudio: (r) async => buffers[r]!);
      expect(inst.zones, hasLength(3));
    });

    test('sequence without instruments uses the caller\'s', () {
      final json = SamplerJson.sequenceToJson(song, includeInstruments: false);
      expect(json.containsKey('instruments'), isFalse);
      expect(SamplerJson.audioRefs(json), isEmpty);
      final loaded = SamplerJson.sequenceFromJson(json,
          instruments: {'Drums': drums, 'Keys': keys});
      expect(identical(loaded.tracks.first.instrument, drums), isTrue);
      expectSameAudio(render(loaded), render(song));
      expect(
          () => SamplerJson.sequenceFromJson(json, instruments: {'Keys': keys}),
          throwsA(isA<FormatException>().having((e) => e.message, 'message',
              contains('no instrument named "Drums"'))));
    });

    test('implicit length stays implicit', () {
      final s = Sequence(tracks: [
        Track(instrument: drums, events: StepPattern.parse('x.x.x', note: 36)),
      ]);
      final json = SamplerJson.sequenceToJson(s, embedAudio: true);
      expect((json['sequence'] as Map).containsKey('lengthBeats'), isFalse);
      final l = SamplerJson.sequenceFromJson(json);
      expect(l.explicitLengthBeats, isNull);
      expect(l.lengthBeats, 4);
    });
  });

  group('audio references', () {
    test('unnamed samples need audioRef or embedding', () {
      final inst = Instrument(name: 'x', zones: [
        SampleZone(samples: [Sample(hit(1))]),
      ]);
      expect(() => SamplerJson.instrumentToJson(inst), throwsArgumentError);
      final j = SamplerJson.instrumentToJson(inst, audioRef: (_) => 'a.wav');
      expect(SamplerJson.audioRefs(j), {'a.wav'});
      final e = SamplerJson.instrumentToJson(inst, embedAudio: true);
      expect((e['embeddedAudio'] as Map).keys, ['audio']);
    });

    test('clashing names: error by reference, unique when embedded', () {
      final inst = Instrument(name: 'x', zones: [
        SampleZone(samples: [
          Sample(hit(1), name: 'snare'),
          Sample(hit(2), name: 'snare'),
        ]),
      ]);
      expect(() => SamplerJson.instrumentToJson(inst), throwsArgumentError);
      final e = SamplerJson.instrumentToJson(inst, embedAudio: true);
      expect((e['embeddedAudio'] as Map).keys, ['snare', 'snare_2']);
      final l = SamplerJson.instrumentFromJson(e);
      final a = l.zones.single.samples;
      expect(a[0].buffer.channel(0)[5], hit(1).channel(0)[5]);
      expect(a[1].buffer.channel(0)[5], hit(2).channel(0)[5]);
    });

    test('shared buffers stay shared after loading', () {
      final l = SamplerJson.instrumentFromJson(
          SamplerJson.instrumentToJson(drums, embedAudio: true));
      expect(
          identical(l.zones[1].samples.single.buffer,
              l.zones[2].samples.single.buffer),
          isTrue);
    });

    test('pcm16 embedding is smaller', () {
      final f = SamplerJson.encode(
          SamplerJson.instrumentToJson(keys, embedAudio: true));
      final p = SamplerJson.encode(SamplerJson.instrumentToJson(keys,
          embedAudio: true, embedEncoding: WavEncoding.pcm16));
      expect(p.length, lessThan(f.length * 0.6));
    });

    test('missing audio is reported', () {
      final json = SamplerJson.instrumentToJson(drums);
      expect(
          () => SamplerJson.instrumentFromJson(json),
          throwsA(isA<FormatException>().having((e) => e.message, 'message',
              contains('audio "kick_1" is not embedded'))));
    });
  });

  group('hand-written documents', () {
    Map<String, Object?> doc(Map<String, Object?> instrument) => {
          'format': 'sampler_x',
          'version': 1,
          'kind': 'instrument',
          'instrument': instrument,
        };
    AudioBuffer res(String r) => buffers[r]!;

    test('minimal document uses defaults', () {
      final i = SamplerJson.instrumentFromJson(
          doc({
            'name': 'Min',
            'zones': [
              {
                'samples': [
                  {'audio': 'c4'}
                ]
              }
            ],
          }),
          resolveAudio: res);
      expect(i.maxPolyphony, 64);
      expect(i.interpolation, Interpolation.sinc);
      final z = i.zones.single;
      expect([z.lowNote, z.highNote, z.lowVelocity, z.highVelocity],
          [0, 127, 1, 127]);
      expect(z.samples.single.rootNote, 60);
      expect(z.samples.single.endFrame, buffers['c4']!.frameCount);
    });

    void bad(Map<String, Object?> json, String path, [String? text]) {
      expect(
          () => SamplerJson.instrumentFromJson(json, resolveAudio: res),
          throwsA(isA<FormatException>().having((e) => e.message, 'message',
              allOf(startsWith(path), contains(text ?? '')))));
    }

    Map<String, Object?> zoneWith(Map<String, Object?> zone,
            [Map<String, Object?> sample = const {}]) =>
        doc({
          'name': 'Bad',
          'zones': [
            {
              ...zone,
              'samples': [
                {'audio': 'c4', ...sample}
              ]
            }
          ],
        });

    test('errors name the JSON path', () {
      bad(zoneWith({'lowNot': 3}), r'$.instrument.zones[0].lowNot',
          'unknown key');
      bad(zoneWith({'lowNote': 60.5}), r'$.instrument.zones[0].lowNote',
          'expected an integer');
      bad(zoneWith({'lowNote': 200}), r'$.instrument.zones[0]', 'lowNote');
      bad(zoneWith({'triggerMode': 'oneshot'}),
          r'$.instrument.zones[0].triggerMode', '"oneShot"');
      bad(zoneWith({}, {'rootNote': '60'}),
          r'$.instrument.zones[0].samples[0].rootNote');
      bad(zoneWith({}, {'endFrame': 999999}),
          r'$.instrument.zones[0].samples[0]');
      bad(
          zoneWith({
            'envelope': {'type': 'adsr', 'sustainLevel': 2}
          }),
          r'$.instrument.zones[0].envelope',
          'sustainLevel');
      bad(
          zoneWith({
            'envelope': {'type': 'ar'}
          }),
          r'$.instrument.zones[0].envelope.type');

      bad({...zoneWith({}), 'version': 2}, r'$.version', 'not supported');
      bad({...zoneWith({}), 'kind': 'sequence'}, r'$.kind');
      bad({...zoneWith({}), 'format': 'other'}, r'$.format');
    });

    test('sequence errors name the JSON path', () {
      final base = SamplerJson.sequenceToJson(song);
      Map<String, Object?> withEvent(Map<String, Object?> e) {
        final j = SamplerJson.decode(SamplerJson.encode(base));
        final t = ((j['sequence'] as Map)['tracks'] as List)[0] as Map;
        t['events'] = [e];
        return j;
      }

      void badSeq(Map<String, Object?> j, String path) => expect(
          () => SamplerJson.sequenceFromJson(j, resolveAudio: res),
          throwsA(isA<FormatException>()
              .having((e) => e.message, 'message', startsWith(path))));

      badSeq(withEvent({'note': 36, 'durationBeats': 1}),
          r'$.sequence.tracks[0].events[0].startBeat');
      badSeq(withEvent({'note': 36, 'startBeat': 0, 'durationBeats': 0}),
          r'$.sequence.tracks[0].events[0]');
      badSeq(
          withEvent({'note': 36, 'startBeat': 0, 'durationBeats': 1, 'vel': 9}),
          r'$.sequence.tracks[0].events[0].vel');
      final j = SamplerJson.decode(SamplerJson.encode(base));
      (((j['sequence'] as Map)['tracks'] as List)[0] as Map)['instrument'] = 5;
      badSeq(j, r'$.sequence.tracks[0].instrument');
      final t = SamplerJson.decode(SamplerJson.encode(base));
      (t['sequence'] as Map)['tempoBpm'] = 0;
      badSeq(t, r'$.sequence');
    });

    test('tracks may name document instruments', () {
      final j = SamplerJson.decode(SamplerJson.encode(
          SamplerJson.sequenceToJson(song, embedAudio: true)));
      for (final t in (j['sequence'] as Map)['tracks'] as List) {
        final m = t as Map;
        m['instrument'] = m['instrument'] == 0 ? 'Drums' : 'Keys';
      }
      final l = SamplerJson.sequenceFromJson(j);
      expectSameAudio(render(l), render(song));
    });

    test('decode rejects non-objects', () {
      expect(() => SamplerJson.decode('[1]'), throwsFormatException);
      expect(() => SamplerJson.decode('{'), throwsFormatException);
    });
  });
}
