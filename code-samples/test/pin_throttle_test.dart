// Security review #3: PIN guesses are limited.
import 'package:dongu/data/secure_store.dart';
import 'package:dongu/services/pin_throttle.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('5 free tries, then 30 s doubling up to 15 minutes', () {
    expect(PinThrottle.waitAfter(4), Duration.zero);
    expect(PinThrottle.waitAfter(5), const Duration(seconds: 30));
    expect(PinThrottle.waitAfter(6), const Duration(minutes: 1));
    expect(PinThrottle.waitAfter(7), const Duration(minutes: 2));
    expect(PinThrottle.waitAfter(9), const Duration(minutes: 8));
    expect(PinThrottle.waitAfter(10), const Duration(minutes: 15));
    expect(PinThrottle.waitAfter(1000), const Duration(minutes: 15));
  });

  test('the counter is raised before the check and survives a restart', () async {
    var now = DateTime(2026, 12, 6, 10);
    final store = MemorySecureStore();
    PinThrottle make() => PinThrottle(store, 'app', clock: () => now);

    for (var i = 0; i < 4; i++) {
      await make().beforeCheck();
      expect(await make().remaining(), Duration.zero);
    }
    // The 5th check: the wait is stored before the PIN is even compared,
    // so killing the app mid-check does not help.
    await make().beforeCheck();
    expect(await make().remaining(), const Duration(seconds: 30));

    now = now.add(const Duration(seconds: 31));
    expect(await make().remaining(), Duration.zero);
    await make().beforeCheck();
    expect(await make().remaining(), const Duration(minutes: 1));

    await make().succeeded();
    expect(await make().remaining(), Duration.zero);
    await make().beforeCheck();
    expect(await make().remaining(), Duration.zero, reason: 'back to free tries');
  });

  test('a clock moved back never means a longer wait than the maximum', () async {
    var now = DateTime(2026, 12, 6, 10);
    final store = MemorySecureStore();
    final t = PinThrottle(store, 'notes', clock: () => now);
    for (var i = 0; i < 12; i++) {
      await t.beforeCheck();
    }
    now = now.subtract(const Duration(days: 3));
    expect(await t.remaining(), const Duration(minutes: 15));
  });

  test('app and notes counters are separate', () async {
    final store = MemorySecureStore();
    for (var i = 0; i < 5; i++) {
      await PinThrottle(store, 'notes').beforeCheck();
    }
    expect(await PinThrottle(store, 'app').remaining(), Duration.zero);
    expect(await PinThrottle(store, 'notes').remaining(), greaterThan(Duration.zero));
  });

  test('formatWait', () {
    expect(formatWait(const Duration(seconds: 30)), '0:30');
    expect(formatWait(const Duration(milliseconds: 29001)), '0:30');
    expect(formatWait(const Duration(minutes: 15)), '15:00');
  });
}
