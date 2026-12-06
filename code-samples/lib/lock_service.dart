import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

import '../data/secure_store.dart';

const _pinHashKey = 'pin_hash_v1';
const _pinSaltKey = 'pin_salt_v1';
const _bioKey = 'lock_biometric_v1';
const _pinLenKey = 'pin_len_v1';
const _decoyHashKey = 'decoy_hash_v1';
const _decoySaltKey = 'decoy_salt_v1';
const _pinIterations = 30000;

/// PIN + optional biometric app lock. The PIN is never stored, only a
/// salted PBKDF2 hash in Keystore/Keychain.
class LockService {
  LockService(this.store, {this.auth});

  final SecureStore store;
  final LocalAuthentication? auth;

  static bool isValidPin(String pin) => RegExp(r'^\d{4,6}$').hasMatch(pin);

  Future<bool> isEnabled() async => (await store.read(_pinHashKey)) != null;

  Future<bool> biometricEnabled() async => (await store.read(_bioKey)) == '1';

  /// The real PIN's length (the decoy has the same), when known.
  Future<int?> pinLength() async => int.tryParse(await store.read(_pinLenKey) ?? '');

  Future<String> _hash(String pin, List<int> salt) async {
    final kdf = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: _pinIterations, bits: 256);
    final key = await kdf.deriveKeyFromPassword(password: pin, nonce: salt);
    return base64Encode(await key.extractBytes());
  }

  Future<void> setPin(String pin) async {
    if (!isValidPin(pin)) throw ArgumentError('PIN must be 4–6 digits');
    // The real PIN never equals the decoy PIN.
    if (await isDecoy(pin)) await disableDecoy();
    await _store(pin, _pinHashKey, _pinSaltKey);
    await store.write(_pinLenKey, '${pin.length}');
  }

  Future<void> _store(String pin, String hashKey, String saltKey) async {
    final r = Random.secure();
    final salt = List<int>.generate(16, (_) => r.nextInt(256));
    await store.write(saltKey, base64Encode(salt));
    await store.write(hashKey, await _hash(pin, salt));
  }

  Future<bool> verifyPin(String pin) async {
    final hash = await store.read(_pinHashKey);
    final salt = await store.read(_pinSaltKey);
    // No lock at all: nothing to verify.
    if (hash == null) return true;
    // A hash without its salt (a broken key store) never matches.
    if (salt == null) return false;
    return _matches(pin, hash, salt);
  }

  // ------------------------------------------------- decoy PIN (PRO)

  Future<bool> decoyEnabled() async => (await store.read(_decoyHashKey)) != null;

  /// Sets the decoy PIN. It must have the real PIN's length (so neither can
  /// be a prefix the lock screen accepts first) and differ from it. False
  /// otherwise, or when no lock is on.
  Future<bool> setDecoyPin(String pin) async {
    if (!isValidPin(pin)) throw ArgumentError('PIN must be 4–6 digits');
    if (!await isEnabled() || await verifyPin(pin)) return false;
    final len = int.tryParse(await store.read(_pinLenKey) ?? '');
    if (len != null && len != pin.length) return false;
    await _store(pin, _decoyHashKey, _decoySaltKey);
    return true;
  }

  /// True only for the decoy PIN (never when no decoy is set).
  Future<bool> isDecoy(String pin) async {
    final hash = await store.read(_decoyHashKey);
    final salt = await store.read(_decoySaltKey);
    if (hash == null || salt == null) return false;
    return _matches(pin, hash, salt);
  }

  Future<void> disableDecoy() async {
    await store.delete(_decoyHashKey);
    await store.delete(_decoySaltKey);
  }

  Future<bool> _matches(String pin, String hash, String salt) async {
    final candidate = await _hash(pin, base64Decode(salt));
    // Constant-time comparison.
    if (candidate.length != hash.length) return false;
    var diff = 0;
    for (var i = 0; i < hash.length; i++) {
      diff |= candidate.codeUnitAt(i) ^ hash.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<void> disable() async {
    await disableDecoy();
    await store.delete(_pinHashKey);
    await store.delete(_pinLenKey);
    await store.delete(_pinSaltKey);
    await store.delete(_bioKey);
  }

  Future<void> setBiometric(bool on) => on ? store.write(_bioKey, '1') : store.delete(_bioKey);

  Future<bool> biometricAvailable() async {
    final auth = this.auth;
    if (auth == null) return false;
    try {
      return await auth.isDeviceSupported() && await auth.canCheckBiometrics;
    } catch (_) {
      // PlatformException, a missing plugin, or a vendor quirk: no
      // biometrics, PIN still works.
      return false;
    }
  }

  Future<bool> authenticateBiometric(String reason) async {
    final auth = this.auth;
    if (auth == null) return false;
    try {
      return await auth.authenticate(localizedReason: reason, biometricOnly: true);
    } on PlatformException {
      return false;
    } on LocalAuthException {
      return false;
    } catch (_) {
      return false;
    }
  }
}

/// Android FLAG_SECURE: hides app content in the recent-apps screen and
/// blocks screenshots. No-op on other platforms.
class PrivacyChannel {
  static const _channel = MethodChannel('app.dongu/privacy');

  /// Development only: `--dart-define=ALLOW_SCREENSHOTS=true` lets design
  /// screenshots be taken on an emulator. Never set for store builds.
  static const allowScreenshots = bool.fromEnvironment('ALLOW_SCREENSHOTS');

  static Future<void> setSecure(bool secure) async {
    if (allowScreenshots) secure = false;
    try {
      await _channel.invokeMethod('setSecure', {'secure': secure});
    } on MissingPluginException {
      // iOS / tests: handled by the in-app privacy cover instead.
    }
  }
}
