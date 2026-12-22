import 'package:just_audio/just_audio.dart';
import 'package:sampler_x/sampler_x.dart';

import 'loop_player.dart';

/// Serves a [RepeatedWav] lazily to just_audio's local proxy.
// ignore_for_file: experimental_member_use
class RepeatedWavSource extends StreamAudioSource {
  RepeatedWavSource(this.wav);
  final RepeatedWav wav;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    start ??= 0;
    end ??= wav.length;
    return StreamAudioResponse(
      sourceLength: wav.length,
      contentLength: end - start,
      offset: start,
      stream: wav.stream(start, end),
      contentType: wav.contentType,
    );
  }
}

class PlatformLoopPlayer implements LoopPlayer {
  final AudioPlayer _player = AudioPlayer();

  /// The player, exposed for the self test.
  AudioPlayer get player => _player;

  @override
  Future<void> start(AudioBuffer loop) async {
    await _player.stop();
    await _player.setAudioSource(RepeatedWavSource(RepeatedWav(loop)));
    // Only reached after ~1 hour; a single restart there is acceptable.
    await _player.setLoopMode(LoopMode.one);
    // ignore: discarded_futures
    _player.play();
  }

  @override
  Future<void> stop() => _player.stop();

  @override
  void dispose() => _player.dispose();
}

/// Loads a [RepeatedWav] into just_audio, starts muted playback just before
/// the first loop boundary and checks that the position runs straight
/// through it (no restart, no stall) and that the stream bytes at the
/// boundary are contiguous.
Future<String> verifyGaplessLoop(AudioBuffer loop) async {
  final wav = RepeatedWav(loop);
  // Bytes across the first boundary must equal the loop's end + start.
  final frameBytes = loop.channelCount * 2;
  final boundary = RepeatedWav.headerLength + loop.frameCount * frameBytes;
  final across = wav.read(boundary - 8 * frameBytes, boundary + 8 * frameBytes);
  final first = wav.read(RepeatedWav.headerLength, RepeatedWav.headerLength + 8 * frameBytes);
  for (var i = 0; i < first.length; i++) {
    if (across[8 * frameBytes + i] != first[i]) throw Exception('boundary bytes differ');
  }
  final player = AudioPlayer();
  try {
    final d = await player.setAudioSource(RepeatedWavSource(wav)).timeout(const Duration(seconds: 30));
    final expectedMs = (wav.durationSeconds * 1000).round();
    if (d == null || (d.inMilliseconds - expectedMs).abs() > 100) {
      throw Exception('duration $d, expected ${expectedMs}ms');
    }
    final loopMs = (loop.durationSeconds * 1000).round();
    await player.setVolume(0);
    await player.seek(Duration(milliseconds: loopMs - 700));
    // ignore: discarded_futures
    player.play();
    // Let playback settle (the first position readings are extrapolated).
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final positions = <int>[];
    for (var i = 0; i < 14; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      positions.add(player.position.inMilliseconds);
    }
    await player.stop();
    for (var i = 1; i < positions.length; i++) {
      if (positions[i] < positions[i - 1]) throw Exception('position jumped back: $positions');
    }
    if (positions.last < loopMs + 500) {
      throw Exception('did not play through the boundary at $loopMs ms: $positions');
    }
    return 'one continuous ${(wav.durationSeconds / 60).toStringAsFixed(0)}-minute stream '
        '(${wav.repeats} loops); played through the boundary at ${loopMs}ms '
        '(${positions.first}→${positions.last} ms) without restarting';
  } finally {
    await player.dispose();
  }
}
