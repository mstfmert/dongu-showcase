import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../secure_store.dart';
import 'database.dart';

const _dbFileName = 'dongu.db';
const dbKeyName = 'db_key_v1';

/// Where the encrypted database lives (app-private storage, excluded from
/// cloud backup; see android/app/src/main/res/xml/backup_rules.xml).
Future<File> databaseFile() async {
  final dir = await getApplicationSupportDirectory();
  return File(p.join(dir.path, _dbFileName));
}

/// A new random 256-bit key as hex.
String generateDbKey([Random? random]) {
  final r = random ?? Random.secure();
  final bytes = List<int>.generate(32, (_) => r.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Set when a database file was found without its key and moved aside;
/// the app shows a one-time notice (restore from a backup) and clears it.
const dbMovedAsideKey = 'db_moved_aside_v1';

/// Opens the SQLCipher-encrypted database. The raw key is created on first
/// run and kept only in Android Keystore / iOS Keychain.
Future<AppDatabase> openEncryptedDatabase(SecureStore store, {File? file, DateTime? now}) async {
  var key = await store.read(dbKeyName);
  file ??= await databaseFile();
  if (key == null) {
    // No key: the old file cannot be opened. Never delete it (a keystore
    // glitch must not wipe someone's history): move it aside, start
    // fresh and tell the user how to restore a backup.
    if (await file.exists()) {
      final stamp = (now ?? DateTime.now()).toUtc().toIso8601String().replaceAll(RegExp(r'[^0-9]'), '');
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final f = File('${file.path}$suffix');
        if (await f.exists()) await f.rename('${file.path}.unreadable-$stamp$suffix');
      }
      await store.write(dbMovedAsideKey, stamp);
    }
    key = generateDbKey();
    await store.write(dbKeyName, key);
  }
  return AppDatabase(encryptedExecutor(file, key));
}

QueryExecutor encryptedExecutor(File file, String hexKey) {
  return NativeDatabase.createInBackground(
    file,
    setup: (db) {
      final cipher = db.select('PRAGMA cipher_version;');
      if (cipher.isEmpty) {
        throw StateError('SQLCipher is not available; refusing to store '
            'health data unencrypted.');
      }
      db.execute("PRAGMA key = \"x'$hexKey'\";");
      // Fails here if the key is wrong.
      db.select('SELECT count(*) FROM sqlite_master;');
    },
  );
}

/// Crypto-shredding: delete the database file and destroy its key.
Future<void> destroyDatabase(SecureStore store, {File? file}) async {
  file ??= await databaseFile();
  for (final f in [file, File('${file.path}-wal'), File('${file.path}-shm'),
      File('${file.path}-journal')]) {
    if (await f.exists()) await f.delete();
  }
  // Files moved aside after a lost key (see openEncryptedDatabase).
  final dir = file.parent;
  if (await dir.exists()) {
    final prefix = '${p.basename(file.path)}.unreadable-';
    await for (final e in dir.list(followLinks: false)) {
      if (e is File && p.basename(e.path).startsWith(prefix)) await e.delete();
    }
  }
  await store.delete(dbKeyName);
}
