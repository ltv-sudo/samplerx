import 'dart:js_interop';

import 'package:sampler_x/sampler_x.dart';
import 'package:web/web.dart' as web;

import 'loop_player.dart';

/// Copies a sampler_x buffer into a Web Audio buffer of [ctx].
web.AudioBuffer toWebAudioBuffer(web.BaseAudioContext ctx, AudioBuffer b) {
  final wb = ctx.createBuffer(b.channelCount, b.frameCount, b.sampleRate);
  for (var c = 0; c < b.channelCount; c++) {
    wb.copyToChannel(b.channel(c).toJS, c);
  }
  return wb;
}

class PlatformLoopPlayer implements LoopPlayer {
  web.AudioContext? _ctx;
  web.AudioBufferSourceNode? _source;

  @override
  Future<void> start(AudioBuffer loop) async {
    await stop();
    // Created lazily from a user gesture (browser autoplay rules).
    final ctx = _ctx ??= web.AudioContext();
    await ctx.resume().toDart;
    final src = ctx.createBufferSource()
      ..buffer = toWebAudioBuffer(ctx, loop)
      ..loop = true;
    src.connect(ctx.destination);
    src.start();
    _source = src;
  }

  @override
  Future<void> stop() async {
    _source?.stop();
    _source?.disconnect();
    _source = null;
  }

  @override
  void dispose() {
    stop();
    _ctx?.close();
  }
}

/// Renders 2.5 passes of the looping AudioBufferSourceNode in an
/// OfflineAudioContext and compares every output sample with the loop tiled
/// back to back. Any gap or offset at a boundary would show up as a mismatch.
Future<String> verifyGaplessLoop(AudioBuffer loop) async {
  final frames = loop.frameCount;
  final total = (frames * 2.5).round();
  final ctx = web.OfflineAudioContext(loop.channelCount.toJS, total, loop.sampleRate);
  final src = ctx.createBufferSource()
    ..buffer = toWebAudioBuffer(ctx, loop)
    ..loop = true;
  src.connect(ctx.destination);
  src.start();
  final out = await ctx.startRendering().toDart;
  var maxErr = 0.0;
  for (var c = 0; c < loop.channelCount; c++) {
    final got = out.getChannelData(c).toDart;
    final want = loop.channel(c);
    for (var i = 0; i < total; i++) {
      final e = (got[i] - want[i % frames]).abs();
      if (e > maxErr) maxErr = e;
    }
  }
  if (maxErr > 1e-6) throw Exception('Web Audio loop differs from tiled audio by $maxErr');
  return 'Web Audio looped 2.5 passes ($total frames): identical to the loop tiled back to back '
      '(max error $maxErr)';
}
