import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sampler_x/sampler_x.dart';

import 'loop_player.dart';

import 'demo_song.dart';
import 'library.dart';
import 'save.dart';

/// One automated check. [run] returns a detail string or throws on failure.
class SelfTestCase {
  const SelfTestCase(this.name, this.run);
  final String name;
  final Future<String> Function() run;
}

class CheckFailed implements Exception {
  CheckFailed(this.message);
  final String message;
  @override
  String toString() => message;
}

void check(bool ok, String message) {
  if (!ok) throw CheckFailed(message);
}

const _renderer = SequenceRenderer();

/// Fundamental frequency by normalized autocorrelation (40 Hz..2 kHz).
double detectHz(Float32List x, int sr, int start, int len) {
  final minLag = sr ~/ 2000, maxLag = sr ~/ 40;
  final corr = Float64List(maxLag + 2);
  for (var lag = minLag; lag <= maxLag + 1; lag++) {
    var s = 0.0, e1 = 0.0, e2 = 0.0;
    for (var i = start; i < start + len; i++) {
      s += x[i] * x[i + lag];
      e1 += x[i] * x[i];
      e2 += x[i + lag] * x[i + lag];
    }
    corr[lag] = s / math.sqrt(e1 * e2 + 1e-20);
  }
  final maxC = corr.reduce(math.max);
  for (var lag = minLag + 1; lag <= maxLag; lag++) {
    if (corr[lag] > 0.9 * maxC && corr[lag] >= corr[lag - 1] && corr[lag] >= corr[lag + 1]) {
      final a = corr[lag - 1], b = corr[lag], c = corr[lag + 1];
      final p = 0.5 * (a - c) / (a - 2 * b + c);
      return sr / (lag + p);
    }
  }
  return 0;
}

double _maxJump(Float32List x, [int from = 1, int? to]) {
  var m = 0.0;
  for (var i = math.max(1, from); i < (to ?? x.length); i++) {
    m = math.max(m, (x[i] - x[i - 1]).abs());
  }
  return m;
}

String _db(double v) => v.toStringAsFixed(2);

