import 'dart:typed_data';

import 'package:encrypt/encrypt.dart' as enc;
import 'package:pointycastle/export.dart' as pc;

/// Native (VM/AOT) implementations. Pure Dart is fast enough here - AOT
/// compiles the HMAC inner loop to real machine code.

/// PBKDF2-HMAC-SHA256.
Future<Uint8List> derivePbkdf2Sha256({
  required Uint8List password,
  required Uint8List salt,
  required int iterations,
  required int keyLengthBytes,
}) async {
  final pc.KeyDerivator kdf = pc.PBKDF2KeyDerivator(
    pc.HMac(pc.SHA256Digest(), 64),
  )..init(pc.Pbkdf2Parameters(salt, iterations, keyLengthBytes));
  return kdf.process(password);
}

/// AES-256-GCM decrypt. [cipherWithTag] is ciphertext with the 16-byte GCM
/// tag appended, which is what PointyCastle's GCM mode produces.
Future<Uint8List> aesGcmDecrypt({
  required Uint8List key,
  required Uint8List iv,
  required Uint8List cipherWithTag,
}) async {
  final enc.Encrypter encrypter = enc.Encrypter(
    enc.AES(enc.Key(key), mode: enc.AESMode.gcm),
  );
  final List<int> plain = encrypter.decryptBytes(
    enc.Encrypted(cipherWithTag),
    iv: enc.IV(iv),
  );
  return Uint8List.fromList(plain);
}
