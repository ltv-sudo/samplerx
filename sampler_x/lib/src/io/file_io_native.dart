import 'dart:io';
import 'dart:typed_data';

/// Whether [readAudioFile] can read from a file system on this platform.
bool get canAccessFileSystem => true;

/// Writes [bytes] to [path], creating parent directories as needed.
/// [mimeType] is ignored on native platforms.
Future<void> saveAudioFile(String path, Uint8List bytes,
    {String mimeType = 'audio/wav'}) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
}

/// Reads the file at [path].
Future<Uint8List> readAudioFile(String path) => File(path).readAsBytes();
