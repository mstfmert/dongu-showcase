import 'dart:math' as math;

import 'day.dart';
import 'period.dart';

/// How much the prediction can be trusted. Shown as a label next to every
/// prediction; never hidden.
enum Confidence {
  /// Fewer than 3 usable cycles.
  lowData,
  high,
  medium,

  /// Cycle lengths vary a lot (SD > 7 days): only a range is shown, never a
  /// single "most likely" day.
  irregular,
}

/// Why a past cycle was left out of the calculation, so the UI can say
/// "this cycle was not counted" and let the user fix it.
enum ExclusionReason { tooShort, tooLong, outlier, pregnancy }

class CycleSample {
  const CycleSample({
    required this.start,
    required this.length,
    this.excluded,
  });

  final Day start;
  final int length;
  final ExclusionReason? excluded;

  bool get used => excluded == null;
}

class PeriodPrediction {
  const PeriodPrediction({
    required this.range,
    required this.mostLikely,
    required this.confidence,
    required this.cycleLength,
    required this.halfWidth,
    required this.periodLength,
  });

  /// Inclusive range the next period is expected to start in.
  final DayRange range;

  /// Null in irregular mode: only the range may be shown.
  final Day? mostLikely;
  final Confidence confidence;

  /// The (weighted mean) cycle length used, in days.
  final double cycleLength;
  final int halfWidth;

  /// Expected period length in days, for drawing predicted period days.
  final int periodLength;

  /// The centre of the range, used for projecting later cycles even when
  /// [mostLikely] is hidden.
  Day get centre => range.start.addDays(halfWidth);
}

class FertilePrediction {
  const FertilePrediction({
    required this.window,
    required this.ovulation,
    required this.uncertaintyDays,
    required this.confidence,
  });

  /// Fertile window, always a band (ovulation −5 … +1). In very short
  /// cycles it is cut so it starts after the last period (then shorter,
  /// never a single day).
  final DayRange window;

  /// The period prediction's confidence, lowered to irregular when the
  /// window had to be cut short.
  final Confidence confidence;

  /// Estimated ovulation day. Not shown as a single certain day; used to
  /// place the band.
  final Day ovulation;

  /// ± days of uncertainty shown next to the band.
  final int uncertaintyDays;
}

class PredictionInput {
  const PredictionInput({
    required this.periods,
    required this.today,
    this.excludedRanges = const [],
    this.pauseUntilPeriodAfter,
    this.defaultCycleLength = 28,
    this.defaultPeriodLength = 5,
    this.lutealLength = 14,
  });

  final List<Period> periods;
  final Day today;

  /// Ranges (pregnancies, from LMP to end): cycles starting inside them
  /// are not counted.
  final List<DayRange> excludedRanges;

  /// After a birth or pregnancy end, predictions pause until a period that
  /// starts after this day is logged.
  final Day? pauseUntilPeriodAfter;

  final int defaultCycleLength;
  final int defaultPeriodLength;

  /// 14 by default; user may set 12–16 if known.
  final int lutealLength;
}

class PredictionResult {
  const PredictionResult({
    required this.samples,
    this.next,
    this.fertile,
    this.paused = false,
    this.daysLate = 0,
  });

  /// All cycles considered, including excluded ones (newest last).
  final List<CycleSample> samples;

  /// Null when there is no period data at all, or predictions are paused.
  final PeriodPrediction? next;
  final FertilePrediction? fertile;
  final bool paused;

  /// Days past the end of the predicted range (0 when not late).
  final int daysLate;

  int get usedCycleCount => samples.where((s) => s.used).length;

  /// Projects predicted period start ranges [count] cycles ahead (for the
  /// calendar). The first item is [next].
  List<DayRange> projectStarts(int count) {
    final n = next;
    if (n == null) return const [];
    final out = <DayRange>[];
    for (var k = 0; k < count; k++) {
      final shift = (n.cycleLength * k).round();
      out.add(DayRange(n.range.start.addDays(shift), n.range.end.addDays(shift)));
    }
    return out;
  }

  /// The fertile window to show on the home screen: the current cycle's
  /// window, or, once that has passed, the same window projected onto the
  /// next cycles (as the calendar does). Null if there is none.
  FertilePrediction? upcomingFertile(Day today) {
    final f = fertile;
    final n = next;
    if (f == null) return null;
    if (n == null || !f.window.end.isBefore(today)) return f;
    for (var k = 1; k <= 3; k++) {
      final shift = (n.cycleLength * k).round();
      final w = DayRange(f.window.start.addDays(shift), f.window.end.addDays(shift));
      if (!w.end.isBefore(today)) {
        return FertilePrediction(
          window: w,
          ovulation: f.ovulation.addDays(shift),
          uncertaintyDays: f.uncertaintyDays,
          confidence: f.confidence,
        );
      }
    }
    return f;
  }
}

