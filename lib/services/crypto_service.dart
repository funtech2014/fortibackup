import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:encrypt/encrypt.dart' as enc;
import 'package:pointycastle/export.dart' as pc;

import 'crypto_platform.dart' as platform;

/// Client-side cryptography for the zero-knowledge backup path.
///
/// Every block is encrypted on the agent machine before upload, so the storage
/// bucket only ever holds ciphertext and the passphrase never leaves the
/// device. Blocks are addressed by the SHA-256 of their *plaintext*, which is
/// what makes cross-machine deduplication possible - two machines holding the
/// same file derive the same address without either revealing its contents.
class CryptoService {
  const CryptoService._();

  /// AES-256 requires a 32-byte key.
  static const int keyLengthBytes = 32;

  /// GCM's recommended nonce length. Using 12 bytes keeps the counter block
  /// construction standard and avoids an extra GHASH pass.
  static const int ivLengthBytes = 12;

  /// GCM authentication tag length, appended to the ciphertext by PointyCastle.
  static const int macLengthBytes = 16;

  /// PBKDF2 work factor. High enough to make brute-forcing a weak passphrase
  /// expensive, low enough that deriving once per run is imperceptible.
  static const int pbkdf2Iterations = 120000;

  /// Domain-separation salt for key derivation.
  ///
  /// A fixed salt is a deliberate trade-off: key derivation must be
  /// deterministic so that the same passphrase reproduces the same key on any
  /// machine, which is what lets a restore run on replacement hardware. The
  /// per-block IV supplies the randomness that actually matters. Rotate this
  /// constant only alongside a full re-encryption of the estate.
  static const String derivationSalt = 'fortibackup.v1.block-key';

  static final Random _secureRandom = Random.secure();

  // -------------------------------------------------------------- addressing

  /// Hex-encoded SHA-256 digest, the content address of a block.
  static String computeSha256(Uint8List bytes) =>
      crypto.sha256.convert(bytes).toString();

  /// SHA-256 of a UTF-8 string. Handy for device ids and manifest keys.
  static String computeSha256OfString(String value) =>
      crypto.sha256.convert(utf8.encode(value)).toString();

  // ------------------------------------------------------------- derivation

  /// Stretches a human passphrase into a 32-byte AES key, using the fastest
  /// primitive the platform offers - WebCrypto in the browser, PointyCastle
  /// natively. Both produce identical bytes.
  ///
  /// Prefer this over [deriveKeyBytes] anywhere that can await: the pure-Dart
  /// path costs ~1.2s natively and tens of seconds compiled to JavaScript,
  /// all of it blocking the calling isolate.
  static Future<Uint8List> deriveKeyBytesAsync(String secretKey) {
    return platform.derivePbkdf2Sha256(
      password: Uint8List.fromList(utf8.encode(secretKey)),
      salt: Uint8List.fromList(utf8.encode(derivationSalt)),
      iterations: pbkdf2Iterations,
      keyLengthBytes: keyLengthBytes,
    );
  }

  /// Reverses [encryptBlockWithKey] using the platform's native AES-GCM.
  ///
  /// Same envelope contract as [decryptBlockWithKey]; throws [CryptoFailure]
  /// on a truncated buffer or a tag that does not verify.
  static Future<Uint8List> decryptBlockWithKeyAsync(
    Uint8List sealedBytes,
    Uint8List keyBytes,
  ) async {
    _assertKeyLength(keyBytes);

    if (sealedBytes.length <= ivLengthBytes + macLengthBytes) {
      throw const CryptoFailure(
        'Sealed block is too short to contain an IV, ciphertext and tag.',
      );
    }

    try {
      return await platform.aesGcmDecrypt(
        key: keyBytes,
        iv: Uint8List.sublistView(sealedBytes, 0, ivLengthBytes),
        cipherWithTag: Uint8List.sublistView(sealedBytes, ivLengthBytes),
      );
    } catch (e) {
      throw CryptoFailure('Block failed authentication: $e');
    }
  }

  /// Stretches a human passphrase into a 32-byte AES key with PBKDF2-HMAC-SHA256.
  static Uint8List deriveKeyBytes(String secretKey) {
    final pc.KeyDerivator kdf =
        pc.PBKDF2KeyDerivator(pc.HMac(pc.SHA256Digest(), 64))..init(
          pc.Pbkdf2Parameters(
            Uint8List.fromList(utf8.encode(derivationSalt)),
            pbkdf2Iterations,
            keyLengthBytes,
          ),
        );
    return kdf.process(Uint8List.fromList(utf8.encode(secretKey)));
  }

