import 'dart:convert';
import 'dart:io';

import 'package:dongu/data/db/connection.dart';
import 'package:dongu/data/db/database.dart';
import 'package:dongu/data/health_repository.dart';
import 'package:dongu/domain/day.dart';
import 'package:dongu/domain/day_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('dongu_enc'));
  tearDown(() async => dir.delete(recursive: true));

  test('database file is encrypted with SQLCipher and needs the right key', () async {
    final file = File('${dir.path}/t.db');
    final key = generateDbKey();
    final db = AppDatabase(encryptedExecutor(file, key));
    await HealthRepository(db)
        .saveDayLog(DayLog(day: Day.ymd(2026, 12, 5), note: 'GIZLI-NOT-123'));
    await db.close();

    final bytes = await file.readAsBytes();
    expect(latin1.decode(bytes, allowInvalid: true), isNot(contains('SQLite format 3')));
    expect(latin1.decode(bytes, allowInvalid: true), isNot(contains('GIZLI-NOT-123')));

    // Right key reads it back.
    final again = AppDatabase(encryptedExecutor(file, key));
    expect((await HealthRepository(again).getDayLog(Day.ymd(2026, 12, 5)))!.note,
        'GIZLI-NOT-123');
    await again.close();

    // Wrong key fails.
    final wrong = AppDatabase(encryptedExecutor(file, generateDbKey()));
    await expectLater(HealthRepository(wrong).getDayLogs(), throwsA(anything));
    await wrong.close();
  });
}
