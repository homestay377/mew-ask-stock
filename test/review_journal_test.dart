import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/review_journal.dart';
import 'package:mewhub/stock/review_verify.dart';

/// 复盘闭环的回归测试。
///
/// 守四条纪律：
///  1. 自相矛盾的记录进不了账本（看多却把失效位写在上方，怎么走都算对）
///  2. 同一根内目标与失效位都碰到，按失效算——不给自己刷胜率
///  3. 观察窗口没走完不下结论
///  4. 命中率分母只含「成立 + 失效」，到期未达不算失败
void main() {
  ReviewEntry entry({
    ReviewDirection direction = ReviewDirection.bull,
    double close = 100,
    double? inv,
    double? target,
    List<double> support = const [],
    List<double> resistance = const [],
    int horizon = 5,
    String basis = '日线中枢上沿突破，量能温和放大',
  }) => ReviewEntry(
    symbol: 'sz000001',
    direction: direction,
    observDate: '2026-12-01',
    observClose: close,
    basis: basis,
    support: support,
    resistance: resistance,
    invalidation: inv,
    target: target,
    horizon: horizon,
  );

  /// 造一根 K 线：开=收=给定收盘，避免影线与实体纠缠。
  Bar bar(String t, double h, double l, [double? c]) => Bar(0, h, l, c ?? l, t: t);

  group('记录自检', () {
    test('看多但失效位在观察价上方 → 拒收', () {
      expect(entry(inv: 105).validate(), isNotEmpty);
    });

    test('看多且失效位在下方 → 通过', () {
      expect(entry(inv: 95).validate(), isEmpty);
    });

    test('看空但失效位在下方 → 拒收', () {
      expect(entry(direction: ReviewDirection.bear, inv: 95).validate(), isNotEmpty);
    });

    test('目标位方向反了 → 拒收', () {
      expect(entry(target: 98).validate(), isNotEmpty);
    });

    test('没写依据 → 拒收', () {
      expect(entry(inv: 95, basis: '  ').validate(), isNotEmpty);
    });

    test('观察窗口越界 → 拒收', () {
      expect(entry(inv: 95, horizon: 0).validate(), isNotEmpty);
      expect(entry(inv: 95, horizon: 90).validate(), isNotEmpty);
    });
  });

  group('回验判定', () {
    test('先触及目标位 → 成立，并记下用了几根', () {
      final bars = [bar('2026-12-01', 101, 99, 100), bar('2026-12-02', 103, 99, 102), bar('2026-12-03', 106, 102, 105)];
      final r = verifyEntry(entry(inv: 96, target: 105), bars);
      expect(r.outcome, ReviewOutcome.hit);
      expect(r.barsToHit, 2);
      expect(r.hitDate, '2026-12-03');
      expect(r.hitPrice, 105);
    });

    test('先跌破失效位 → 失效，且不会因为后面涨回来而改判', () {
      final bars = [bar('2026-12-01', 101, 99, 100), bar('2026-12-02', 100, 95, 96), bar('2026-12-03', 110, 99, 108)];
      final r = verifyEntry(entry(inv: 96, target: 105), bars);
      expect(r.outcome, ReviewOutcome.miss);
      expect(r.failDate, '2026-12-02');
    });

    test('同一根内目标与失效位都碰到 → 按失效算', () {
      final bars = [bar('2026-12-01', 101, 99, 100), bar('2026-12-02', 106, 95, 100)];
      final r = verifyEntry(entry(inv: 96, target: 105), bars);
      expect(r.outcome, ReviewOutcome.miss);
      expect(r.note, contains('保守'));
    });

    test('窗口没走完且未触及关键位 → 待验，不判输赢', () {
      final bars = [bar('2026-12-01', 101, 99, 100), bar('2026-12-02', 102, 99, 101)];
      final r = verifyEntry(entry(inv: 96, target: 110, horizon: 5), bars);
      expect(r.outcome, ReviewOutcome.pending);
      expect(r.barsSeen, 1);
    });

    test('观察日之后没有 K 线 → 待验', () {
      final r = verifyEntry(entry(inv: 96), [bar('2026-12-01', 101, 99, 100)]);
      expect(r.outcome, ReviewOutcome.pending);
      expect(r.barsSeen, 0);
    });

    test('无目标位时，到期涨 1% 以上算成立', () {
      final bars = [
        bar('2026-12-01', 101, 99, 100),
        bar('2026-12-02', 102, 100, 102),
        bar('2026-12-03', 103, 101, 102.5),
      ];
      final r = verifyEntry(entry(inv: 90, horizon: 2), bars);
      expect(r.outcome, ReviewOutcome.hit);
    });

    test('无目标位时，到期磨在 1% 死区内 → 到期未达', () {
      final bars = [bar('2026-12-01', 101, 99, 100), bar('2026-12-02', 100.5, 99.6, 100.2)];
      final r = verifyEntry(entry(inv: 90, horizon: 1), bars);
      expect(r.outcome, ReviewOutcome.expired);
    });

    test('看空：跌到目标位算成立', () {
      final bars = [bar('2026-12-01', 101, 99, 100), bar('2026-12-02', 100, 94, 95)];
      final r = verifyEntry(entry(direction: ReviewDirection.bear, inv: 104, target: 95), bars);
      expect(r.outcome, ReviewOutcome.hit);
      expect(r.mfe, greaterThan(0));
      expect(r.mae, lessThanOrEqualTo(0));
    });

    test('观望：收盘始终在区间内 → 成立', () {
      final bars = [bar('2026-12-01', 101, 99, 100), bar('2026-12-02', 104, 96, 103), bar('2026-12-03', 103, 97, 97)];
      final r = verifyEntry(
        entry(direction: ReviewDirection.neutral, support: [95], resistance: [105], horizon: 2),
        bars,
      );
      expect(r.outcome, ReviewOutcome.hit);
    });

    test('观望：收盘贴破区间 → 失效', () {
      final bars = [bar('2026-12-01', 101, 99, 100), bar('2026-12-02', 106, 100, 106)];
      final r = verifyEntry(
        entry(direction: ReviewDirection.neutral, support: [95], resistance: [105], horizon: 2),
        bars,
      );
      expect(r.outcome, ReviewOutcome.miss);
      expect(r.failDate, '2026-12-02');
    });

    test('观望但没给区间 → 明确说无法回验，而不是猜一个', () {
      final bars = [bar('2026-12-01', 101, 99, 100), bar('2026-12-02', 103, 99, 102)];
      final r = verifyEntry(entry(direction: ReviewDirection.neutral, horizon: 1), bars);
      expect(r.outcome, ReviewOutcome.expired);
      expect(r.note, contains('无法回验'));
    });
  });

  group('统计口径', () {
    VerifyResult fake(ReviewOutcome o, {int? bars, double mfe = 3, double mae = -2}) =>
        VerifyResult(entry: entry(inv: 95), outcome: o, mfe: mfe, mae: mae, barsSeen: 5, barsToHit: bars);

    test('命中率分母只含成立与失效', () {
      final s = ReviewStats.of([
        fake(ReviewOutcome.hit, bars: 2),
        fake(ReviewOutcome.hit, bars: 4),
        fake(ReviewOutcome.miss),
        fake(ReviewOutcome.miss),
        fake(ReviewOutcome.expired),
        fake(ReviewOutcome.pending),
      ]);
      expect(s.total, 6);
      expect(s.decided, 4);
      expect(s.hitRate, 50);
      expect(s.avgBarsToHit, 3);
    });

    test('空账本的命中率是 0 而不是 NaN', () {
      final s = ReviewStats.of(const []);
      expect(s.total, 0);
      expect(s.hitRate, 0);
    });

    test('命中率低时，校准话要明确让人放软', () {
      final s = ReviewStats.of([fake(ReviewOutcome.miss), fake(ReviewOutcome.hit), fake(ReviewOutcome.miss)]);
      expect(calibrate(s), contains('先别给方向'));
    });
  });

  group('账本落盘', () {
    test('同一条写两次只留一行，且能读回来', () async {
      final dir = await Directory.systemTemp.createTemp('mewhub_review_test');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final journal = ReviewJournal(dir);
      final e = entry(inv: 95, target: 108);
      expect(await journal.append(e), isTrue);
      expect(await journal.append(e), isFalse);
      final back = await journal.all();
      expect(back.length, 1);
      expect(back.first.symbol, 'sz000001');
      expect(back.first.observClose, 100);
      expect(back.first.validate(), isEmpty);
    });

    test('不同方向的同一天记录可以共存', () async {
      final dir = await Directory.systemTemp.createTemp('mewhub_review_test2');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final journal = ReviewJournal(dir);
      expect(await journal.append(entry(inv: 95)), isTrue);
      expect(await journal.append(entry(direction: ReviewDirection.bear, inv: 105)), isTrue);
      expect((await journal.all()).length, 2);
    });
  });
}
