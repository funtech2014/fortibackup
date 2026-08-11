import 'dart:typed_data';

import 'file_saver_io.dart'
    if (dart.library.js_interop) 'file_saver_web.dart'
    as impl;

/// Hands restored bytes to the user as a file.
///
/// The implementation is chosen at compile time: on the web this becomes an
/// object-URL anchor click so the browser shows its native download prompt,
/// and on desktop it writes to the downloads directory. The conditional import
/// is what keeps `dart:html` out of the Windows agent build and `dart:io` out
/// of the web bundle - importing either unconditionally breaks the other
/// target.
class FileSaver {
  const FileSaver();

  /// Saves [bytes] under [fileName]. Returns where it went, for logging.
  Future<String> save({required String fileName, required Uint8List bytes}) =>
      impl.saveBytes(fileName: sanitiseFileName(fileName), bytes: bytes);
}

/// Strips path separators and characters Windows/macOS reject in a filename.
///
/// Restored names come from paths recorded on a possibly-compromised machine,
/// so a name like `..\..\startup\evil.exe` must not be able to escape the
/// download directory.
String sanitiseFileName(String name) {
  final String base = name.split(RegExp(r'[\\/]')).last;
  final String cleaned = base
      .replaceAll(RegExp(r'[<>:"|?*\x00-\x1F]'), '_')
      .replaceAll(RegExp(r'^\.+'), '')
      .trim();
  if (cleaned.isEmpty) return 'restored_file';
  // Windows caps a path component at 255 characters.
  return cleaned.length <= 255 ? cleaned : cleaned.substring(0, 255);
}
