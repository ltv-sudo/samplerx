import 'package:sampler_x/sampler_x.dart';

import 'loop_player_native.dart' if (dart.library.js_interop) 'loop_player_web.dart' as impl;

/// Plays a rendered seamless loop (RenderMode.loop) gaplessly until [stop].
///
/// Player packages restart a file at its end by seeking back to the start,
/// which leaves an audible gap (just_audio's LoopMode.one does this on web
/// and iOS). This player avoids that:
/// * web: Web Audio `AudioBufferSourceNode` with `loop = true`
///   (sample-accurate looping inside the browser's audio engine);
/// * Android/iOS: just_audio playing a `RepeatedWav`, one long continuous
///   file made of back-to-back copies of the loop (about an hour).
/// Plays [loop] through the same looping mechanism as [LoopPlayer] across
/// at least two loop boundaries and checks the output is continuous.
/// Returns a description; throws a String/Exception on failure.
Future<String> verifyGaplessLoop(AudioBuffer loop) => impl.verifyGaplessLoop(loop);

abstract class LoopPlayer {
  factory LoopPlayer() = impl.PlatformLoopPlayer;

  /// Starts looping [loop] from the beginning (stops any previous loop).
  Future<void> start(AudioBuffer loop);

  /// Stops the loop.
  Future<void> stop();

  /// Releases resources.
  void dispose();
}
