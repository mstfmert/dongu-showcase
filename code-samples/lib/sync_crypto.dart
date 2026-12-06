import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Keys and sealed packages of the sync protocol (docs/senkron-protokolu.md).
/// Everything is derived on the phone; only [SyncIdentity.accountId] and
/// [SyncIdentity.authSecret] ever reach the server.
abstract final class SyncCrypto {
  static const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const secretBytes = 20;
  static final _magic = ascii.encode('DGS1');

  /// 20 random bytes.
  static Uint8List newSecret([Random? random]) {
    final r = random ?? Random.secure();
    return Uint8List.fromList([for (var i = 0; i < secretBytes; i++) r.nextInt(256)]);
  }

  /// Crockford base32, grouped "ABCD-EFGH-…" (32 characters for 20 bytes).
  static String encode(Uint8List bytes) {
    final out = StringBuffer();
    var buffer = 0, bits = 0, n = 0;
    void put(int v) {
      if (n > 0 && n % 4 == 0) out.write('-');
      out.write(_alphabet[v]);
      n++;
    }

    for (final b in bytes) {
      buffer = ((buffer << 8) | b) & 0xFFFF;
      bits += 8;
      while (bits >= 5) {
        put((buffer >> (bits - 5)) & 31);
        bits -= 5;
      }
    }
    if (bits > 0) put((buffer << (5 - bits)) & 31);
    return out.toString();
  }

  /// Reads a key typed by a person: ignores spaces and dashes, any case,
  /// O→0, I/L→1. Null if it is not a valid 20-byte key.
  static Uint8List? decode(String text) {
    final clean = text
        .toUpperCase()
        .replaceAll(RegExp(r'[\s-]'), '')
        .replaceAll('O', '0')
        .replaceAll(RegExp('[IL]'), '1');
    if (clean.length != 32) return null;
    final out = <int>[];
    var buffer = 0, bits = 0;
    for (final ch in clean.split('')) {
      final v = _alphabet.indexOf(ch);
      if (v < 0) return null;
      buffer = ((buffer << 5) | v) & 0xFFFF;
      bits += 5;
      if (bits >= 8) {
        out.add((buffer >> (bits - 8)) & 0xFF);
        bits -= 8;
      }
    }
    return out.length == secretBytes ? Uint8List.fromList(out) : null;
  }

  static String b64url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

  static Future<List<int>> _hkdf(Uint8List ikm, String salt, String info, int length) async {
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: length).deriveKey(
      secretKey: SecretKey(ikm),
      nonce: utf8.encode(salt),
      info: utf8.encode(info),
    );
    return key.extractBytes();
  }

  static Future<SyncIdentity> account(Uint8List rk) async => SyncIdentity(
        accountId: b64url(await _hkdf(rk, 'dongu-sync-v1', 'account-id', 16)),
        authSecret: b64url(await _hkdf(rk, 'dongu-sync-v1', 'auth', 32)),
        key: await _hkdf(rk, 'dongu-sync-v1', 'vault-key', 32),
      );

  static Future<ShareIdentity> share(Uint8List sk) async => ShareIdentity(
        shareId: b64url(await _hkdf(sk, 'dongu-share-v1', 'share-id', 16)),
        readToken: b64url(await _hkdf(sk, 'dongu-share-v1', 'read', 32)),
        key: await _hkdf(sk, 'dongu-share-v1', 'share-key', 32),
      );

  /// "DGS1" + nonce + AES-256-GCM(gzip(json)) + tag; AAD "DGS1".
  static Future<Uint8List> seal(List<int> key, Object? json) async {
    final aes = AesGcm.with256bits();
    final box = await aes.encrypt(
      gzip.encode(utf8.encode(jsonEncode(json))),
      secretKey: SecretKey(key),
      aad: _magic,
    );
    return Uint8List.fromList([..._magic, ...box.nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  /// Opens a package; throws [SyncFormatException] if it is not ours or the
  /// key is wrong.
  static Future<Object?> open(List<int> key, Uint8List data) async {
    if (data.length < 32 || !_startsWithMagic(data)) throw const SyncFormatException();
    try {
      final box = SecretBox(
        data.sublist(16, data.length - 16),
        nonce: data.sublist(4, 16),
        mac: Mac(data.sublist(data.length - 16)),
      );
      final plain = await AesGcm.with256bits().decrypt(box, secretKey: SecretKey(key), aad: _magic);
      return jsonDecode(utf8.decode(gzip.decode(plain)));
    } catch (_) {
      throw const SyncFormatException();
    }
  }

  static bool _startsWithMagic(Uint8List d) {
    for (var i = 0; i < 4; i++) {
      if (d[i] != _magic[i]) return false;
    }
    return true;
  }
}

class SyncIdentity {
  const SyncIdentity({required this.accountId, required this.authSecret, required this.key});
  final String accountId;
  final String authSecret;
  final List<int> key;

  String get bearer => 'Bearer $accountId.$authSecret';
}

class ShareIdentity {
  const ShareIdentity({required this.shareId, required this.readToken, required this.key});
  final String shareId;
  final String readToken;
  final List<int> key;
}

class SyncFormatException implements Exception {
  const SyncFormatException();
}
