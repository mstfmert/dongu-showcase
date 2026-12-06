import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Password-protected backup file (.whbackup).
///
/// Format (JSON, UTF-8):
/// ```
/// { "format": "dongu-backup", "version": 1,
///   "kdf": {"alg": "pbkdf2-hmac-sha256", "iterations": N, "salt": b64},
///   "cipher": {"alg": "aes-256-gcm", "nonce": b64, "mac": b64},
///   "data": b64(ciphertext of gzip-free UTF-8 JSON payload) }
/// ```
/// Only the format header is readable; all health data is inside the
/// AES-GCM ciphertext. A wrong password fails the MAC check.
class BackupCodec {
  BackupCodec({this.iterations = defaultIterations, Random? random})
      : _random = random ?? Random.secure();

  static const format = 'dongu-backup';
  static const version = 1;
  /// PBKDF2-HMAC-SHA256 rounds for new backups (OWASP 2023). Backups made
  /// before this change used 210 000 and still open.
  static const defaultIterations = 600000;

  /// Iteration counts accepted from a file: the count is read from the
  /// file itself, so a tampered file must not make restore hang (too many)
  /// or make guessing cheap (too few).
  static const minAcceptedIterations = 100000;
  static const maxAcceptedIterations = 5000000;

  /// For new backups.
  static const minPasswordLength = 10;

  /// Backups made before the minimum was raised may have shorter
  /// passwords; restoring them asks for at least this many characters.
  static const legacyMinPasswordLength = 6;

  final int iterations;
  final Random _random;

  static final _aes = AesGcm.with256bits();

  Uint8List _randomBytes(int n) =>
      Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));

  Future<SecretKey> _deriveKey(String password, List<int> salt, int iterations) {
    final kdf = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    return kdf.deriveKeyFromPassword(password: password, nonce: salt);
  }

  Future<Uint8List> encode(Map<String, Object?> payload, String password) async {
    if (password.length < minPasswordLength) {
      throw ArgumentError('password too short');
    }
    final salt = _randomBytes(16);
    final nonce = _randomBytes(12);
    final key = await _deriveKey(password, salt, iterations);
    final clear = utf8.encode(jsonEncode({
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'payload': payload,
    }));
    final box = await _aes.encrypt(clear, secretKey: key, nonce: nonce);
    final file = {
      'format': format,
      'version': version,
      'kdf': {
        'alg': 'pbkdf2-hmac-sha256',
        'iterations': iterations,
        'salt': base64Encode(salt),
      },
      'cipher': {
        'alg': 'aes-256-gcm',
        'nonce': base64Encode(box.nonce),
        'mac': base64Encode(box.mac.bytes),
      },
      'data': base64Encode(box.cipherText),
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(file)));
  }

  /// Throws [BackupFormatException] for a file that is not a backup, and
  /// [WrongPasswordException] when the password is wrong (or the file was
  /// changed).
  Future<Map<String, Object?>> decode(List<int> bytes, String password) async {
    Map<String, Object?> file;
    try {
      file = (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
    } catch (_) {
      throw const BackupFormatException();
    }
    if (file['format'] != format) throw const BackupFormatException();
    if ((file['version'] as int? ?? 0) > version) {
      throw const BackupFormatException(newerVersion: true);
    }
    try {
      final kdf = (file['kdf'] as Map).cast<String, Object?>();
      final cipher = (file['cipher'] as Map).cast<String, Object?>();
      final rounds = kdf['iterations'];
      // A codec made with fewer rounds (tests only) accepts its own count.
      final floor = iterations < minAcceptedIterations ? iterations : minAcceptedIterations;
      if (kdf['alg'] != 'pbkdf2-hmac-sha256' ||
          rounds is! int ||
          rounds < floor ||
          rounds > maxAcceptedIterations) {
        throw const BackupFormatException();
      }
      final key = await _deriveKey(
        password,
        base64Decode(kdf['salt'] as String),
        rounds,
      );
      final box = SecretBox(
        base64Decode(file['data'] as String),
        nonce: base64Decode(cipher['nonce'] as String),
        mac: Mac(base64Decode(cipher['mac'] as String)),
      );
      final clear = await _aes.decrypt(box, secretKey: key);
      final inner = (jsonDecode(utf8.decode(clear)) as Map).cast<String, Object?>();
      return (inner['payload'] as Map).cast<String, Object?>();
    } on SecretBoxAuthenticationError {
      throw const WrongPasswordException();
    } on FormatException {
      throw const BackupFormatException();
    }
  }
}

class BackupFormatException implements Exception {
  const BackupFormatException({this.newerVersion = false});
  final bool newerVersion;
}

class WrongPasswordException implements Exception {
  const WrongPasswordException();
}