/// Deterministic, explainable period and fertile-window prediction.
///
/// Rules (docs/research/16 §4):
/// - Cycle length: weighted mean of the last ≤6 usable cycles, taken only
///   from the cycles the MAD rule checked (newer weigh more).
/// - Outliers: shorter than 15 or longer than 60 days, or further than
///   max(2×MAD, 3) days from the median, are left out (and reported).
///   If every cycle is longer than 60 days, the median of those is used
///   with a wide range and the irregular label.
/// - Range: ± max(2, round(SD)) days.
/// - Confidence: <3 cycles → low data; SD ≤3 high; ≤7 medium; >7 irregular
///   (only the range is shown).
/// - Fertile window: ovulation = next start − luteal length; window is
///   ovulation −5 … +1, always shown as a band, never starting before the
///   end of the last period.
class PredictionEngine {
  const PredictionEngine._();

  static const maxCycles = 6;
  static const minCycleDays = 15;
  static const maxCycleDays = 60;
  static const minHalfWidth = 2;
  static const lowDataHalfWidth = 3;
  static const noDataHalfWidth = 4;

  /// At least ± this many days when only cycles over 60 days are known.
  static const longCycleHalfWidth = 7;
  static const highSdMax = 3.0;
  static const mediumSdMax = 7.0;
  static const minOutlierDistance = 3.0;

  /// Range half-width = max(2, round(k × SD)). The research doc proposed
  /// k = 1; the synthetic test showed that covers only ~67% of actual
  /// starts, below the 80% target; k = 1.5 gave 73%, k = 2 gives 81%
  /// (see docs/adr/0002). Re-calibrate on real data before launch.
  static const rangeSdMultiplier = 2.0;

  static PredictionResult predict(PredictionInput input) {
    final periods = PeriodEditor.normalizeForPrediction(
      input.periods,
      input.today,
      typicalLength: input.defaultPeriodLength,
    );
    if (periods.isEmpty) return const PredictionResult(samples: []);

    // Paused after a birth / pregnancy end until a new period is logged.
    final pause = input.pauseUntilPeriodAfter;
    if (pause != null && !periods.any((p) => p.start.isAfter(pause))) {
      return const PredictionResult(samples: [], paused: true);
    }

    final samples = _samples(periods, input.excludedRanges);
    final (used, window) = _applyOutlierRules(samples);
    // The newest ≤6 of the cycles the outlier rule looked at, minus the
    // outliers: the mean never reaches back to an older cycle that was not
    // checked.
    final checked = [
      for (final i in window)
        if (used[i].used) used[i],
    ];
    final recent = checked.length > maxCycles
        ? checked.sublist(checked.length - maxCycles)
        : checked;

    // Every cycle is longer than 60 days: a 28-day default would call the
    // period late every month. Use what the person's own cycles say, with a
    // wide range and the irregular label (only the range is shown).
    final tooLong = [
      for (final s in used)
        if (s.excluded == ExclusionReason.tooLong) s.length.toDouble(),
    ];
    final longOnly = recent.isEmpty && tooLong.isNotEmpty;

    double cycleLength;
    double sd;
    if (longOnly) {
      final lastLong =
          tooLong.length > maxCycles ? tooLong.sublist(tooLong.length - maxCycles) : tooLong;
      cycleLength = _median(lastLong);
      sd = _sd(lastLong);
    } else if (recent.isEmpty) {
      cycleLength = input.defaultCycleLength.toDouble();
      sd = 0;
    } else {
      cycleLength = _weightedMean(recent.map((s) => s.length).toList());
      sd = _sd(recent.map((s) => s.length.toDouble()).toList());
    }

    Confidence confidence;
    int halfWidth;
    if (longOnly) {
      confidence = Confidence.irregular;
      halfWidth = math.max(longCycleHalfWidth, (sd * rangeSdMultiplier).round());
    } else if (recent.length < 3) {
      // Still check variability: two very different cycles are irregular.
      if (recent.length >= 2 && sd > mediumSdMax) {
        confidence = Confidence.irregular;
        halfWidth = math.max(minHalfWidth, (sd * rangeSdMultiplier).round());
      } else {
        confidence = Confidence.lowData;
        halfWidth = recent.isEmpty
            ? noDataHalfWidth
            : math.max(lowDataHalfWidth, (sd * rangeSdMultiplier).round());
      }
    } else if (sd <= highSdMax) {
      confidence = Confidence.high;
      halfWidth = math.max(minHalfWidth, (sd * rangeSdMultiplier).round());
    } else if (sd <= mediumSdMax) {
      confidence = Confidence.medium;
      halfWidth = math.max(minHalfWidth, (sd * rangeSdMultiplier).round());
    } else {
      confidence = Confidence.irregular;
      halfWidth = math.max(minHalfWidth, (sd * rangeSdMultiplier).round());
    }

    // A very irregular history can give a range so wide it would start
    // before (or right after) the last period. Keep the earliest possible
    // start at least ~15 days after it.
    halfWidth = math.max(
        minHalfWidth, math.min(halfWidth, cycleLength.round() - minCycleDays));

    final lastStart = periods.last.start;
    final centre = lastStart.addDays(cycleLength.round());
    final range = DayRange(
      centre.subtractDays(halfWidth),
      centre.addDays(halfWidth),
    );

    final periodLength = _periodLength(periods, input.defaultPeriodLength);

    final next = PeriodPrediction(
      range: range,
      mostLikely: confidence == Confidence.irregular ? null : centre,
      confidence: confidence,
      cycleLength: cycleLength,
      halfWidth: halfWidth,
      periodLength: periodLength,
    );

    var ovulation = centre.subtractDays(input.lutealLength);
    var band = DayRange(ovulation.subtractDays(5), ovulation.addDays(1));
    var fertileConfidence = confidence;
    // Very short cycles would put the window before (or inside) the last
    // period. It starts after that period instead; the estimate is
    // shakier, so the confidence drops and only the band is meaningful.
    final last = periods.last;
    final lastEnd = last.end ?? last.start.addDays(periodLength - 1);
    final earliest = Day.max(last.start, lastEnd.addDays(1));
    if (band.start.isBefore(earliest)) {
      ovulation = Day.max(ovulation, earliest);
      band = DayRange(earliest, Day.max(band.end, ovulation.addDays(1)));
      fertileConfidence = Confidence.irregular;
    }
    final fertile = FertilePrediction(
      window: band,
      ovulation: ovulation,
      uncertaintyDays: halfWidth,
      confidence: fertileConfidence,
    );

    final lastIsOpen = periods.last.isOpen;
    final daysLate = lastIsOpen ? 0 : math.max(0, input.today.difference(range.end));

    return PredictionResult(
      samples: used,
      next: next,
      fertile: fertile,
      daysLate: daysLate,
    );
  }

