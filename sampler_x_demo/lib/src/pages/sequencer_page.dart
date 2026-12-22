import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sampler_x/sampler_x.dart';

import '../audio.dart';
import '../demo_song.dart';
import '../library.dart';
import '../loop_player.dart';
import '../save.dart';

/// Renders the 8-bar demo song (drums + two pitched tracks) at any tempo,
/// as a one-shot or a seamless loop, plays it and saves it.
class SequencerPage extends StatefulWidget {
  const SequencerPage({super.key, required this.library, required this.player, required this.loopPlayer});
  final SampleLibrary library;
  final WavPlayer player;
  final LoopPlayer loopPlayer;

  @override
  State<SequencerPage> createState() => _SequencerPageState();
}

/// Everything the background render needs (plain data, isolate-sendable).
class _Job {
  _Job(this.sequence, this.options);
  final Sequence sequence;
  final RenderOptions options;
}

/// Runs in a background isolate on Android/iOS (on the main thread on web).
({Uint8List wav, AudioBuffer buffer, double seconds, int voices, double peakDb, double lufs, bool clipped, int frames})
    _renderJob(_Job job) {
  final r = const SequenceRenderer().render(job.sequence, job.options);
  return (
    wav: r.toWav(),
    buffer: r.buffer,
    seconds: r.durationSeconds,
    voices: r.voiceCount,
    peakDb: r.peakDb,
    lufs: LoudnessMeter.integratedLufs(r.buffer),
    clipped: r.clipped,
    frames: r.buffer.frameCount,
  );
}

class _SequencerPageState extends State<SequencerPage> {
  double _tempo = 100;
  RenderMode _mode = RenderMode.loop;
  Interpolation _quality = Interpolation.sinc;
  bool _normalize = true;
  bool _drums = true, _arp = true, _bass = true;
  bool _busy = false;
  Uint8List? _wav;
  AudioBuffer? _buffer;
  RenderMode _renderedMode = RenderMode.loop;
  String _info = 'Not rendered yet.';

  Future<void> _render() async {
    setState(() => _busy = true);
    final lib = widget.library;
    final song = buildDemoSong(
      drums: lib.buildDrums(),
      marimba: lib.buildMarimba(interpolation: _quality),
      tempoBpm: _tempo,
      drumsOn: _drums,
      arpOn: _arp,
      bassOn: _bass,
    );
    final options = RenderOptions(
      mode: _mode,
      normalizeMode: _normalize ? NormalizationMode.lufs : null,
      normalizeTargetDb: -14,
      peakCeilingDb: -1,
    );
    final sw = Stopwatch()..start();
    try {
      final r = await compute(_renderJob, _Job(song, options));
      setState(() {
        _wav = r.wav;
        _buffer = r.buffer;
        _renderedMode = _mode;
        _info = '${r.seconds.toStringAsFixed(2)} s (${r.frames} frames) at ${_tempo.round()} BPM, '
            '${_mode.name}, ${r.voices} voices, rendered in ${sw.elapsedMilliseconds} ms '
            '(${kIsWeb ? 'main thread' : 'background isolate'})\n'
            'Peak ${r.peakDb.toStringAsFixed(2)} dBFS · ${r.lufs.toStringAsFixed(1)} LUFS'
            '${r.clipped ? ' · CLIPPED' : ''} · WAV ${(r.wav.length / 1024).round()} KB';
      });
    } catch (e) {
      setState(() => _info = 'Render failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _stop() async {
    await widget.player.stop();
    await widget.loopPlayer.stop();
  }

  /// Loop renders go to the gapless LoopPlayer; one-shots to just_audio.
  Future<void> _play() async {
    await _stop();
    if (_renderedMode == RenderMode.loop) {
      await widget.loopPlayer.start(_buffer!);
    } else {
      await widget.player.play(_wav!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('Demo sequence', style: theme.textTheme.titleLarge),
      Text('8 bars: drums (round robins, ghost notes, hat choke, tom fills, crash/ride) and the '
          'marimba on two tracks (arpeggio + bass).', style: theme.textTheme.bodySmall),
      Row(children: [
        SizedBox(width: 110, child: Text('Tempo ${_tempo.round()} BPM')),
        Expanded(
          child: Slider(
              value: _tempo, min: 60, max: 180, divisions: 120, label: '${_tempo.round()}',
              onChanged: (v) => setState(() => _tempo = v)),
        ),
      ]),
      SegmentedButton<RenderMode>(
        segments: const [
          ButtonSegment(value: RenderMode.loop, label: Text('Seamless loop')),
          ButtonSegment(value: RenderMode.oneShot, label: Text('One-shot + tail')),
        ],
        selected: {_mode},
        onSelectionChanged: (s) => setState(() => _mode = s.first),
      ),
      const SizedBox(height: 8),
      DropdownButtonFormField<Interpolation>(
        initialValue: _quality,
        decoration: const InputDecoration(labelText: 'Pitch-shift interpolation'),
        items: [for (final q in Interpolation.values) DropdownMenuItem(value: q, child: Text(q.name))],
        onChanged: (v) => setState(() => _quality = v!),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Normalize mix to −14 LUFS (ceiling −1 dBFS)'),
        value: _normalize,
        onChanged: (v) => setState(() => _normalize = v),
      ),
      Wrap(spacing: 8, children: [
        FilterChip(label: const Text('Drums'), selected: _drums, onSelected: (v) => setState(() => _drums = v)),
        FilterChip(label: const Text('Arp'), selected: _arp, onSelected: (v) => setState(() => _arp = v)),
        FilterChip(label: const Text('Bass'), selected: _bass, onSelected: (v) => setState(() => _bass = v)),
      ]),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.icon(
          onPressed: _busy ? null : _render,
          icon: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.graphic_eq),
          label: const Text('Render'),
        ),
        FilledButton.tonalIcon(
          onPressed: _wav == null ? null : _play,
          icon: const Icon(Icons.play_arrow),
          label: Text(_renderedMode == RenderMode.loop ? 'Play looped' : 'Play'),
        ),
        OutlinedButton.icon(
          onPressed: _stop,
          icon: const Icon(Icons.stop),
          label: const Text('Stop'),
        ),
        OutlinedButton.icon(
          onPressed: _wav == null
              ? null
              : () async {
                  final msg = await saveWav('sampler_x_demo_${_tempo.round()}bpm.wav', _wav!);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
                  }
                },
          icon: const Icon(Icons.save_alt),
          label: const Text('Save WAV'),
        ),
      ]),
      const SizedBox(height: 12),
      Text(_info),
    ]);
  }
}
