import 'package:flutter/material.dart';
import 'package:sampler_x/sampler_x.dart';

import '../audio.dart';
import '../library.dart';

/// Drum pads and a keyboard for the pitched instrument.
class InstrumentsPage extends StatefulWidget {
  const InstrumentsPage({super.key, required this.library, required this.player});
  final SampleLibrary library;
  final WavPlayer player;

  @override
  State<InstrumentsPage> createState() => _InstrumentsPageState();
}

class _InstrumentsPageState extends State<InstrumentsPage> {
  static const _renderer = SequenceRenderer();
  late final Instrument _drums = widget.library.buildDrums();
  late final Instrument _marimba = widget.library.buildMarimba();
  double _velocity = 110;
  int _seed = 0;
  int _octave = 3;
  String _last = 'Tap a pad or key.';

  Future<void> _play(Instrument inst, int note, int velocity, {double seconds = 0.5}) async {
    final sw = Stopwatch()..start();
    // A new seed per tap so random round robins vary between taps.
    final b = _renderer.renderNote(inst,
        note: note, velocity: velocity, durationSeconds: seconds, options: RenderOptions(seed: _seed++));
    final ms = sw.elapsedMilliseconds;
    await widget.player.play(b.toWavBytes());
    setState(() => _last = '${inst.name} ${NoteNames.name(note)} vel $velocity: '
        '${b.durationSeconds.toStringAsFixed(2)} s rendered in $ms ms');
  }

  /// Plays 8 hits in one render so round robins cycle within the sequence.
  Future<void> _rrRun(DrumSound d) async {
    final seq = Sequence(tempoBpm: 120, lengthBeats: 4, tracks: [
      Track(
          instrument: _drums,
          events: StepPattern.parse('x.x.x.x.x.x.x.x.', note: d.note, velocity: d.velocity)),
    ]);
    final r = _renderer.render(seq, RenderOptions(seed: _seed++));
    await widget.player.play(r.toWav());
    setState(() => _last = '${d.label}: 8 hits, round robin over '
        '${widget.library.drumGroups[d.prefix]!.length} variations');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('Drums', style: theme.textTheme.titleLarge),
      Text('Tap = one hit, long-press = 8 hits in one render (round robins). '
          'Ghost uses the low-velocity layer of the snare; closed hat chokes the open hat.',
          style: theme.textTheme.bodySmall),
      Row(children: [
        const Text('Velocity'),
        Expanded(
          child: Slider(
              value: _velocity, min: 1, max: 127, divisions: 126, label: '${_velocity.round()}',
              onChanged: (v) => setState(() => _velocity = v)),
        ),
      ]),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final d in drumSounds)
          SizedBox(
            width: 104,
            height: 72,
            child: FilledButton.tonal(
              onPressed: () => _play(_drums, d.note,
                  d.prefix == 'SNR_G' ? d.velocity : (d.prefix == 'SD' ? _velocity.clamp(ghostMaxVelocity + 1, 127).round() : _velocity.round())),
              onLongPress: () => _rrRun(d),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text(d.label, textAlign: TextAlign.center),
                Text('${widget.library.drumGroups[d.prefix]!.length} RR', style: theme.textTheme.labelSmall),
              ]),
            ),
          ),
      ]),
      const SizedBox(height: 24),
      Text('Marimba (pitched)', style: theme.textTheme.titleLarge),
      Text('10 recorded notes × 3 velocity layers (soft, medium, loud), pitch-shifted to cover C2–C7. '
          'The velocity slider picks the layer.',
          style: theme.textTheme.bodySmall),
      Row(children: [
        IconButton(
            onPressed: _octave > 2 ? () => setState(() => _octave--) : null, icon: const Icon(Icons.chevron_left)),
        Text('Octave $_octave'),
        IconButton(
            onPressed: _octave < 6 ? () => setState(() => _octave++) : null, icon: const Icon(Icons.chevron_right)),
      ]),
      _Keyboard(
        octave: _octave,
        onKey: (note) => _play(_marimba, note, _velocity.round(), seconds: 1.0),
        rootFor: (note) {
          final z = _marimba.zonesFor(note, 100);
          return z.isEmpty ? null : z.first.rootNote;
        },
      ),
      const SizedBox(height: 16),
      Text(_last, style: theme.textTheme.bodyMedium),
    ]);
  }
}

class _Keyboard extends StatelessWidget {
  const _Keyboard({required this.octave, required this.onKey, required this.rootFor});
  final int octave;
  final void Function(int note) onKey;
  final int? Function(int note) rootFor;

  @override
  Widget build(BuildContext context) {
    final base = (octave + 1) * 12;
    final notes = [for (var i = 0; i <= 12; i++) base + i];
    return Wrap(spacing: 4, runSpacing: 4, children: [
      for (final n in notes)
        SizedBox(
          width: 52,
          height: 64,
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              padding: EdgeInsets.zero,
              backgroundColor: NoteNames.name(n).contains('#') ? Colors.black87 : null,
              foregroundColor: NoteNames.name(n).contains('#') ? Colors.white : null,
            ),
            onPressed: () => onKey(n),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(NoteNames.name(n), style: const TextStyle(fontSize: 12)),
              if (rootFor(n) != null)
                Text('↳${NoteNames.name(rootFor(n)!)}', style: const TextStyle(fontSize: 9)),
            ]),
          ),
        ),
    ]);
  }
}
