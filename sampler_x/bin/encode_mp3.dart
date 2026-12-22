// Prepares WAV recordings and encodes them as mono MP3s with LAME: each
// source is reduced to one channel (averaged when its channels correlate,
// otherwise the louder one), optionally resampled and limited in length, its
// inaudible tail is cut and faded, and LAME encodes it with gapless info, so
// Mp3Codec decodes exactly those frames.
//
//   dart run sampler_x:encode_mp3 [options] <wav file or folder>...
//
//   --out-dir <dir>                  write there (default: next to each source)
//   --lame <path>                    the LAME binary (default: lame on PATH)
//   --average-min-correlation <x>    default 0.5
//   --tail-threshold-db <dB>         default -70 (relative to the peak)
//   --tail-margin-seconds <s>        default 0.02
//   --tail-fade-seconds <s>          default 0.05
//   --sample-rate <hz>               resample to this rate (sinc); default:
//                                    keep the source's
//   --max-seconds <s>                keep at most this long; default: all
//   --max-fade-seconds <s>           fade over the end of a sample cut by
//                                    --max-seconds; default 0.5
//
// A folder contributes every file whose name ends in "wav" (any case,
// including the undotted "As1wav"). `<name>.wav` becomes `<name>.mp3`.
import 'dart:io';

import 'package:sampler_x/sampler_x.dart';

/// LAME VBR quality 0 and the slowest, best search; no ReplayGain analysis.
const List<String> lameArgs = [
  '--quiet',
  '-m',
  'm',
  '-V',
  '0',
  '-q',
  '0',
  '--noreplaygain',
];

Future<void> main(List<String> args) async {
  exitCode = await run(args);
}

/// Runs the command; returns the exit code.
Future<int> run(List<String> args) async {
  final options = <String, String>{};
  final sources = <String>[];
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a.startsWith('--')) {
      if (i + 1 >= args.length) {
        stderr.writeln('$a needs a value.');
        return 64;
      }
      options[a.substring(2)] = args[++i];
    } else {
      sources.add(a);
    }
  }
  const known = {
    'out-dir',
    'lame',
    'average-min-correlation',
    'tail-threshold-db',
    'tail-margin-seconds',
    'tail-fade-seconds',
    'sample-rate',
    'max-seconds',
    'max-fade-seconds',
  };
  final unknown = options.keys.where((k) => !known.contains(k));
  if (unknown.isNotEmpty || sources.isEmpty) {
    stderr.writeln(
      unknown.isNotEmpty
          ? 'Unknown option --${unknown.first}.'
          : 'Usage: dart run sampler_x:encode_mp3 [options] <wav file or folder>...',
    );
    return 64;
  }
  double number(String key, double fallback) {
    final v = options[key];
    return v == null ? fallback : double.parse(v);
  }

  final mono = MonoConversion(
    averageMinCorrelation: number('average-min-correlation', 0.5),
  );
  final tail = TailTrim(
    thresholdDbRelativeToPeak: number('tail-threshold-db', -70),
    marginSeconds: number('tail-margin-seconds', 0.02),
    fadeOutSeconds: number('tail-fade-seconds', 0.05),
  );
  final sampleRate = options['sample-rate'] == null
      ? null
      : int.parse(options['sample-rate']!);
  final maxSeconds = options['max-seconds'] == null
      ? null
      : double.parse(options['max-seconds']!);
  final length = maxSeconds == null
      ? null
      : LengthLimit(
          maxSeconds: maxSeconds,
          fadeOutSeconds: number('max-fade-seconds', 0.5),
        );
  final lame = options['lame'] ?? 'lame';
  final outDir = options['out-dir'];

  try {
    final check = await Process.run(lame, ['--version']);
    if (check.exitCode != 0) throw const ProcessException('lame', []);
  } on ProcessException {
    stderr.writeln('LAME is not installed (brew install lame).');
    return 1;
  }

  final files = <String>[
    for (final s in sources)
      if (FileSystemEntity.isDirectorySync(s))
        ...Directory(s)
            .listSync()
            .whereType<File>()
            .map((f) => f.path)
            .where(isWav)
      else
        s,
  ]..sort();
  if (outDir != null) Directory(outDir).createSync(recursive: true);

  final temp = await Directory.systemTemp.createTemp('encode_mp3');
  var wavBytes = 0, mp3Bytes = 0;
  try {
    for (final path in files) {
      final bytes = File(path).readAsBytesSync();
      final source = WavCodec.decode(bytes);
      final (:buffer, :downmix) = AudioProcessor.downmixToMono(
        source,
        averageMinCorrelation: mono.averageMinCorrelation,
      );
      final resampled = sampleRate == null
          ? buffer
          : AudioProcessor.resample(buffer, sampleRate);
      final prepared = SamplePrep(length: length, tail: tail).apply(resampled);
      final wav = File('${temp.path}/in.wav')
        ..writeAsBytesSync(prepared.toWavBytes(dither: true));
      final name = mp3Name(path.split(Platform.pathSeparator).last);
      final out = outDir == null
          ? mp3Name(path)
          : '$outDir${Platform.pathSeparator}$name';
      final result = await Process.run(lame, [...lameArgs, wav.path, out]);
      if (result.exitCode != 0) {
        stderr.writeln('$path: lame failed: ${result.stderr}');
        return 1;
      }
      final size = File(out).lengthSync();
      wavBytes += bytes.length;
      mp3Bytes += size;
      stdout.writeln(
        '${name.padRight(12)} '
        '${source.channelCount}ch ${downmix.name.padRight(7)} '
        '${source.sampleRate == prepared.sampleRate ? '' : '${source.sampleRate} → ${prepared.sampleRate} Hz '}'
        '${source.durationSeconds.toStringAsFixed(2).padLeft(6)} s → '
        '${prepared.durationSeconds.toStringAsFixed(2).padLeft(5)} s  '
        '${(bytes.length / 1024).round().toString().padLeft(5)} KB → '
        '${(size / 1024).round().toString().padLeft(4)} KB',
      );
    }
  } finally {
    await temp.delete(recursive: true);
  }
  stdout.writeln(
    '${files.length} files: ${(wavBytes / 1048576).toStringAsFixed(1)} MB '
    'WAV → ${(mp3Bytes / 1048576).toStringAsFixed(1)} MB MP3',
  );
  return 0;
}

/// `KD1.wav` → `KD1.mp3`; also the undotted `As1wav` → `As1.mp3`.
String mp3Name(String wavPath) =>
    wavPath.replaceFirst(RegExp(r'\.?wav$', caseSensitive: false), '.mp3');

bool isWav(String path) => RegExp(r'wav$', caseSensitive: false).hasMatch(path);
