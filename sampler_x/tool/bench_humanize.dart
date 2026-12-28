// Measures what humanizing costs: 6 notes of a strummed chord, 10 s, mono,
// 48 kHz, with a warm ResampleCache, and the error of the fine tuning step
// against an exact sinc resample.
//
//   dart run tool/bench_humanize.dart
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';

const sr = 48000;

/// A plucked-string-like tone: decaying harmonics with a little noise.
AudioBuffer pluck(double hz, int seed, {double seconds = 10}) {
  final r = math.Random(seed);
  final n = (seconds * sr).round();
  final d = Float32List(n);
  for (var h = 1; h <= 12; h++) {
    final a = 0.3 / h * (0.8 + 0.4 * r.nextDouble());
    final decay = 0.6 + 0.25 * h;
    final ph = r.nextDouble() * 2 * math.pi;
    for (var i = 0; i < n; i++) {
      final t = i / sr;
      d[i] +=
          a * math.exp(-decay * t) * math.sin(2 * math.pi * hz * h * t + ph);
    }
  }
  return AudioBuffer.mono(d, sampleRate: sr);
}

double ms(Stopwatch w, int n) => w.elapsedMicroseconds / 1000 / n;

void main() {
  final buffers = {
    for (final root in [40, 52, 64])
      root: [
        for (var v = 0; v < 3; v++)
          pluck(midiNoteToFrequency(root), root * 10 + v)
      ]
  };
  Instrument guitar() => Instrument(
        name: 'guitar',
        zones: KeyMapper.spread({
          for (final e in buffers.entries)
            e.key: [
              for (var v = 0; v < e.value.length; v++)
                Sample(e.value[v], rootNote: e.key, id: '${e.key}-$v')
            ]
        },
            roundRobinMode: RoundRobinMode.randomNoRepeat,
            roundRobinKeyPrefix: 'guitar'),
        envelope: const Envelope.adsr(releaseSeconds: 0.3),
      );
  const notes = [40, 47, 52, 56, 59, 64];
  const spacingMs = 25.0;
  Sequence strum() => Sequence(tempoBpm: 60, lengthBeats: 10, tracks: [
        Track(instrument: guitar(), events: [
          for (var i = 0; i < notes.length; i++)
            NoteEvent(
                note: notes[i],
                startBeat: i * spacingMs / 1000,
                durationBeats: 9.5 - i * spacingMs / 1000),
        ]),
      ]);

  const renderer = SequenceRenderer();
  final memory = RoundRobinMemory();
  final cache = ResampleCache();
  RenderOptions opts(Humanize h) => RenderOptions(
      sampleRate: sr,
      channels: 1,
      maxTailSeconds: 0.5,
      humanize: h,
      roundRobinMemory: memory,
      phraseKey: 'E',
      resampleCache: cache);

  // Warm up the JIT and fill the cache with every variation at every pitch.
  for (var i = 0; i < 30; i++) {
    renderer.render(strum(), opts(Humanize.off));
    renderer.render(
        strum(), opts(const Humanize.subtle(noteSpacingMs: spacingMs)));
  }
  const runs = 30;
  // Timing and level only: no tuning, so no fine step.
  {
    final plain = Stopwatch(), human = Stopwatch();
    for (var i = 0; i < runs; i++) {
      final s1 = strum();
      plain.start();
      renderer.render(s1, opts(Humanize.off));
      plain.stop();
      final s2 = strum();
      human.start();
      renderer.render(s2, opts(const Humanize(timingMs: 3.5, levelDb: 2)));
      human.stop();
    }
    final a = ms(plain, runs), b = ms(human, runs);
    print('timing + level only: plain ${a.toStringAsFixed(1)} ms, '
        'humanized ${b.toStringAsFixed(1)} ms '
        '(${((b / a - 1) * 100).toStringAsFixed(1)} %)');
  }
  for (var round = 0; round < 3; round++) {
    final plain = Stopwatch();
    final human = Stopwatch();
    for (var i = 0; i < runs; i++) {
      final s1 = strum();
      plain.start();
      renderer.render(s1, opts(Humanize.off));
      plain.stop();
      final s2 = strum();
      human.start();
      renderer.render(
          s2, opts(const Humanize.subtle(noteSpacingMs: spacingMs)));
      human.stop();
    }
    final a = ms(plain, runs), b = ms(human, runs);
    print('render 6 notes, 10 s, mono, 48 kHz, warm cache: '
        'plain ${a.toStringAsFixed(1)} ms, humanized ${b.toStringAsFixed(1)} ms '
        '(${((b / a - 1) * 100).toStringAsFixed(1)} %)');
  }
  print('cache: $cache');

  // Error of the fine step against the exact sinc version.
  print(
      '\nfine step vs exact sinc (one note, shifted +3 semitones, then ±cents):');
  final src = pluck(220, 1, seconds: 2);
  final noise = AudioBuffer.mono(
      Float32List.fromList(List.generate(
          2 * sr, (i) => (math.Random(i).nextDouble() * 2 - 1) * 0.5)),
      sampleRate: sr);
  final cymbal =
      Mp3Codec.decode(File('test/fixtures/cymbal_48k.mp3').readAsBytesSync());
  for (final (label, buf) in [
    ('pluck', src),
    ('cymbal recording', cymbal),
    ('white noise', noise)
  ]) {
    for (final cents in [-10.0, -4.0, 4.0, 10.0]) {
      final inst = Instrument(
          name: 'x',
          zones: [
            SampleZone(samples: [Sample(buf, rootNote: 57)])
          ],
          envelope: const Envelope.adsr(releaseSeconds: 0.01));
      AudioBuffer play(double c, double humanCents) {
        // Exact: the cents are written into the note (resampled by sinc).
        // Fine: the same cents come from the plan (humanized tuning).
        final seq = Sequence(tempoBpm: 60, lengthBeats: 1.5, tracks: [
          Track(instrument: inst, events: [
            NoteEvent(
                note: 60, startBeat: 0, durationBeats: 1.4, detuneCents: c)
          ])
        ]);
        final p = renderer.plan(
            seq, const RenderOptions(sampleRate: sr, channels: 1));
        p.notes.first.cents += humanCents;
        return renderer.renderPlan(p).buffer;
      }

      final exact = play(cents, 0).channels[0];
      final fine = play(0, cents).channels[0];
      var err = 0.0, sig = 0.0, peak = 0.0;
      // Skip the edges (fades), compare the steady part.
      for (var i = 2000; i < exact.length - 4000; i++) {
        final d = exact[i] - fine[i];
        err += d * d;
        sig += exact[i] * exact[i];
        peak = math.max(peak, d.abs());
      }
      print('  $label ${cents > 0 ? '+' : ''}${cents.toStringAsFixed(0)} ct: '
          'error ${(10 * math.log(err / sig) / math.ln10).toStringAsFixed(1)} dB '
          'relative to the signal, peak error ${gainToDb(peak).toStringAsFixed(1)} dBFS');
    }
  }
}
