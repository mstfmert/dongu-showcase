import 'dart:convert';

import 'package:dongu/services/notes_vault.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final vault = NotesVault(iterations: 1000);

  test('the right PIN opens and reads; the header holds no PIN or text', () async {
    final (header, key) = await vault.create('4826');
    expect(header, isNot(contains('4826')));
    final sealed = await vault.seal(key, 'gizli not ğüşıöç');
    expect(utf8.decode(sealed, allowMalformed: true), isNot(contains('gizli')));
    final again = await vault.open(header, '4826');
    expect(again, isNotNull);
    expect(await vault.unseal(again!, sealed), 'gizli not ğüşıöç');
  });

  test('a wrong PIN or a broken header opens nothing', () async {
    final (header, _) = await vault.create('4826');
    expect(await vault.open(header, '4827'), isNull);
    expect(await vault.open('{broken', '4826'), isNull);
    expect(await vault.open('', '4826'), isNull);
  });

  test('changed data or another key is refused', () async {
    final (_, key) = await vault.create('1111');
    final (_, other) = await vault.create('2222');
    final sealed = await vault.seal(key, 'metin');
    await expectLater(vault.unseal(other, sealed), throwsA(anything));
    final tampered = [...sealed]..[14] ^= 1;
    await expectLater(vault.unseal(key, tampered), throwsA(anything));
  });

  test('new vaults use 600 000 rounds; older 120 000-round headers still open', () async {
    // Security review #4.
    expect(NotesVault.defaultIterations, 600000);
    final (header, key) = await NotesVault(iterations: 120000).create('4826');
    expect(jsonDecode(header)['iterations'], 120000);
    final sealed = await vault.seal(key, 'eski not');
    final opened = await NotesVault().open(header, '4826');
    expect(opened, isNotNull);
    expect(await vault.unseal(opened!, sealed), 'eski not');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a header asking for absurd rounds opens nothing', () async {
    final (header, _) = await vault.create('4826');
    final h = jsonDecode(header) as Map..['iterations'] = 2000000000;
    expect(await vault.open(jsonEncode(h), '4826'), isNull);
  });

  test('the same text seals differently every time', () async {
    final (_, key) = await vault.create('1111');
    expect(await vault.seal(key, 'a'), isNot(equals(await vault.seal(key, 'a'))));
  });
}