  static List<CycleSample> _samples(
      List<Period> periods, List<DayRange> excluded) {
    final out = <CycleSample>[];
    for (var i = 1; i < periods.length; i++) {
      final a = periods[i - 1].start;
      final b = periods[i].start;
      final len = b.difference(a);
      // Only cycles that start within a pregnancy's range: the normal cycle
      // just before it ends inside the range but is still counted.
      final inPregnancy = excluded.any((r) => r.contains(a));
      out.add(CycleSample(
        start: a,
        length: len,
        excluded: inPregnancy ? ExclusionReason.pregnancy : null,
      ));
    }
    return out;
  }

  /// Applies the hard limits and the MAD rule. Also returns the indexes of
  /// the window the MAD rule covers (the last [maxCycles] + 2 cycles within
  /// the hard limits), the only cycles the mean may be taken from.
  static (List<CycleSample>, List<int>) _applyOutlierRules(List<CycleSample> samples) {
    // Hard limits first.
    final step1 = samples.map((s) {
      if (!s.used) return s;
      if (s.length < minCycleDays) {
        return CycleSample(start: s.start, length: s.length, excluded: ExclusionReason.tooShort);
      }
      if (s.length > maxCycleDays) {
        return CycleSample(start: s.start, length: s.length, excluded: ExclusionReason.tooLong);
      }
      return s;
    }).toList();

    // MAD rule on the most recent window (needs ≥4 cycles to be meaningful).
    final usedIdx = <int>[
      for (var i = 0; i < step1.length; i++)
        if (step1[i].used) i,
    ];
    final window = usedIdx.length > maxCycles + 2
        ? usedIdx.sublist(usedIdx.length - (maxCycles + 2))
        : usedIdx;
    if (window.length < 4) return (step1, window);

    final lengths = window.map((i) => step1[i].length.toDouble()).toList();
    final med = _median(lengths);
    final mad = _median(lengths.map((x) => (x - med).abs()).toList());
    final limit = math.max(2 * mad, minOutlierDistance);
    final out = [...step1];
    for (final i in window) {
      if ((out[i].length - med).abs() > limit) {
        out[i] = CycleSample(
            start: out[i].start, length: out[i].length, excluded: ExclusionReason.outlier);
      }
    }
    return (out, window);
  }

  static int _periodLength(List<Period> periods, int fallback) {
    final closed = periods
        .where((p) => !p.isOpen)
        .map((p) => p.lengthDays!)
        .where((l) => l >= 1 && l <= 12)
        .toList();
    if (closed.isEmpty) return fallback;
    final recent = closed.length > maxCycles
        ? closed.sublist(closed.length - maxCycles)
        : closed;
    return (recent.reduce((a, b) => a + b) / recent.length).round();
  }

  static double _weightedMean(List<int> xs) {
    var sum = 0.0;
    var wsum = 0.0;
    for (var i = 0; i < xs.length; i++) {
      final w = (i + 1).toDouble();
      sum += xs[i] * w;
      wsum += w;
    }
    return sum / wsum;
  }

  static double _sd(List<double> xs) {
    if (xs.length < 2) return 0;
    final mean = xs.reduce((a, b) => a + b) / xs.length;
    final v = xs.map((x) => (x - mean) * (x - mean)).reduce((a, b) => a + b) /
        (xs.length - 1);
    return math.sqrt(v);
  }

  static double _median(List<double> xs) {
    final s = [...xs]..sort();
    final m = s.length ~/ 2;
    return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
  }
}
