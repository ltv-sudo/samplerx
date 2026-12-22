import 'dart:typed_data';

/// Whether [readAudioFile] can read from a file system on this platform.
bool get canAccessFileSystem => false;

/// Saves [bytes] to [path] (native) or downloads them (web).
Future<void> saveAudioFile(String path, Uint8List bytes,
        {String mimeType = 'audio/wav'}) =>
    throw UnsupportedError('File saving is not supported on this platform.');

/// Reads the file at [path] (native only).
Future<Uint8List> readAudioFile(String path) =>
    throw UnsupportedError('File reading is not supported on this platform.');
