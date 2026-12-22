import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sampler_x/sampler_x_io.dart';

/// Saves [bytes] as [fileName]: into the app documents folder on
/// Android/iOS, or as a browser download on the web. Returns a description
/// of where it went.
Future<String> saveWav(String fileName, Uint8List bytes) async {
  if (kIsWeb) {
    await saveAudioFile(fileName, bytes);
    return 'Downloaded $fileName';
  }
  final dir = await getApplicationDocumentsDirectory();
  final path = '${dir.path}/$fileName';
  await saveAudioFile(path, bytes);
  return 'Saved to $path';
}

/// Native only: reads a file back (used by the self test).
Future<Uint8List?> readBack(String fileName) async {
  if (!canAccessFileSystem) return null;
  final dir = await getApplicationDocumentsDirectory();
  return readAudioFile('${dir.path}/$fileName');
}
