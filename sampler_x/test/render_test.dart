import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sampler_x/sampler_x.dart';
import 'package:sampler_x/src/dsp/resampler.dart';
import 'package:sampler_x/src/render/voice.dart';
import 'package:test/test.dart';

const sr = 44100;

AudioBuffer sineBuf(double hz, double seconds,
    {int channels = 1, double amp = 0.5, int rate = sr}) {
  final n = (seconds * rate).round();
  return AudioBuffer([
    for (var c = 0; c < channels; c++)
      Float32List.fromList(
          List.generate(n, (i) => amp * math.sin(2 * math.pi * hz * i / rate))),
  ], sampleRate: rate);
}

/// A short click-like "drum": 1.0 at frame 0 then decaying noise-free ramp.
AudioBuffer impulse({double value = 1.0, int frames = 100}) {
  final d = Float32List(frames);
  for (var i = 0; i < frames; i++) {
    d[i] = value * (1 - i / frames);
  }
  return AudioBuffer.mono(d, sampleRate: sr);
}

double estimateHz(Float32List x, int start, int end) {
  var first = -1.0, last = -1.0, count = 0;
  for (var i = start + 1; i < end; i++) {
    if (x[i - 1] < 0 && x[i] >= 0) {
      final pos = i - 1 + (-x[i - 1]) / (x[i] - x[i - 1]);
      if (first < 0) {
        first = pos;
      } else {
        count++;
      }
      last = pos;
    }
  }
  return count * sr / (last - first);
}

int firstNonZero(Float32List x, [int from = 0]) {
  for (var i = from; i < x.length; i++) {
    if (x[i].abs() > 1e-6) return i;
  }
  return -1;
}

double maxJump(Float32List x, [int from = 1, int? to]) {
  var m = 0.0;
  for (var i = math.max(1, from); i < (to ?? x.length); i++) {
    m = math.max(m, (x[i] - x[i - 1]).abs());
  }
  return m;
}

