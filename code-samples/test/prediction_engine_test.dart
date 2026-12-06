import 'dart:math' as math;

import 'package:dongu/domain/day.dart';
import 'package:dongu/domain/period.dart';
import 'package:dongu/domain/prediction_engine.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds closed 5-day periods from a first start and a list of cycle
/// lengths.
List<Period> periodsFrom(Day first, List<int> lengths, {int periodDays = 5}) {
  final out = <Period>[];
  var start = first;
  for (var i = 0; i <= lengths.length; i++) {
    out.add(Period(id: i + 1, start: start, end: start.addDays(periodDays - 1)));
    if (i < lengths.length) start = start.addDays(lengths[i]);
  }
  return out;
}

PredictionResult run(List<Period> ps, {Day? today, List<DayRange> excl = const [], Day? pause}) =>
    PredictionEngine.predict(PredictionInput(
      periods: ps,
      today: today ?? ps.last.start.addDays(3),
      excludedRanges: excl,
      pauseUntilPeriodAfter: pause,
    ));

void main() {
  final first = Day.ymd(2026, 1, 1);

  test('no data → no prediction', () {
    final r = PredictionEngine.predict(
        PredictionInput(periods: const [], today: first));
    expect(r.next, isNull);
  });

  test('one period → default 28 days, low-data label, range not a single day', () {
    final r = run([Period(id: 1, start: first, end: first.addDays(4))]);
    expect(r.next!.confidence, Confidence.lowData);
    expect(r.next!.mostLikely, first.addDays(28));
    expect(r.next!.range.length, greaterThan(1));
  });

  test('regular cycles → high confidence, ±2 days', () {
    final r = run(periodsFrom(first, [28, 28, 29, 28, 27, 28]));
    expect(r.next!.confidence, Confidence.high);
    expect(r.next!.halfWidth, 2);
    expect(r.next!.mostLikely, isNotNull);
  });

  test('newer cycles weigh more', () {
    final r = run(periodsFrom(first, [26, 26, 26, 30, 30, 30]));
    expect(r.next!.cycleLength, greaterThan(28));
  });

  test('uses at most the last 6 cycles', () {
    final r = run(periodsFrom(first, [40, 40, 40, 28, 28, 28, 28, 28, 28]));
    expect(r.next!.cycleLength, closeTo(28, 0.01));
  });

  test('outliers (< 15, > 60, or far from median) are excluded and reported', () {
    final r = run(periodsFrom(first, [28, 29, 10, 28, 75, 27, 28, 45, 28]));
    final reasons = r.samples.map((s) => s.excluded).toList();
    expect(reasons, contains(ExclusionReason.tooShort));
    expect(reasons, contains(ExclusionReason.tooLong));
    expect(reasons, contains(ExclusionReason.outlier));
    expect(r.next!.cycleLength, closeTo(28, 1));
  });

  test('medium variability → medium confidence', () {
    final r = run(periodsFrom(first, [24, 30, 26, 33, 25, 31]));
    expect(r.next!.confidence, Confidence.medium);
  });

  test('irregular (SD > 7) → no single day is ever shown', () {
    final r = run(periodsFrom(first, [21, 45, 30, 55, 24, 40]));
    expect(r.next!.confidence, Confidence.irregular);
    expect(r.next!.mostLikely, isNull);
    expect(r.next!.range.length, greaterThan(1));
  });

  test('fertile window is a band: ovulation −5 … +1, 7 days', () {
    final r = run(periodsFrom(first, [28, 28, 28, 28]));
    final f = r.fertile!;
    expect(f.window.length, 7);
    expect(f.ovulation, r.next!.mostLikely!.subtractDays(14));
    expect(f.window.start, f.ovulation.subtractDays(5));
    expect(f.window.end, f.ovulation.addDays(1));
  });

  test('home shows the next fertile window once the current one has passed', () {
    final ps = periodsFrom(first, [28, 28, 28, 28]);
    final r = run(ps, today: ps.last.start.addDays(3));
    expect(r.upcomingFertile(ps.last.start.addDays(3))!.window, r.fertile!.window);

    final later = r.fertile!.window.end.addDays(1);
    final r2 = run(ps, today: later);
    final up = r2.upcomingFertile(later)!;
    final shift = r2.next!.cycleLength.round();
    expect(up.window.start, r2.fertile!.window.start.addDays(shift));
    expect(up.ovulation, r2.fertile!.ovulation.addDays(shift));
    expect(up.window.length, 7);
    expect(up.window.end.isBefore(later), isFalse);
  });

  test('custom luteal length moves ovulation', () {
    final ps = periodsFrom(first, [28, 28, 28]);
    final r = PredictionEngine.predict(PredictionInput(
        periods: ps, today: ps.last.start, lutealLength: 12));
    expect(r.fertile!.ovulation, r.next!.centre.subtractDays(12));
  });

  test('cycles overlapping a pregnancy are not counted', () {
    final ps = periodsFrom(first, [28, 28, 28, 300, 28, 28]);
    final preg = DayRange(first.addDays(84), first.addDays(84 + 280));
    final r = run(ps, excl: [preg]);
    expect(r.samples.any((s) => s.excluded == ExclusionReason.pregnancy), isTrue);
    expect(r.next!.cycleLength, closeTo(28, 0.01));
  });

  test('predictions pause after birth until a new period is logged', () {
    final ps = periodsFrom(first, [28, 28]);
    final r = run(ps, pause: ps.last.start.addDays(200), today: ps.last.start.addDays(250));
    expect(r.paused, isTrue);
    expect(r.next, isNull);
  });

  test('days late is counted after the predicted range ends', () {
    final ps = periodsFrom(first, [28, 28, 28, 28]);
    final r = run(ps, today: ps.last.start.addDays(28 + 2 + 5));
    expect(r.daysLate, 5);
  });

  test('a forgotten open period is closed for prediction', () {
    final ps = [
      ...periodsFrom(first, [28, 28]),
      Period(id: 99, start: first.addDays(84)),
    ];
    final r = run(ps, today: first.addDays(84 + 20));
    expect(r.next, isNotNull);
  });

  group('synthetic accuracy report (1,000 cycles)', () {
    test('MAE and range coverage', () {
      final rnd = math.Random(42);
      var absErr = 0.0;
      var covered = 0;
      var n = 0;
      // 100 synthetic users × 10 predictions each = 1,000 predicted cycles.
      for (var u = 0; u < 100; u++) {
        final mean = 25 + rnd.nextInt(9); // 25–33
        final sd = 1.0 + rnd.nextDouble() * 3; // regular-ish users
        int sample() {
          // Box–Muller normal.
          final g = math.sqrt(-2 * math.log(1 - rnd.nextDouble())) *
              math.cos(2 * math.pi * rnd.nextDouble());
          return (mean + g * sd).round().clamp(18, 50);
        }

        final lengths = List.generate(16, (_) => sample());
        for (var k = 6; k < 16; k++) {
          final ps = periodsFrom(first, lengths.sublist(0, k));
          final r = run(ps);
          final actual = ps.last.start.addDays(lengths[k]);
          final p = r.next!;
          absErr += actual.difference(p.centre).abs();
          if (p.range.contains(actual)) covered++;
          n++;
        }
      }
      final mae = absErr / n;
      final coverage = covered / n;
      // ignore: avoid_print
      print('Synthetic report: n=$n, MAE=${mae.toStringAsFixed(2)} days, '
          'range coverage=${(coverage * 100).toStringAsFixed(1)}%');
      expect(n, 1000);
      expect(mae, lessThan(3.0));
      expect(coverage, greaterThanOrEqualTo(0.80));
    });
  });
}
