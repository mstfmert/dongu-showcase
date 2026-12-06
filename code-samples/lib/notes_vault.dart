import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Encrypted private notes (PRO, Gizlilik+). On top of the encrypted
/// database, every note is sealed with AES-256-GCM under a key derived from
/// the notes' own PIN (PBKDF2-HMAC-SHA256). The PIN and the key are never
/// stored: only the salt and a sealed check value. A forgotten PIN cannot be
/// recovered; the notes can only be deleted.
class NotesVault {
  NotesVault({this.iterations = defaultIterations, Random? random})
      : _random = random ?? Random.secure();

  /// Rounds for new vaults. Each header stores its own count, so vaults
  /// made with the former 120 000 keep opening (and get the new count when
  /// the note PIN is changed).
  static const defaultIterations = 600000;
  static const _maxIterations = 5000000;
  static const _check = 'dongu-notes-v1';
  static final _aes = AesGcm.with256bits();

  final int iterations;
  final Random _random;

  Uint8List _bytes(int n) => Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));

  Future<SecretKey> _derive(String pin, List<int> salt, int iterations) => Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: iterations,
        bits: 256,
      ).deriveKeyFromPassword(password: pin, nonce: salt);

  /// A new vault for [pin]: the header to store, and the open key.
  Future<(String header, SecretKey key)> create(String pin) async {
    final salt = _bytes(16);
    final key = await _derive(pin, salt, iterations);
    final sealed = await seal(key, _check);
    final header = jsonEncode({
      'v': 1,
      'iterations': iterations,
      'salt': base64Encode(salt),
      'check': base64Encode(sealed),
    });
    return (header, key);
  }

  /// The key for [pin], or null when the PIN is wrong or the header broken.
  Future<SecretKey?> open(String header, String pin) async {
    try {
      final h = (jsonDecode(header) as Map).cast<String, Object?>();
      final rounds = h['iterations'] as int;
      if (rounds < 1 || rounds > _maxIterations) return null;
      final key = await _derive(pin, base64Decode(h['salt'] as String), rounds);
      final check = await unseal(key, base64Decode(h['check'] as String));
      return check == _check ? key : null;
    } catch (_) {
      return null;
    }
  }

  /// nonce (12) + ciphertext + MAC (16).
  Future<Uint8List> seal(SecretKey key, String text) async {
    final box = await _aes.encrypt(utf8.encode(text), secretKey: key, nonce: _bytes(12));
    return Uint8List.fromList(box.concatenation());
  }

  /// Throws when the key is wrong or the data was changed.
  Future<String> unseal(SecretKey key, List<int> sealed) async {
    final box = SecretBox.fromConcatenation(sealed, nonceLength: 12, macLength: 16);
    return utf8.decode(await _aes.decrypt(box, secretKey: key));
  }
}
