import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Whether [readAudioFile] can read from a file system on this platform.
bool get canAccessFileSystem => false;

/// Triggers a browser download of [bytes]. The file name is the last
/// segment of [path] (e.g. `'out/song.wav'` downloads `song.wav`).
Future<void> saveAudioFile(String path, Uint8List bytes,
    {String mimeType = 'audio/wav'}) async {
  final name = path.split(RegExp(r'[/\\]')).last;
  final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mimeType));
  final url = web.URL.createObjectURL(blob);
  final anchor = web.HTMLAnchorElement()
    ..href = url
    ..download = name.isEmpty ? 'audio.wav' : name;
  web.document.body?.append(anchor);
  anchor.click();
  anchor.remove();
  // Give the browser a moment to start the download before revoking.
  await Future<void>.delayed(const Duration(seconds: 1));
  web.URL.revokeObjectURL(url);
}

/// Not supported on the web.
Future<Uint8List> readAudioFile(String path) =>
    throw UnsupportedError('readAudioFile is not available on the web; '
        'load bytes with rootBundle, http or a file picker.');
