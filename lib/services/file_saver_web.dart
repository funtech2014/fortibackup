import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Web download: wrap the bytes in a Blob, point a hidden anchor at an object
/// URL and click it. This is the only way to make the browser show its own
/// "Save as" prompt for bytes that were generated in the tab - there is no
/// filesystem to write to, and the plaintext must never leave the client.
Future<String> saveBytes({
  required String fileName,
  required Uint8List bytes,
}) async {
  // `application/octet-stream` stops the browser from trying to render the
  // file (which would preview a PDF instead of saving it).
  final web.Blob blob = web.Blob(
    <JSUint8Array>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'application/octet-stream'),
  );

  final String url = web.URL.createObjectURL(blob);

  try {
    final web.HTMLAnchorElement anchor =
        web.document.createElement('a') as web.HTMLAnchorElement;
    anchor.href = url;
    anchor.download = fileName;
    // Keep it out of the layout; it only exists to be clicked.
    anchor.style.display = 'none';
    web.document.body?.appendChild(anchor);
    anchor.click();
    anchor.remove();
  } finally {
    // Revoking immediately can race the download in some browsers, so give
    // the navigation a moment before releasing the blob's memory.
    Future<void>.delayed(const Duration(seconds: 30), () {
      web.URL.revokeObjectURL(url);
    });
  }

  return fileName;
}