void main() {
  const renderer = SequenceRenderer();

  Instrument drum(List<Sample> hits, {int note = 36}) => Instrument(
      name: 'drum',
      zones:
          KeyMapper.drumKit({note: hits}, roundRobinMode: RoundRobinMode.cycle),
      envelope: Envelope.none);

  group('timing', () {
    test('events land on exact frames at several tempos', () {
      final inst = drum([Sample(impulse())]);
      for (final tempo in [60.0, 97.0, 120.0, 174.0]) {
        final seq = Sequence(tracks: [
          Track(
              instrument: inst,
              events: StepPattern.parse('x...x...', note: 36)),
        ], tempoBpm: tempo, lengthBeats: 2);
        final r = renderer.render(seq, const RenderOptions(channels: 1));
        final ch = r.buffer.channel(0);
        final beatFrames = 60 / tempo * sr;
        expect(firstNonZero(ch), 0);
        expect(firstNonZero(ch, 200), (beatFrames).round(),
            reason: 'tempo $tempo');
        expect(r.musicalLengthFrames, (2 * beatFrames).round());
      }
    });
    test('tempo override changes length', () {
      final seq = Sequence(tracks: [
        Track(
            instrument: drum([Sample(impulse())]),
            events: StepPattern.parse('x', note: 36)),
      ], tempoBpm: 120, lengthBeats: 4);
      final a =
          renderer.render(seq, const RenderOptions(mode: RenderMode.loop));
      final b = renderer.render(
          seq, const RenderOptions(mode: RenderMode.loop, tempoBpm: 60));
      expect(a.buffer.frameCount, 2 * sr);
      expect(b.buffer.frameCount, 4 * sr);
      expect(b.tempoBpm, 60);
    });
  });

  group('pitch', () {
    test('pitch shifting by key is accurate', () {
      final s = Sample(sineBuf(440, 2), rootNote: 69);
      final inst = Instrument(
          name: 'sine',
          zones: KeyMapper.spread({
            69: [s]
          }));
      for (final note in [57, 64, 69, 76, 81]) {
        final b = renderer.renderNote(inst,
            note: note, durationSeconds: 0.5, tailSeconds: 0.1);
        final hz = estimateHz(b.channel(0), 2000, 20000);
        expect(
            hz,
            closeTo(midiNoteToFrequency(note),
                0.05 * midiNoteToFrequency(note) / 100),
            reason: 'note $note');
      }
    });
    test('output sample rate conversion keeps pitch', () {
      final s = Sample(sineBuf(440, 2), rootNote: 69);
      final inst = Instrument(name: 'sine', zones: [
        SampleZone(samples: [s])
      ]);
      final b = renderer.renderNote(inst,
          note: 69,
          durationSeconds: 0.5,
          options: const RenderOptions(sampleRate: 48000, channels: 1));
      // estimateHz assumes 44.1k; rescale
      final hz = estimateHz(b.channel(0), 2000, 20000) * 48000 / sr;
      expect(hz, closeTo(440, 0.05));
    });
    test('detune cents', () {
      final s = Sample(sineBuf(440, 2), rootNote: 69);
      final inst = Instrument(name: 'sine', zones: [
        SampleZone(samples: [s])
      ]);
      final seq = Sequence(tempoBpm: 60, lengthBeats: 1, tracks: [
        Track(instrument: inst, events: const [
          NoteEvent(note: 69, startBeat: 0, durationBeats: 1, detuneCents: 100)
        ]),
      ]);
      final hz =
          estimateHz(renderer.render(seq).buffer.channel(0), 2000, 30000);
      expect(hz, closeTo(midiNoteToFrequency(70), 0.1));
    });
  });

  group('round robin & choke & polyphony', () {
    test('cycle round robin in render', () {
      final hits = [
        Sample(impulse(value: 0.2)),
        Sample(impulse(value: 0.4)),
        Sample(impulse(value: 0.6))
      ];
      final seq = Sequence(tempoBpm: 60, lengthBeats: 4, tracks: [
        Track(
            instrument: drum(hits)
                .copyWith(velocityCurve: const VelocityCurve(sensitivity: 0)),
            events: StepPattern.parse('xxxx', note: 36, stepBeats: 1)),
      ]);
      final ch = renderer
          .render(seq, const RenderOptions(channels: 1))
          .buffer
          .channel(0);
      expect([
        for (var b = 0; b < 4; b++) double.parse(ch[b * sr].toStringAsFixed(3))
      ], [
        0.2,
        0.4,
        0.6,
        0.2
      ]);
    });
    test('same seed gives identical render; different seed differs', () {
      final hits = [for (var i = 1; i <= 4; i++) Sample(impulse(value: i / 5))];
      final inst = Instrument(name: 'd', zones: KeyMapper.drumKit({36: hits}));
      final seq = Sequence(tempoBpm: 120, tracks: [
        Track(
            instrument: inst,
            events: StepPattern.parse('x.x.x.x.x.x.x.x.', note: 36)),
      ]);
      final a =
          renderer.render(seq, const RenderOptions(seed: 7)).buffer.channel(0);
      final b =
          renderer.render(seq, const RenderOptions(seed: 7)).buffer.channel(0);
      final c =
          renderer.render(seq, const RenderOptions(seed: 8)).buffer.channel(0);
      expect(a, b);
      expect(a, isNot(c));
    });
    test('choke group cuts the open hat smoothly', () {
      final open = Sample(sineBuf(300, 2, amp: 0.5));
      final closed = Sample(impulse(value: 0.0001, frames: 10));
      final inst = Instrument(
          name: 'hats',
          zones: KeyMapper.drumKit({
            46: [open],
            42: [closed]
          }, chokeGroups: {
            42: 1,
            46: 1
          }),
          chokeFadeSeconds: 0.01,
          envelope: Envelope.none);
      final seq = Sequence(tempoBpm: 60, lengthBeats: 2, tracks: [
        Track(instrument: inst, events: const [
          NoteEvent(note: 46, startBeat: 0, durationBeats: 0.1),
          NoteEvent(note: 42, startBeat: 0.5, durationBeats: 0.1),
        ]),
      ]);
      final ch = renderer
          .render(seq, const RenderOptions(channels: 1))
          .buffer
          .channel(0);
      final cut = sr ~/ 2 + (0.01 * sr).round() + 10;
      for (var i = cut; i < sr; i++) {
        expect(ch[i].abs(), lessThan(1e-3));
      }
      expect(maxJump(ch, 1, sr), lessThan(0.05));
    });
    test('polyphony limit steals oldest voice without clicks', () {
      final s = Sample(sineBuf(200, 4, amp: 0.2));
      final inst = Instrument(
          name: 'p',
          zones: [
            SampleZone(samples: [s], pitchTracking: 0)
          ],
          maxPolyphony: 2);
      final seq = Sequence(tempoBpm: 60, lengthBeats: 4, tracks: [
        Track(instrument: inst, events: [
          for (var i = 0; i < 4; i++)
            NoteEvent(note: 60, startBeat: i * 0.5, durationBeats: 3),
        ]),
      ]);
      final r = renderer.render(seq, const RenderOptions(channels: 1));
      expect(r.voiceCount, 4);
      // With 2 voices of the same phase-aligned sine max is ~0.4 (after steal fade).
      expect(r.peakDb, lessThan(gainToDb(0.45)));
    });
  });

  group('envelopes in render', () {
    test('ADSR release after note-off', () {
      final s = Sample(sineBuf(100, 3, amp: 1.0));
      final inst = Instrument(
          name: 'e',
          zones: [
            SampleZone(samples: [s])
          ],
          envelope: const Envelope.adsr(
              attackSeconds: 0.1,
              releaseSeconds: 0.5,
              curve: EnvelopeCurve.linear));
      final b = renderer.renderNote(inst,
          note: 60,
          velocity: 127,
          durationSeconds: 1,
          options: const RenderOptions(channels: 1));
      final ch = b.channel(0);
      double peakAround(int center) {
        var m = 0.0;
        for (var i = center - 300; i < center + 300; i++) {
          m = math.max(m, ch[i].abs());
        }
        return m;
      }

      expect(peakAround((0.05 * sr).round()), closeTo(0.5, 0.05));
      expect(peakAround((0.6 * sr).round()), closeTo(1.0, 0.02));
      expect(peakAround((1.25 * sr).round()), closeTo(0.5, 0.05));
      expect(b.frameCount, closeTo(1.5 * sr, 10));
    });
    test('ADR ends while note held', () {
      final s = Sample(sineBuf(100, 3, amp: 1.0));
      final inst = Instrument(
          name: 'e',
          zones: [
            SampleZone(samples: [s])
          ],
          envelope: const Envelope.adr(decaySeconds: 0.5));
      final b = renderer.renderNote(inst,
          note: 60,
          durationSeconds: 2,
          options: const RenderOptions(channels: 1));
      expect(LoudnessMeter.peak(b.slice((0.51 * sr).round())), lessThan(1e-6));
    });
    test('one-shot ignores note-off and plays to sample end', () {
      final s = Sample(sineBuf(100, 1));
      final inst = Instrument(
          name: 'os',
          zones: [
            SampleZone(samples: [s], triggerMode: TriggerMode.oneShot)
          ],
          envelope: Envelope.none);
      final b = renderer.renderNote(inst,
          note: 60,
          durationSeconds: 0.1,
          options: const RenderOptions(channels: 1));
      expect(b.frameCount, closeTo(sr, 2));
    });
  });

  group('looping', () {
    test('continuous loop sustains past sample end, seam is smooth', () {
      final buf = sineBuf(440, 1, amp: 0.5);
      final s = Sample(buf,
          rootNote: 69,
          loop: const SampleLoop(
              startFrame: 10000, endFrame: 30123, crossfadeFrames: 2000));
      final inst = Instrument(
          name: 'l',
          zones: [
            SampleZone(samples: [s])
          ],
          envelope: const Envelope.adsr(releaseSeconds: 0.1));
      for (final note in [69, 70, 62]) {
        final b = renderer.renderNote(inst,
            note: note,
            velocity: 127,
            durationSeconds: 3,
            options: const RenderOptions(channels: 1));
        expect(b.frameCount, greaterThan(3 * sr));
        final ch = b.channel(0);
        final inside = maxJump(ch, 100, 9000);
        expect(maxJump(ch, 100, 3 * sr - 100), lessThan(inside * 1.1),
            reason: 'note $note');
        expect(LoudnessMeter.peak(b.slice(2 * sr, 3 * sr)), greaterThan(0.4));
      }
    });
    test('sustain loop continues to the sample tail after note-off', () {
      final buf = sineBuf(220, 2, amp: 0.5);
      final s = Sample(buf,
          loop: const SampleLoop(
              startFrame: 22050,
              endFrame: 44100,
              crossfadeFrames: 1000,
              mode: SampleLoopMode.sustain));
      final inst = Instrument(
          name: 'l',
          zones: [
            SampleZone(samples: [s], pitchTracking: 0)
          ],
          envelope: const Envelope.adsr(releaseSeconds: 5));
      final b = renderer.renderNote(inst,
          note: 60,
          durationSeconds: 3,
          options: const RenderOptions(channels: 1));
      // After note-off at 3 s: rest of the current loop pass (≤ 0.5 s) plus
      // the 1 s after the loop end.
      expect(b.frameCount, inInclusiveRange(4 * sr - 10, 4.5 * sr + 10));
    });
  });

  group('sequence loop render', () {
    test('tails wrap to the start so the loop is seamless', () {
      // A long ringing sine starting at the last beat.
      final s = Sample(AudioProcessor.fadeOut(sineBuf(300, 2, amp: 0.5), 0.5));
      final inst = Instrument(
          name: 'ring',
          zones: [
            SampleZone(
                samples: [s],
                triggerMode: TriggerMode.oneShot,
                pitchTracking: 0)
          ],
          envelope: Envelope.none);
      final seq = Sequence(tempoBpm: 120, lengthBeats: 4, tracks: [
        Track(instrument: inst, events: const [
          NoteEvent(note: 60, startBeat: 3, durationBeats: 1)
        ]),
      ]);
      final loop = renderer.render(
          seq, const RenderOptions(mode: RenderMode.loop, channels: 1));
      final one = renderer.render(
          seq, const RenderOptions(mode: RenderMode.oneShot, channels: 1));
      expect(loop.buffer.frameCount, 2 * sr);
      // Start of the loop contains the tail (0.5 s of note before loop end ⇒ wraps 1.5 s).
      final l = loop.buffer.channel(0);
      final o = one.buffer.channel(0);
      for (var i = 0; i < sr; i += 997) {
        expect(l[i], closeTo(o[2 * sr + i], 1e-6));
      }
      // Seam continuity: concatenated loop has no jump at the boundary.
      final twice = Float32List.fromList([...l, ...l]);
      expect(maxJump(twice, 2 * sr - 5, 2 * sr + 5),
          lessThan(maxJump(l) * 1.1 + 1e-9));
      expect(loop.loopEndFrame, 2 * sr);
      final info = WavCodec.inspect(loop.toWav());
      expect(info.loops.single.endFrame, 2 * sr);
    });
    test('multiple instruments mix, mute works, skipped events counted', () {
      final a = drum([Sample(impulse(value: 0.3))]);
      final b = drum([Sample(impulse(value: 0.5))], note: 38);
      final seq = Sequence(tempoBpm: 120, lengthBeats: 4, tracks: [
        Track(
            instrument: a,
            events: StepPattern.parse('x...', note: 36, stepBeats: 1)),
        Track(instrument: b, events: [
          ...StepPattern.parse('x...', note: 38, stepBeats: 1),
          const NoteEvent(note: 99, startBeat: 1, durationBeats: 1), // no zone
          const NoteEvent(
              note: 38, startBeat: 9, durationBeats: 1), // after end
        ]),
      ]);
      final r = renderer.render(seq, const RenderOptions(channels: 1));
      final v = const VelocityCurve().gainFor(100);
      expect(r.buffer.channel(0)[0], closeTo(0.8 * v, 1e-5));
      expect(r.skippedEvents, 2);
      final muted = renderer.render(
          seq.copyWith(
              tracks: [seq.tracks[0], seq.tracks[1].copyWith(muted: true)]),
          const RenderOptions(channels: 1));
      expect(muted.buffer.channel(0)[0], closeTo(0.3 * v, 1e-5));
    });
    test('normalize final mix and clipping flag', () {
      final inst = drum([Sample(impulse(value: 1.0))]);
      final seq = Sequence(tempoBpm: 120, lengthBeats: 4, tracks: [
        Track(
            instrument: inst,
            events: StepPattern.parse('X', note: 36),
            gainDb: 6),
      ]);
      expect(renderer.render(seq).clipped, isTrue);
      final n = renderer.render(
          seq,
          const RenderOptions(
              normalizeMode: NormalizationMode.peak, normalizeTargetDb: -1));
      expect(n.clipped, isFalse);
      expect(n.peakDb, closeTo(-1, 0.01));
    });
    test('stereo pan', () {
      final inst = Instrument(
          name: 'p',
          zones: KeyMapper.drumKit({
            36: [Sample(impulse())]
          }),
          envelope: Envelope.none);
      final seq = Sequence(tempoBpm: 120, lengthBeats: 1, tracks: [
        Track(
            instrument: inst,
            events: StepPattern.parse('X', note: 36),
            pan: -1),
      ]);
      final b = renderer.render(seq).buffer;
      expect(b.channel(0)[0], closeTo(1, 1e-6));
      expect(b.channel(1)[0].abs(), lessThan(1e-6));
      final c = renderer
          .render(seq.copyWith(tracks: [seq.tracks[0].copyWith(pan: 0)]))
          .buffer;
      expect(c.channel(0)[0], closeTo(1, 1e-6));
      expect(c.channel(1)[0], closeTo(1, 1e-6));
    });
  });

  test('resample cache equals direct interpolation', () {
    final s = Sample(sineBuf(1234, 0.2, channels: 2), startFrame: 100);
    final src = ResampledSource(s, 1.37, Interpolation.sinc)..ensure(3000);
    final direct = Interpolator(Interpolation.sinc);
    for (var k = 0; k < 3000; k += 37) {
      expect(
          src.channels[1][k],
          closeTo(
              direct.read(s.buffer.channel(1), 100 + k * 1.37, 1.37), 1e-6));
    }
  });

  group('artifacts', () {
    test('notes cut by release never jump more than the source does', () {
      final s = Sample(sineBuf(1000, 2, amp: 0.9), rootNote: 60);
      final inst = Instrument(
          name: 'a',
          zones: KeyMapper.spread({
            60: [s]
          }),
          envelope: const Envelope.adsr(releaseSeconds: 0));
      final seq = Sequence(tempoBpm: 120, lengthBeats: 4, tracks: [
        Track(
            instrument: inst,
            events: StepPattern.melody([60, 63, 67, 72, 55, 60, 66, 61],
                stepBeats: 0.5)),
      ]);
      final ch = renderer
          .render(seq, const RenderOptions(channels: 1))
          .buffer
          .channel(0);
      // Max step of a 0.9-amplitude sine at the highest note (~2 kHz).
      final bound =
          0.9 * 2 * math.pi * midiNoteToFrequency(72) / 1000 * 1000 / sr * 1.1;
      expect(maxJump(ch), lessThan(bound + 0.9 * 2 * math.pi * 2000 / sr));
    });
    test('start offset gets declicked', () {
      final s = Sample(sineBuf(100, 1, amp: 1), startFrame: 110);
      final inst = Instrument(
          name: 'o',
          zones: [
            SampleZone(samples: [s])
          ],
          envelope: Envelope.none);
      final b = renderer.renderNote(inst,
          note: 60,
          durationSeconds: 0.5,
          options: const RenderOptions(channels: 1));
      expect(b.channel(0)[0].abs(), lessThan(1e-6));
      // Natural slope of the sine plus one declick step (2 ms ≈ 88 frames).
      expect(
          maxJump(b.channel(0)), lessThan(2 * math.pi * 100 / sr + 1.1 / 88));
    });
  });
}