  /// Cryptographically secure random bytes, used for IVs.
  static Uint8List randomBytes(int length) {
    final Uint8List out = Uint8List(length);
    for (int i = 0; i < length; i++) {
      out[i] = _secureRandom.nextInt(256);
    }
    return out;
  }

  // -------------------------------------------------------------- encryption

  /// Encrypts one block with AES-256-GCM.
  ///
  /// Returns `IV || ciphertext || tag` as a single buffer. Prefixing the IV
  /// makes each block self-describing, so [decryptBlock] needs nothing but the
  /// passphrase - no sidecar metadata to keep in sync, and no ordering
  /// requirement between blocks.
  ///
  /// Key derivation is the expensive part; use [encryptBlockWithKey] when
  /// processing many blocks in one run.
  static Future<Uint8List> encryptBlock(
    Uint8List plainBytes,
    String secretKey,
  ) async {
    final Uint8List keyBytes = deriveKeyBytes(secretKey);
    return encryptBlockWithKey(plainBytes, keyBytes);
  }

  /// Same as [encryptBlock] but takes a pre-derived 32-byte key.
  static Uint8List encryptBlockWithKey(
    Uint8List plainBytes,
    Uint8List keyBytes,
  ) {
    _assertKeyLength(keyBytes);

    final Uint8List ivBytes = randomBytes(ivLengthBytes);
    final enc.Encrypter encrypter = enc.Encrypter(
      enc.AES(enc.Key(keyBytes), mode: enc.AESMode.gcm),
    );
    final enc.Encrypted sealed = encrypter.encryptBytes(
      plainBytes,
      iv: enc.IV(ivBytes),
    );

    // IV first so the reader can slice it off without knowing the payload size.
    final Uint8List out = Uint8List(ivBytes.length + sealed.bytes.length);
    out.setRange(0, ivBytes.length, ivBytes);
    out.setRange(ivBytes.length, out.length, sealed.bytes);
    return out;
  }

  /// Reverses [encryptBlock].
  ///
  /// Throws [CryptoFailure] if the buffer is truncated or the GCM tag does not
  /// verify - the latter means the ciphertext was tampered with or the
  /// passphrase is wrong, and the two are indistinguishable by design.
  static Future<Uint8List> decryptBlock(
    Uint8List sealedBytes,
    String secretKey,
  ) async {
    final Uint8List keyBytes = deriveKeyBytes(secretKey);
    return decryptBlockWithKey(sealedBytes, keyBytes);
  }

  /// Same as [decryptBlock] but takes a pre-derived 32-byte key.
  static Uint8List decryptBlockWithKey(
    Uint8List sealedBytes,
    Uint8List keyBytes,
  ) {
    _assertKeyLength(keyBytes);

    if (sealedBytes.length <= ivLengthBytes + macLengthBytes) {
      throw const CryptoFailure(
        'Sealed block is too short to contain an IV, ciphertext and tag.',
      );
    }

    final Uint8List ivBytes = Uint8List.sublistView(
      sealedBytes,
      0,
      ivLengthBytes,
    );
    final Uint8List cipherBytes = Uint8List.sublistView(
      sealedBytes,
      ivLengthBytes,
    );

    final enc.Encrypter encrypter = enc.Encrypter(
      enc.AES(enc.Key(keyBytes), mode: enc.AESMode.gcm),
    );

    try {
      final List<int> plain = encrypter.decryptBytes(
        enc.Encrypted(cipherBytes),
        iv: enc.IV(ivBytes),
      );
      return Uint8List.fromList(plain);
    } catch (e) {
      throw CryptoFailure('Block failed authentication: $e');
    }
  }

  /// Verifies a round-trip on a small probe, so the agent can fail fast on a
  /// misconfigured passphrase rather than midway through a large run.
  static bool selfTest(String secretKey) {
    try {
      final Uint8List probe = Uint8List.fromList(
        utf8.encode('fortibackup-selftest'),
      );
      final Uint8List key = deriveKeyBytes(secretKey);
      final Uint8List sealed = encryptBlockWithKey(probe, key);
      final Uint8List opened = decryptBlockWithKey(sealed, key);
      return computeSha256(opened) == computeSha256(probe);
    } catch (_) {
      return false;
    }
  }

  static void _assertKeyLength(Uint8List keyBytes) {
    if (keyBytes.length != keyLengthBytes) {
      throw CryptoFailure(
        'AES-256 needs a $keyLengthBytes-byte key, got ${keyBytes.length}.',
      );
    }
  }
}

/// Raised when encryption, decryption or key handling fails.
class CryptoFailure implements Exception {
  const CryptoFailure(this.message);

  final String message;

  @override
  String toString() => 'CryptoFailure: $message';
}
