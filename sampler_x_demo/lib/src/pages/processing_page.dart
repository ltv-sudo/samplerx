import 'package:flutter/material.dart';
import 'package:sampler_x/sampler_x.dart';

import '../audio.dart';
import '../library.dart';

/// Fades and peak/RMS/LUFS normalization on any loaded sample.
class ProcessingPage extends StatefulWidget {
  const ProcessingPage({super.key, required this.library, required this.player});
  final SampleLibrary library;
  final WavPlayer player;

  @override
  State<ProcessingPage> createState() => _ProcessingPageState();
}

class _ProcessingPageState extends State<ProcessingPage> {
  late String _path = widget.library.allFiles.keys.first;
  double _fadeInMs = 5;
  double _fadeOutMs = 200;
  NormalizationMode? _mode = NormalizationMode.lufs;
  double _target = -16;
  bool _ceiling = true;
  AudioBuffer? _processed;

  AudioBuffer get _original => widget.library.allFiles[_path]!;

  void _apply() {
    var b = AudioProcessor.fadeIn(_original, _fadeInMs / 1000);
    b = AudioProcessor.fadeOut(b, _fadeOutMs / 1000, curve: FadeCurve.exponential);
    if (_mode != null) {
      b = AudioProcessor.normalize(b, mode: _mode!, targetDb: _target, peakCeilingDb: _ceiling ? -1 : null);
    }
    setState(() => _processed = b);
  }

  Widget _stats(String title, AudioBuffer b) {
    String f(double v) => v.isFinite ? v.toStringAsFixed(2) : '-∞';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          Text('${b.channelCount} ch · ${b.sampleRate} Hz · ${b.durationSeconds.toStringAsFixed(2)} s'),
          Text('Peak ${f(LoudnessMeter.peakDb(b))} dBFS · RMS ${f(LoudnessMeter.rmsDb(b))} dBFS · '
              '${f(LoudnessMeter.integratedLufs(b))} LUFS'),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              icon: const Icon(Icons.play_arrow),
              label: const Text('Play'),
              onPressed: () => widget.player.play(b.toWavBytes()),
            ),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final names = widget.library.allFiles.keys.toList();
    final unit = _mode == NormalizationMode.lufs ? 'LUFS' : 'dBFS';
    return ListView(padding: const EdgeInsets.all(16), children: [
      DropdownButtonFormField<String>(
        initialValue: _path,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Sample'),
        items: [for (final n in names) DropdownMenuItem(value: n, child: Text(n.split('samples/').last))],
        onChanged: (v) => setState(() {
          _path = v!;
          _processed = null;
        }),
      ),
      const SizedBox(height: 8),
      _stats('Original', _original),
      Text('Fade in: ${_fadeInMs.round()} ms'),
      Slider(value: _fadeInMs, min: 0, max: 500, onChanged: (v) => setState(() => _fadeInMs = v)),
      Text('Fade out: ${_fadeOutMs.round()} ms'),
      Slider(value: _fadeOutMs, min: 0, max: 3000, onChanged: (v) => setState(() => _fadeOutMs = v)),
      SegmentedButton<NormalizationMode?>(
        segments: const [
          ButtonSegment(value: null, label: Text('None')),
          ButtonSegment(value: NormalizationMode.peak, label: Text('Peak')),
          ButtonSegment(value: NormalizationMode.rms, label: Text('RMS')),
          ButtonSegment(value: NormalizationMode.lufs, label: Text('LUFS')),
        ],
        selected: {_mode},
        onSelectionChanged: (s) => setState(() => _mode = s.first),
      ),
      if (_mode != null) ...[
        Text('Target: ${_target.toStringAsFixed(1)} $unit'),
        Slider(value: _target, min: -40, max: 0, onChanged: (v) => setState(() => _target = v)),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Peak ceiling −1 dBFS'),
          value: _ceiling,
          onChanged: (v) => setState(() => _ceiling = v),
        ),
      ],
      FilledButton(onPressed: _apply, child: const Text('Apply processing')),
      if (_processed != null) _stats('Processed', _processed!),
    ]);
  }
}
