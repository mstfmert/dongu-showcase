import 'dart:convert';

import 'package:dongu/data/backup/backup_codec.dart';
import 'package:dongu/data/db/database.dart';
import 'package:dongu/data/health_repository.dart';
import 'package:dongu/domain/app_mode.dart';
import 'package:dongu/domain/day.dart';
import 'package:dongu/domain/day_log.dart';
import 'package:dongu/domain/period.dart';
import 'package:dongu/domain/pregnancy.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  // Fewer iterations keep the test fast; the format stores the count.
  final codec = BackupCodec(iterations: 1000);

  test('round trip with the right password', () async {
    final bytes = await codec.encode({'a': 1, 'b': 'ç'}, 'parola-1234');
    expect(await codec.decode(bytes, 'parola-1234'), {'a': 1, 'b': 'ç'});
  });

  test('health data is not readable in the file', () async {
    final bytes = await codec.encode({'note': 'GIZLI-NOT'}, 'parola-1234');
    expect(utf8.decode(bytes), isNot(contains('GIZLI-NOT')));
  });

  test('wrong password and tampering are detected', () async {
    final bytes = await codec.encode({'a': 1}, 'parola-1234');
    await expectLater(codec.decode(bytes, 'yanlis999'), throwsA(isA<WrongPasswordException>()));
    final j = jsonDecode(utf8.decode(bytes)) as Map;
    final data = base64Decode(j['data'] as String)..[0] ^= 1;
    j['data'] = base64Encode(data);
    await expectLater(codec.decode(utf8.encode(jsonEncode(j)), 'parola-1234'),
        throwsA(isA<WrongPasswordException>()));
  });

  test('not a backup file', () async {
    await expectLater(codec.decode(utf8.encode('hello'), 'x'),
        throwsA(isA<BackupFormatException>()));
  });

  test('short password refused', () async {
    expect(() => codec.encode({}, '123'), throwsArgumentError);
    // Security review #4: new backups need 10 characters.
    expect(() => codec.encode({}, '123456789'), throwsArgumentError);
  });

  group('key derivation (security review #4)', () {
    test('new backups use 600 000 PBKDF2-HMAC-SHA256 rounds', () {
      expect(BackupCodec.defaultIterations, 600000);
      expect(BackupCodec().iterations, 600000);
      expect(BackupCodec.minPasswordLength, 10);
    });

    Future<List<int>> withRounds(int rounds) async {
      final j = jsonDecode(utf8.decode(await codec.encode({'a': 1}, 'parola-1234'))) as Map;
      (j['kdf'] as Map)['iterations'] = rounds;
      return utf8.encode(jsonEncode(j));
    }

    test('a count outside 100 000 – 5 000 000 in the file is refused before deriving', () async {
      final strict = BackupCodec();
      for (final rounds in [1000, 99999, 5000001, 2000000000]) {
        await expectLater(strict.decode(await withRounds(rounds), 'parola-1234'),
            throwsA(isA<BackupFormatException>()), reason: '$rounds');
      }
      final j = jsonDecode(utf8.decode(await withRounds(1000))) as Map;
      (j['kdf'] as Map)['iterations'] = '600000';
      await expectLater(strict.decode(utf8.encode(jsonEncode(j)), 'parola-1234'),
          throwsA(isA<BackupFormatException>()));
    });

    test('older backups (210 000 rounds) still open with the default codec', () async {
      final old = await BackupCodec(iterations: 210000).encode({'eski': true}, 'eski-parola');
      expect(await BackupCodec().decode(old, 'eski-parola'), {'eski': true});
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  test('phone A → phone B: full restore keeps every record', () async {
    final today = Day.ymd(2026, 12, 5);
    final a = HealthRepository(AppDatabase(NativeDatabase.memory()));
    await a.applyPeriods(
        PeriodEditor.addDays([], {
          for (var i = 0; i < 5; i++) Day.ymd(2026, 9, 1 + i),
          for (var i = 0; i < 5; i++) Day.ymd(2026, 9, 29 + i),
        }, today),
        EditAction.pastPeriodsAdded);
    await a.saveDayLog(DayLog(day: today, symptoms: {'cramps'}, note: 'not', bbtCenti: 3652));
    await a.changeMode(AppMode.pregnant,
        reason: TransitionReason.userChoice,
        pregnancy: Pregnancy(id: 0, method: DatingMethod.ivf, refDate: today, embryoDay: 5, multiple: true),
        action: EditAction.pregnancyStarted);

    final file = await codec.encode(await a.exportAll(), 'parola-1234');

    final b = HealthRepository(AppDatabase(NativeDatabase.memory()));
    await b.importAll(await codec.decode(file, 'parola-1234'));

    expect(await b.getPeriods(), await a.getPeriods());
    expect((await b.getDayLog(today))!.note, 'not');
    expect((await b.getDayLog(today))!.bbtCenti, 3652);
    expect(await b.getMode(), AppMode.pregnant);
    final p = (await b.getPregnancies()).single;
    expect(p.multiple, isTrue);
    expect(p.method, DatingMethod.ivf);
    await a.db.close();
    await b.db.close();
  });
}
