import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

/// Serves in-memory WAV bytes to just_audio (works on Android, iOS, web).
///
/// This is the integration recipe documented in sampler_x's AGENT_GUIDE.
// just_audio marks StreamAudioSource experimental; it is the supported way
// to play in-memory bytes on every platform.
// ignore_for_file: experimental_member_use
class WavBytesSource extends StreamAudioSource {
  WavBytesSource(this.bytes, {super.tag});
  final Uint8List bytes;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    start ??= 0;
    end ??= bytes.length;
    return StreamAudioResponse(
      sourceLength: bytes.length,
      contentLength: end - start,
      offset: start,
      stream: Stream.value(bytes.sublist(start, end)),
      contentType: 'audio/wav',
    );
  }
}

/// A tiny pool of just_audio players so short sounds can overlap.
class WavPlayer {
  WavPlayer({int voices = 4}) : _players = List.generate(voices, (_) => AudioPlayer());

  final List<AudioPlayer> _players;
  int _next = 0;

  /// Whether the main (first) player is playing.
  Stream<bool> get playingStream => _players.first.playingStream;

  /// Plays [wav] once on the next free player. For seamless loops use
  /// LoopPlayer: just_audio's LoopMode.one restarts with a gap.
  Future<void> play(Uint8List wav) async {
    final p = _players[_next++ % _players.length];
    try {
      await p.stop();
      await p.setAudioSource(WavBytesSource(wav));
      await p.setLoopMode(LoopMode.off);
      await p.seek(Duration.zero);
      // ignore: discarded_futures
      p.play();
    } catch (e) {
      debugPrint('Playback failed: $e');
      rethrow;
    }
  }

  /// Stops all players.
  Future<void> stop() async {
    for (final p in _players) {
      await p.stop();
    }
  }

  void dispose() {
    for (final p in _players) {
      p.dispose();
    }
  }
}
