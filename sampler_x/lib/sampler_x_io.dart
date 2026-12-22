/// Optional file I/O for Sampler X.
///
/// Import this **in addition to** `package:sampler_x/sampler_x.dart` when you
/// need to save or load files. It works on every platform via conditional
/// imports:
///
/// * Native (Android, iOS, desktop, Dart VM): reads/writes the file system
///   with `dart:io`. Pass an absolute path (in Flutter, get a directory from
///   `path_provider`, e.g. `getApplicationDocumentsDirectory()`).
/// * Web: [saveAudioFile] triggers a browser download named after the last
///   path segment; [readAudioFile] throws [UnsupportedError] (load bytes via
///   `rootBundle`, an HTTP request or a file picker instead).
///
/// ```dart
/// import 'package:sampler_x/sampler_x.dart';
/// import 'package:sampler_x/sampler_x_io.dart';
///
/// final result = const SequenceRenderer().render(sequence);
/// await saveAudioFile('${dir.path}/song.wav', result.toWav());
/// ```
library;

export 'src/io/file_io_stub.dart'
    if (dart.library.io) 'src/io/file_io_native.dart'
    if (dart.library.js_interop) 'src/io/file_io_web.dart';
