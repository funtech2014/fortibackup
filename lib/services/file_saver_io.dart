import 'dart:io';
import 'dart:typed_data';

/// Desktop/VM fallback so the Windows agent and unit tests still compile.
///
/// The dashboard restore flow is web-only, but this file is what the
/// conditional import resolves to everywhere else. Writes into the user's
/// Downloads folder, de-duplicating the name rather than clobbering an
/// existing file.
Future<String> saveBytes({
  required String fileName,
  required Uint8List bytes,
}) async {
  final Directory target = await _downloadsDirectory();
  final File file = File(_uniquePath(target.path, fileName));
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<Directory> _downloadsDirectory() async {
  final String? home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];

  if (home != null && home.isNotEmpty) {
    final Directory downloads = Directory(
      '$home${Platform.pathSeparator}Downloads',
    );
    if (await downloads.exists()) return downloads;
    try {
      return await downloads.create(recursive: true);
    } on FileSystemException {
      // Fall through to the temp directory below.
    }
  }
  return Directory.systemTemp;
}

/// Appends " (2)", " (3)" and so on before the extension when the name is taken.
String _uniquePath(String directory, String fileName) {
  final String sep = Platform.pathSeparator;
  String candidate = '$directory$sep$fileName';
  if (!File(candidate).existsSync()) return candidate;

  final int dot = fileName.lastIndexOf('.');
  final String stem = dot <= 0 ? fileName : fileName.substring(0, dot);
  final String ext = dot <= 0 ? '' : fileName.substring(dot);

  for (int i = 2; i < 1000; i++) {
    candidate = '$directory$sep$stem ($i)$ext';
    if (!File(candidate).existsSync()) return candidate;
  }
  // Pathological case: fall back to a timestamped name.
  return '$directory$sep$stem-${DateTime.now().millisecondsSinceEpoch}$ext';
}
