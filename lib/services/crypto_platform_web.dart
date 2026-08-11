import 'dart:js_interop';
import 'dart:typed_data';

/// Web implementations backed by the browser's native WebCrypto
/// (`crypto.subtle`), which runs in optimised native code off the Dart
/// interpreter's hot path.
///
/// Minimal hand-rolled interop rather than `package:web`'s SubtleCrypto
/// bindings, so the exact argument types are pinned here and cannot shift
/// under a package upgrade.

@JS('crypto.subtle')
external _SubtleCrypto get _subtle;

extension type _SubtleCrypto._(JSObject _) implements JSObject {
  external JSPromise<JSObject> importKey(
    String format,
    JSUint8Array keyData,
    JSAny algorithm,
    bool extractable,
    JSArray<JSString> keyUsages,
  );

  external JSPromise<JSArrayBuffer> deriveBits(
    JSObject algorithm,
    JSObject baseKey,
    int length,
  );

  external JSPromise<JSArrayBuffer> decrypt(
    JSObject algorithm,
    JSObject key,
    JSUint8Array data,
  );
}

extension type _Pbkdf2Params._(JSObject _) implements JSObject {
  external factory _Pbkdf2Params({
    String name,
    JSUint8Array salt,
    int iterations,
    String hash,
  });
}

extension type _AesGcmParams._(JSObject _) implements JSObject {
  external factory _AesGcmParams({
    String name,
    JSUint8Array iv,
    int tagLength,
  });
}

/// PBKDF2-HMAC-SHA256. Produces the same bytes as the PointyCastle path -
/// PBKDF2 is a standard, so a matching salt/iteration count/hash gives an
/// identical key, which is what lets a web restore open blocks the desktop
/// agent sealed.
Future<Uint8List> derivePbkdf2Sha256({
  required Uint8List password,
  required Uint8List salt,
  required int iterations,
  required int keyLengthBytes,
}) async {
  final JSObject baseKey = await _subtle
      .importKey(
        'raw',
        password.toJS,
        'PBKDF2'.toJS,
        false,
        <JSString>['deriveBits'.toJS].toJS,
      )
      .toDart;

  final JSArrayBuffer bits = await _subtle
      .deriveBits(
        _Pbkdf2Params(
          name: 'PBKDF2',
          salt: salt.toJS,
          iterations: iterations,
          hash: 'SHA-256',
        ),
        baseKey,
        keyLengthBytes * 8,
      )
      .toDart;

  return bits.toDart.asUint8List();
}

/// AES-256-GCM decrypt.
///
/// WebCrypto expects the 16-byte tag appended to the ciphertext, which is
/// exactly the layout PointyCastle's GCM mode writes, so [cipherWithTag] is
/// passed through untouched. A wrong key or tampered payload rejects here as
/// an `OperationError`, which the caller turns into a `CryptoFailure`.
Future<Uint8List> aesGcmDecrypt({
  required Uint8List key,
  required Uint8List iv,
  required Uint8List cipherWithTag,
}) async {
  final JSObject aesKey = await _subtle
      .importKey(
        'raw',
        key.toJS,
        'AES-GCM'.toJS,
        false,
        <JSString>['decrypt'.toJS].toJS,
      )
      .toDart;

  final JSArrayBuffer plain = await _subtle
      .decrypt(
        _AesGcmParams(name: 'AES-GCM', iv: iv.toJS, tagLength: 128),
        aesKey,
        cipherWithTag.toJS,
      )
      .toDart;

  return plain.toDart.asUint8List();
}
