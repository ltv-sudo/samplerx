import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:sampler_x/sampler_x.dart';

import '../audio.dart';
import '../library.dart';

/// ADSR/ADR envelope editor and seamless sample-loop editor.
class EnvelopeLoopPage extends StatefulWidget {
  const EnvelopeLoopPage({super.key, required this.library, required this.player});
  final SampleLibrary library;
  final WavPlayer player;

  @override
  State<EnvelopeLoopPage> createState() => _EnvelopeLoopPageState();
}

class _EnvelopeLoopPageState extends State<EnvelopeLoopPage> {
  static const _renderer = SequenceRenderer();
  bool _adr = false;
  double _a = 0.01, _d = 0.6, _s = 0.6, _r = 0.8;
  double _hold = 2.0;
  int _note = 60;
  bool _loop = true;
  SampleLoopMode _loopMode = SampleLoopMode.continuous;
  double _loopStart = 0.6, _loopEnd = 1.6, _xfade = 150;
  String _info = '';

  Envelope get _env => _adr
      ? Envelope.adr(attackSeconds: _a, decaySeconds: _d, releaseSeconds: _r)
      : Envelope.adsr(attackSeconds: _a, decaySeconds: _d, sustainLevel: _s, releaseSeconds: _r);

  SampleLoop? _loopFor(Sample s) => _loop
      ? SampleLoop.fromSeconds(
          startSeconds: _loopStart,
          endSeconds: _loopEnd,
          crossfadeSeconds: math.min(_xfade / 1000, math.min(_loopStart, _loopEnd - _loopStart)),
          sampleRate: s.sampleRate,
          mode: _loopMode,
        )
      : null;

  void _play() {
    final sw = Stopwatch()..start();
    final inst = widget.library.buildMarimba(envelope: _env, loopFor: _loopFor);
    final b = _renderer.renderNote(inst, note: _note, velocity: 120, durationSeconds: _hold, tailSeconds: 6);
    final ms = sw.elapsedMilliseconds;
    var seam = '';
    final zone = inst.zonesFor(_note, 120).first;
    final s = zone.samples.first;
    if (s.isLooped) {
      final l = s.loop!;
      final before = LoopTools.seamJump(s.buffer, l.startFrame, l.endFrame);
      final after = LoopTools.seamJump(s.playbackBuffer, l.startFrame, l.endFrame);
      final inside = LoopTools.maxStepInside(s.playbackBuffer, l.startFrame, l.endFrame);
      seam = '\nLoop seam step: ${before.toStringAsFixed(4)} raw → ${after.toStringAsFixed(4)} '
          'with crossfade (largest step inside loop ${inside.toStringAsFixed(4)})';
    }
    widget.player.play(b.toWavBytes());
    setState(() => _info = '${NoteNames.name(_note)}: ${b.durationSeconds.toStringAsFixed(2)} s rendered in $ms ms$seam');
  }

  Widget _slider(String label, double v, double min, double max, ValueChanged<double> on, {String unit = 's'}) =>
      Row(children: [
        SizedBox(width: 110, child: Text('$label ${v.toStringAsFixed(unit == 'ms' ? 0 : 2)} $unit')),
        Expanded(child: Slider(value: v, min: min, max: max, onChanged: (x) => setState(() => on(x)))),
      ]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('Envelope', style: theme.textTheme.titleLarge),
      SegmentedButton<bool>(
        segments: const [ButtonSegment(value: false, label: Text('ADSR')), ButtonSegment(value: true, label: Text('ADR'))],
        selected: {_adr},
        onSelectionChanged: (s) => setState(() => _adr = s.first),
      ),
      _slider('Attack', _a, 0, 2, (v) => _a = v),
      _slider('Decay', _d, 0, 4, (v) => _d = v),
      if (!_adr) _slider('Sustain', _s, 0, 1, (v) => _s = v, unit: ''),
      _slider('Release', _r, 0, 4, (v) => _r = v),
      _slider('Hold note', _hold, 0.1, 8, (v) => _hold = v),
      SizedBox(
        height: 120,
        child: CustomPaint(
          painter: _EnvelopePainter(_env, _hold, theme.colorScheme.primary, theme.colorScheme.outlineVariant),
          size: Size.infinite,
        ),
      ),
      const SizedBox(height: 16),
      Text('Sample loop', style: theme.textTheme.titleLarge),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Loop the pitched samples'),
        subtitle: const Text('Turns the decaying marimba into a sustained tone (skipped for samples shorter than the loop end)'),
        value: _loop,
        onChanged: (v) => setState(() => _loop = v),
      ),
      if (_loop) ...[
        SegmentedButton<SampleLoopMode>(
          segments: const [
            ButtonSegment(value: SampleLoopMode.continuous, label: Text('Continuous')),
            ButtonSegment(value: SampleLoopMode.sustain, label: Text('Sustain')),
          ],
          selected: {_loopMode},
          onSelectionChanged: (s) => setState(() => _loopMode = s.first),
        ),
        _slider('Start', _loopStart, 0.2, 3, (v) => _loopStart = math.min(v, _loopEnd - 0.05)),
        _slider('End', _loopEnd, 0.3, 3.8, (v) => _loopEnd = math.max(v, _loopStart + 0.05)),
        _slider('Crossfade', _xfade, 0, 500, (v) => _xfade = v, unit: 'ms'),
      ],
      Row(children: [
        const Text('Note'),
        Expanded(
          child: Slider(
            value: _note.toDouble(), min: 36, max: 96, divisions: 60, label: NoteNames.name(_note),
            onChanged: (v) => setState(() => _note = v.round()),
          ),
        ),
        Text(NoteNames.name(_note)),
      ]),
      FilledButton.icon(onPressed: _play, icon: const Icon(Icons.play_arrow), label: const Text('Render & play note')),
      const SizedBox(height: 8),
      Text(_info),
    ]);
  }
}

class _EnvelopePainter extends CustomPainter {
  _EnvelopePainter(this.env, this.hold, this.color, this.grid);
  final Envelope env;
  final double hold;
  final Color color, grid;

  @override
  void paint(Canvas canvas, Size size) {
    final total = hold + math.max(env.releaseSeconds, 0.01) + 0.2;
    final p = Path();
    for (var i = 0; i <= 300; i++) {
      final t = total * i / 300;
      final y = env.levelAt(t, noteOffSeconds: hold);
      final pt = Offset(size.width * i / 300, size.height * (1 - y));
      i == 0 ? p.moveTo(pt.dx, pt.dy) : p.lineTo(pt.dx, pt.dy);
    }
    final x = size.width * hold / total;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height), Paint()..color = grid);
    canvas.drawPath(p, Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_EnvelopePainter old) => true;
}
