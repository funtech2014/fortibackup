/// Platform-specific implementations of the two expensive primitives on the
/// restore path: PBKDF2 key derivation and AES-256-GCM decryption.
///
/// Pure-Dart crypto compiled to JavaScript is far too slow for 120k PBKDF2
/// iterations - measured at ~1.2s natively, which becomes tens of seconds to
/// minutes under DDC, synchronously blocking the UI thread. The browser's
/// native WebCrypto does the same derivation in ~80ms, and produces a
/// byte-identical key (verified against PointyCastle), so it is a safe
/// drop-in that keeps existing backups restorable.
///
/// Same conditional-import pattern as `file_saver.dart`.
library;

export 'crypto_platform_io.dart'
    if (dart.library.js_interop) 'crypto_platform_web.dart';