/// Builds the full list of checks against the loaded [lib].
List<SelfTestCase> buildSelfTests(SampleLibrary lib) {
  final drums = lib.buildDrums(mode: RoundRobinMode.cycle);
  final marimba = lib.buildMarimba();
  final sr = 44100;

  return [
    SelfTestCase('Decode every sample file', () async {
      final n = lib.allFiles.length;
      check(n == 74, 'expected 74 MP3 files, decoded $n');
      final groups = lib.drumGroups.map((k, v) => MapEntry(k, v.length));
      check(drumSounds.every((d) => groups.containsKey(d.prefix)), 'missing drum groups: $groups');
      check(lib.marimba.length == 3, 'expected 3 marimba velocity layers');
      check(lib.marimba.values.every((v) => v.length == 10), 'expected 10 marimba roots per layer');
      return '$n files in ${lib.loadMillis} ms; drum groups $groups';
    }),
    SelfTestCase('WAV encode/decode round trip with loop chunk', () async {
      final b = lib.drumGroups['KD']!.first.buffer;
      final bytes = WavCodec.encode(b, encoding: WavEncoding.float32, loops: const [WavLoop(startFrame: 10, endFrame: 1000)], midiRootNote: 36);
      final back = WavCodec.decode(bytes);
      final info = WavCodec.inspect(bytes);
      for (var i = 0; i < b.frameCount; i += 101) {
        check(back.channel(0)[i] == b.channel(0)[i], 'sample $i differs');
      }
      check(info.loops.single.endFrame == 1000 && info.midiRootNote == 36, 'smpl chunk lost');
      return 'bit exact, smpl loop + root preserved';
    }),
    SelfTestCase('Fade in / fade out reach silence', () async {
      final b = lib.drumGroups['RC']!.first.buffer;
      final f = AudioProcessor.fadeOut(AudioProcessor.fadeIn(b, 0.01), 0.5);
      check(f.channel(0).first == 0 && f.channel(f.channelCount - 1).last == 0, 'edges not silent');
      check(LoudnessMeter.peakDb(f) <= LoudnessMeter.peakDb(b) + 1e-6, 'fade raised level');
      return 'first/last frame = 0';
    }),
    SelfTestCase('Normalize by peak, RMS and LUFS', () async {
      // A sustained sample: on a short hit, raising the level lets quiet
      // blocks pass the absolute -70 LUFS gate, which moves the result.
      final b = lib.marimba['loud']!.values.first.buffer;
      final p = LoudnessMeter.peakDb(AudioProcessor.normalize(b, mode: NormalizationMode.peak, targetDb: -1));
      final r = LoudnessMeter.rmsDb(AudioProcessor.normalize(b, mode: NormalizationMode.rms, targetDb: -20));
      final l = LoudnessMeter.integratedLufs(
          AudioProcessor.normalize(b, mode: NormalizationMode.lufs, targetDb: -23));
      check((p + 1).abs() < 0.01, 'peak $p');
      check((r + 20).abs() < 0.01, 'rms $r');
      check((l + 23).abs() < 0.05, 'lufs $l');
      return 'peak ${_db(p)} dBFS, RMS ${_db(r)} dBFS, ${_db(l)} LUFS';
    }),
    SelfTestCase('Marimba velocity layers get louder', () async {
      final out = <String>[];
      var previous = double.negativeInfinity;
      for (final (velocity, layer) in [(30, 'soft'), (80, 'med'), (120, 'loud')]) {
        final zone = marimba.zonesFor(60, velocity).single;
        check(zone.samples.single.name!.endsWith('_$layer.mp3'), 'velocity $velocity picked ${zone.samples.single.name}');
        final lufs = LoudnessMeter.integratedLufs(
            _renderer.renderNote(marimba, note: 60, velocity: velocity, durationSeconds: 1));
        check(lufs > previous + 1, 'velocity $velocity not louder: ${_db(lufs)} LUFS');
        previous = lufs;
        out.add('$layer ${_db(lufs)} LUFS');
      }
      return out.join(', ');
    }),
    SelfTestCase('Pitch-shifting fills the MIDI range accurately', () async {
      final results = <String>[];
      for (final note in [38, 50, 62, 74, 86]) {
        final b = _renderer.renderNote(marimba, note: note, durationSeconds: 1,
            options: const RenderOptions(channels: 1));
        final hz = detectHz(b.channel(0), sr, 4000, 8192);
        final cents = 1200 * math.log(hz / midiNoteToFrequency(note)) / math.ln2;
        check(cents.abs() < 25, 'note $note: $hz Hz ($cents cents)');
        results.add('${NoteNames.name(note)} ${hz.toStringAsFixed(1)} Hz');
      }
      check(marimba.playableNotes.length == 61, 'range should be C2..C7');
      return results.join(', ');
    }),
    SelfTestCase('Round robins cycle through variations', () async {
      // One hit more than there are variations, 2 s apart so the snare
      // tails (at most 1.2 s) never overlap the next hit.
      final variations = lib.drumGroups['SD']!.length;
      final hits = variations + 1;
      final seq = Sequence(tempoBpm: 30, lengthBeats: hits.toDouble(), tracks: [
        Track(instrument: drums, events: StepPattern.parse('x' * hits, note: GmDrums.snare, stepBeats: 1)),
      ]);
      final ch = _renderer.render(seq, const RenderOptions(channels: 1)).buffer.channel(0);
      final hitFrames = 2 * sr;
      List<double> sig(int k) => [for (var i = 0; i < 64; i++) ch[k * hitFrames + 100 + i * 37]];
      final distinct = <String>{};
      for (var k = 0; k < hits; k++) {
        distinct.add(sig(k).map((v) => v.toStringAsFixed(4)).join(','));
      }
      check(distinct.length == variations, 'expected $variations distinct snare hits then repeat, got ${distinct.length}');
      check(sig(variations).join() == sig(0).join(), 'hit $hits should repeat hit 1');
      return '$hits hits used ${distinct.length} different samples ($variations variations, cycle)';
    }),
    SelfTestCase('Velocity layers pick ghost samples', () async {
      final loud = _renderer.renderNote(drums, note: GmDrums.snare, velocity: 120, durationSeconds: 0.5);
      final ghost = _renderer.renderNote(drums, note: GmDrums.snare, velocity: ghostMaxVelocity, durationSeconds: 0.5);
      final diff = LoudnessMeter.peakDb(loud) - LoudnessMeter.peakDb(ghost);
      check(diff > 12, 'ghost only ${_db(diff)} dB quieter');
      return 'ghost layer ${_db(diff)} dB below the normal hit';
    }),
    SelfTestCase('Hi-hat choke cuts the open hat', () async {
      final seq = Sequence(tempoBpm: 60, lengthBeats: 2, tracks: [
        Track(instrument: drums, events: const [
          NoteEvent(note: GmDrums.openHiHat, startBeat: 0, durationBeats: 0.1),
          NoteEvent(note: GmDrums.closedHiHat, startBeat: 0.5, durationBeats: 0.1, velocity: 1),
        ]),
      ]);
      final b = _renderer.render(seq).buffer;
      final unchoked = _renderer.renderNote(drums, note: GmDrums.openHiHat, durationSeconds: 0.1);
      final after = LoudnessMeter.rmsDb(b.slice(sr ~/ 2 + 2000, sr));
      final ref = LoudnessMeter.rmsDb(unchoked.slice(sr ~/ 2 + 2000, sr));
      check(after < ref - 6, 'open hat still rings: ${_db(after)} vs ${_db(ref)}');
      return 'after choke ${_db(after)} dBFS RMS vs ${_db(ref)} without';
    }),
    SelfTestCase('ADSR holds, ADR decays while held', () async {
      final adsr = marimba.copyWith(envelope: const Envelope.adsr(attackSeconds: 0.05, decaySeconds: 0.2, sustainLevel: 0.5, releaseSeconds: 0.3));
      final adr = marimba.copyWith(envelope: const Envelope.adr(decaySeconds: 0.4, releaseSeconds: 0.1));
      final a = _renderer.renderNote(adsr, note: 60, durationSeconds: 1.0, options: const RenderOptions(channels: 1));
      final d = _renderer.renderNote(adr, note: 60, durationSeconds: 1.0, options: const RenderOptions(channels: 1));
      check(a.channel(0)[0] == 0, 'attack should start at 0');
      check(a.durationSeconds > 1.25 && a.durationSeconds < 1.35, 'ADSR length ${a.durationSeconds}');
      final afterDecay = LoudnessMeter.peak(d.slice((0.41 * sr).round()));
      check(afterDecay == 0, 'ADR should be silent after its 0.4 s decay while held');
      return 'ADSR ${a.durationSeconds.toStringAsFixed(2)} s (1 s + 0.3 s release), '
          'ADR silent after 0.40 s although held 1 s';
    }),
    SelfTestCase('Seamless sample loop sustains a decaying note', () async {
      final looped = marimba.copyWith(
          zones: lib.buildMarimba(loopFor: (s) => SampleLoop.fromSeconds(
                  startSeconds: 0.6, endSeconds: 1.6, crossfadeSeconds: 0.15, sampleRate: s.sampleRate))
              .zones,
          envelope: const Envelope.adsr(releaseSeconds: 0.2));
      final b = _renderer.renderNote(looped, note: 57, velocity: 127, durationSeconds: 12,
          options: const RenderOptions(channels: 1));
      final late = LoudnessMeter.rmsDb(b.slice(10 * sr, 11 * sr));
      final early = LoudnessMeter.rmsDb(b.slice(sr, 2 * sr));
      final ch = b.channel(0);
      final jump = _maxJump(ch, sr, 11 * sr);
      final natural = _maxJump(ch, 100, sr);
      check(late > early - 3, 'loop lost level: ${_db(late)} vs ${_db(early)}');
      check(jump <= natural * 1.05, 'click: jump $jump vs natural $natural');
      return 'level after 10 s ${_db(late)} dBFS vs ${_db(early)} at 1 s; '
          'max step ${jump.toStringAsFixed(4)} ≤ attack step ${natural.toStringAsFixed(4)}';
    }),
    SelfTestCase('Sequence renders at the requested tempo', () async {
      final song = buildDemoSong(drums: drums, marimba: marimba);
      final out = <String>[];
      for (final bpm in [80.0, 100.0, 140.0]) {
        final r = _renderer.render(song, RenderOptions(tempoBpm: bpm, mode: RenderMode.loop, maxTailSeconds: 3));
        final expected = (32 * 60 / bpm * sr).round();
        check(r.buffer.frameCount == expected, '$bpm BPM: ${r.buffer.frameCount} != $expected');
        out.add('${bpm.round()} BPM → ${r.durationSeconds.toStringAsFixed(2)} s');
      }
      return out.join(', ');
    }),
    SelfTestCase('Loop render wraps tails for a gapless seam', () async {
      final song = buildDemoSong(drums: drums, marimba: marimba);
      final loop = _renderer.render(song, const RenderOptions(mode: RenderMode.loop));
      final one = _renderer.render(song, const RenderOptions(mode: RenderMode.oneShot));
      final n = loop.buffer.frameCount;
      // Loop start = one-shot start + one-shot tail (what plays after the end).
      var maxErr = 0.0;
      for (var i = 0; i < math.min(n, one.buffer.frameCount - n); i += 13) {
        final expected = one.buffer.channel(0)[i] + one.buffer.channel(0)[n + i];
        maxErr = math.max(maxErr, (loop.buffer.channel(0)[i] - expected).abs());
      }
      check(maxErr < 1e-5, 'wrap mismatch $maxErr');
      final l = loop.buffer.channel(0);
      final seam = (l[0] - l[n - 1]).abs();
      check(seam < _maxJump(l) + 1e-9, 'seam jump $seam');
      check(WavCodec.inspect(loop.toWav()).loops.single.endFrame == n, 'no loop chunk');
      return 'tail ${(one.buffer.frameCount - n) / sr} s wrapped; seam step ${seam.toStringAsFixed(4)}';
    }),
    SelfTestCase('Mix normalization and clip reporting', () async {
      final song = buildDemoSong(drums: drums, marimba: marimba);
      final loud = _renderer.render(song, const RenderOptions(masterGainDb: 18));
      final norm = _renderer.render(song, const RenderOptions(normalizeMode: NormalizationMode.lufs, normalizeTargetDb: -14, peakCeilingDb: -1));
      check(loud.clipped, 'expected clipping at +18 dB');
      check(!norm.clipped && norm.peakDb <= -0.99, 'normalized render clipped');
      return '+18 dB clipped=${loud.clipped}; normalized ${_db(LoudnessMeter.integratedLufs(norm.buffer))} LUFS, '
          'peak ${_db(norm.peakDb)} dBFS';
    }),
    SelfTestCase('Deterministic renders (seeded round robins)', () async {
      final kit = lib.buildDrums();
      final song = buildDemoSong(drums: kit, marimba: marimba, arpOn: false, bassOn: false);
      final a = _renderer.render(song, const RenderOptions(seed: 3)).toWav();
      final b = _renderer.render(song, const RenderOptions(seed: 3)).toWav();
      final c = _renderer.render(song, const RenderOptions(seed: 4)).toWav();
      var same = a.length == b.length;
      for (var i = 0; same && i < a.length; i++) {
        same = a[i] == b[i];
      }
      var differs = false;
      for (var i = 0; !differs && i < math.min(a.length, c.length); i++) {
        differs = a[i] != c[i];
      }
      check(same, 'same seed produced different output');
      check(differs, 'different seeds produced identical output');
      return 'seed 3 twice = identical bytes; seed 4 differs';
    }),
    SelfTestCase('Round robins and humanizing continue across renders', () async {
      // The kit is rebuilt for every take; the memory follows it by key.
      final memory = RoundRobinMemory();
      Sequence fill() => Sequence(tempoBpm: 120, lengthBeats: 2, tracks: [
            Track(
                instrument: lib.buildDrums(),
                events: StepPattern.parse('x.x.x.xx', note: GmDrums.snare)),
          ]);
      const opts = RenderOptions(channels: 1, humanize: Humanize(timingMs: 4, levelDb: 1.5, tuneCents: 3));
      int? last;
      final takes = <String>{};
      for (var take = 0; take < 6; take++) {
        final r = _renderer.render(fill(), opts.copyWith(roundRobinMemory: memory));
        for (final n in r.plan!.notes) {
          final s = n.layers.single.sample;
          check(s != last, 'take $take repeated snare variation $s');
          last = s;
          check(n.humanizeLevelDb.abs() <= 1.5 && n.humanizeCents.abs() <= 3, 'humanize out of range');
        }
        final ch = r.buffer.channel(0);
        takes.add([for (var i = 0; i < ch.length; i += 997) ch[i].toStringAsFixed(5)].join());
      }
      check(takes.length == 6, 'takes are not all different');
      final copy = memory.copy();
      final a = _renderer.render(fill(), opts.copyWith(roundRobinMemory: memory)).buffer.channel(0);
      final b = _renderer.render(fill(), opts.copyWith(roundRobinMemory: copy)).buffer.channel(0);
      var same = a.length == b.length;
      for (var i = 0; same && i < a.length; i++) {
        same = a[i] == b[i];
      }
      check(same, 'same memory state rendered differently');
      return '6 takes of 5 snares: no variation twice in a row, all takes different; '
          'same memory state = identical take';
    }),
    SelfTestCase('Save and load instruments and the song as JSON', () async {
      final song = buildDemoSong(drums: drums, marimba: marimba);
      // By reference: samples are named after their files; the app maps
      // each name back to the audio it already loaded.
      final byName = <String, AudioBuffer>{
        for (final i in [drums, marimba])
          for (final z in i.zones)
            for (final s in z.samples) s.name!: s.buffer,
      };
      final text = SamplerJson.encode(SamplerJson.sequenceToJson(song));
      final loaded = SamplerJson.sequenceFromJson(SamplerJson.decode(text),
          resolveAudio: (ref) => byName[ref]!);
      // Embedded: a self-contained drum kit.
      final kitJson = SamplerJson.encode(SamplerJson.instrumentToJson(drums, embedAudio: true));
      final kit = SamplerJson.instrumentFromJson(SamplerJson.decode(kitJson));
      final a = _renderer.render(song).toWav(encoding: WavEncoding.float32);
      final b = _renderer.render(loaded).toWav(encoding: WavEncoding.float32);
      final c = _renderer.render(song.copyWith(tracks: [for (final t in song.tracks) t.instrument == drums ? t.copyWith(instrument: kit) : t])).toWav(encoding: WavEncoding.float32);
      var same = a.length == b.length && a.length == c.length;
      for (var i = 0; same && i < a.length; i++) {
        same = a[i] == b[i] && a[i] == c[i];
      }
      check(same, 'loaded song renders differently');
      return 'song ${(text.length / 1024).toStringAsFixed(1)} KB by reference, '
          'kit ${(kitJson.length / 1024 / 1024).toStringAsFixed(1)} MB embedded; renders bit-identical';
    }),
    SelfTestCase('Render in a background isolate (compute)', () async {
      final song = buildDemoSong(drums: drums, marimba: marimba);
      final sw = Stopwatch()..start();
      final frames = await compute(
          (Sequence s) => _renderer.render(s, const RenderOptions(mode: RenderMode.loop)).buffer.frameCount, song);
      final expected = (32 * 60 / 100 * sr).round();
      check(frames == expected, 'got $frames frames');
      return '${kIsWeb ? 'web (same thread)' : 'isolate'}: $frames frames in ${sw.elapsedMilliseconds} ms '
          'including copying the instruments';
    }),
    SelfTestCase('Seamless loop playback has no gap at the restart', () async {
      final r = _renderer.render(buildDemoSong(drums: drums, marimba: marimba, tempoBpm: 120),
          const RenderOptions(mode: RenderMode.loop));
      return verifyGaplessLoop(r.buffer);
    }),
    SelfTestCase('Save WAV file and read it back', () async {
      final r = _renderer.render(
          Sequence(tempoBpm: 120, lengthBeats: 4, tracks: [
            Track(instrument: drums, events: StepPattern.parse('x...', note: GmDrums.kick, stepBeats: 1)),
          ]),
          const RenderOptions(mode: RenderMode.loop));
      final bytes = r.toWav(encoding: WavEncoding.pcm24);
      final where = await saveWav('sampler_x_selftest.wav', bytes);
      final back = await readBack('sampler_x_selftest.wav');
      if (back == null) return '$where (web: read-back not available)';
      check(back.length == bytes.length, 'size mismatch');
      check(WavCodec.inspect(back).bitsPerSample == 24, 'wrong format');
      return '$where (${bytes.length} bytes, 24-bit)';
    }),
  ];
}
