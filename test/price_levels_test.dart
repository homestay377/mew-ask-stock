import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chan_analysis.dart';
import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/chart_patterns.dart';
import 'package:mewhub/stock/ma_analysis.dart';
import 'package:mewhub/stock/price_levels.dart';

/// 支撑/压力清单的回归测试。
///
/// 这个模块的**唯一价值**是「每个价位都能回图核对」，所以测试重点：
///  1. 每个价位都带 basis，且 basis 里含可核对的数字
///  2. 多来源重合能正确合并，并标出「强」
///  3. 现价上下的分档正确（压力/支撑/关键位）
///  4. 缺失时不强凑价位
void main() {
  Bar bar(double o, double h, double l, double c, {double v = 1000, String t = ''}) =>
      Bar(o, h, l, c, v: v, t: t);

  /// 造一段横盘 + 现价，让各来源都在可控范围内。
  List<Bar> bars({double px = 68.0, int n = 80, String date = '2026-12-05'}) => [
    for (var i = 0; i < n - 1; i++)
      bar(px - 0.2, px + 0.5, px - 0.5, px, t: '2026-11-${(i % 28 + 1).toString().padLeft(2, '0')}'),
    bar(px - 0.1, px + 0.2, px - 0.3, px, t: date),
  ];

  ChanBox box(int s, int e, double zg, double zd) =>
      ChanBox(tag: '红', s: s, e: e, zg: zg, zd: zd, mid: (zg + zd) / 2);

  group('阈值锁定', () {
    test('常量与口径一致', () {
      // 现价 ±0.5% 内算关键位
      expect(PriceLevelBuilder.pivotBandPct, 0.5);
      // 相差 0.6% 内合并
      expect(PriceLevelBuilder.mergeTolerancePct, 0.6);
      // 前高前低回看 60 根
      expect(PriceLevelBuilder.swingLookback, 60);
      // 成交密集区分 24 桶
      expect(PriceLevelBuilder.volumeBuckets, 24);
    });
  });

  group('数据不足', () {
    test('没有 K 线 → 空清单 + 说明原因', () {
      final s = PriceLevelBuilder.build(bars: const []);
      expect(s.isEmpty, isTrue);
      expect(s.notes.any((n) => n.contains('没有 K 线')), isTrue);
    });

    test('没有中枢时说明「缺一类重要依据」', () {
      final s = PriceLevelBuilder.build(bars: bars());
      expect(s.notes.any((n) => n.contains('没有中枢')), isTrue);
    });
  });

  group('分档：压力/支撑/关键位', () {
    test('中枢 ZG 在现价上方 → 压力；ZD 在下方 → 支撑', () {
      final b = bars(px: 68.0);
      final analysis = ChanAnalyzer.analyze(
        bars: b,
        chan: _chan(b, [box(0, 20, 71.74, 62.24)]),
      );
      final s = PriceLevelBuilder.build(bars: b, analysis: analysis);
      expect(s.resistances.any((r) => (r.price - 71.74).abs() < 0.5), isTrue);
      expect(s.supports.any((x) => (x.price - 62.24).abs() < 0.5), isTrue);
    });

    test('离现价 ±0.5% 内的价位归为关键位', () {
      final b = bars(px: 68.0);
      // 造一个正好在 68.1（+0.15%）的中枢边界
      final analysis = ChanAnalyzer.analyze(
        bars: b,
        chan: _chan(b, [box(0, 20, 68.1, 60.0)]),
      );
      final s = PriceLevelBuilder.build(bars: b, analysis: analysis);
      expect(s.pivots.any((p) => (p.price - 68.1).abs() < 0.2), isTrue,
          reason: '68.1 相对 68.0 只差 0.15%，应算关键位');
    });

    test('压力由近到远（升序），支撑由近到远（降序）', () {
      final b = bars(px: 68.0);
      final analysis = ChanAnalyzer.analyze(
        bars: b,
        chan: _chan(b, [box(0, 20, 75.0, 60.0)]),
      );
      final s = PriceLevelBuilder.build(bars: b, analysis: analysis);
      for (var i = 0; i + 1 < s.resistances.length; i++) {
        expect(s.resistances[i].price, lessThanOrEqualTo(s.resistances[i + 1].price));
      }
      for (var i = 0; i + 1 < s.supports.length; i++) {
        expect(s.supports[i].price, greaterThanOrEqualTo(s.supports[i + 1].price));
      }
    });
  });

  group('多来源合并', () {
    test('中枢 ZG 与 MA 值接近时合并为一条，标「强」', () {
      final b = bars(px: 68.0);
      final analysis = ChanAnalyzer.analyze(
        bars: b,
        chan: _chan(b, [box(0, 20, 71.74, 62.24)]),
      );
      // 手工造一个 MA，让 MA60 = 71.8（与 ZG 71.74 只差 0.08%）
      final ma = MaAnalysis(
        points: [
          MaPoint(period: 60, value: 71.8, priceVsPct: 5.6, slopePct: 0.1),
        ],
        alignment: '交织',
        crosses: const [],
        clustered: false,
        clusterRangePct: null,
        aboveYearLine: null,
        biasPct: null,
      );
      final s = PriceLevelBuilder.build(bars: b, analysis: analysis, ma: ma);
      final near = s.resistances.where((r) => (r.price - 71.77).abs() < 0.3).toList();
      expect(near, isNotEmpty, reason: '71.74 与 71.8 应该合并');
      expect(near.first.isStrong, isTrue, reason: '中枢+均线 = 2 个独立来源');
      expect(near.first.sourceCount, greaterThanOrEqualTo(2));
    });

    test('相距超过 0.6% 的不合并', () {
      final b = bars(px: 68.0);
      final analysis = ChanAnalyzer.analyze(
        bars: b,
        chan: _chan(b, [box(0, 20, 71.74, 62.24)]),
      );
      // 73.0 相对现价 68.0 = +7.35%，在「8% 以内」的过滤范围内；
      // 与中枢 ZG 71.74 相差 1.7%，超过 0.6% 的合并阈值 → 应该各占一条。
      final ma = MaAnalysis(
        points: [
          MaPoint(period: 60, value: 73.0, priceVsPct: 7.35, slopePct: 0.1),
        ],
        alignment: '交织',
        crosses: const [],
        clustered: false,
        clusterRangePct: null,
        aboveYearLine: null,
        biasPct: null,
      );
      final s = PriceLevelBuilder.build(bars: b, analysis: analysis, ma: ma);
      final at71 = s.resistances.where((r) => (r.price - 71.74).abs() < 0.3).toList();
      final at73 = s.resistances.where((r) => (r.price - 73.0).abs() < 0.3).toList();
      expect(at71, isNotEmpty, reason: '中枢 ZG 应单独成条');
      expect(at73, isNotEmpty, reason: 'MA60 与 ZG 差 1.7%，不该被合并掉');
      expect(at71.first.isStrong, isFalse, reason: '只来自中枢一个来源');
    });
  });

  group('每个价位都可核对', () {
    test('所有价位都有非空 basis，且含数字', () {
      final b = bars(px: 68.0);
      final analysis = ChanAnalyzer.analyze(
        bars: b,
        chan: _chan(b, [box(0, 20, 71.74, 62.24)]),
      );
      final s = PriceLevelBuilder.build(bars: b, analysis: analysis);
      final all = [...s.resistances, ...s.supports, ...s.pivots];
      expect(all, isNotEmpty);
      for (final lv in all) {
        expect(lv.basis.trim(), isNotEmpty, reason: '价位 ${lv.price} 没有依据');
        expect(RegExp(r'\d').hasMatch(lv.basis), isTrue,
            reason: '依据里必须有数字才能回图核对：${lv.basis}');
      }
    });

    test('中枢价位的依据含 ZG/ZD 与日期范围', () {
      final b = bars(px: 68.0);
      final analysis = ChanAnalyzer.analyze(
        bars: b,
        chan: _chan(b, [box(0, 20, 71.74, 62.24)]),
      );
      final s = PriceLevelBuilder.build(bars: b, analysis: analysis);
      final chanLevel = s.resistances.firstWhere(
        (r) => r.parts.any((p) => p.source == LevelSource.chanBox),
      );
      expect(chanLevel.basis, anyOf(contains('ZG'), contains('ZD')));
      expect(chanLevel.basis, contains('~'), reason: '应含日期范围');
    });
  });

  group('形态与前高前低', () {
    test('形态颈线进入清单', () {
      final b = bars(px: 68.0);
      final pat = ChartPattern(
        name: '双底',
        bias: PatternBias.bull,
        state: '形成中',
        startIdx: 10,
        endIdx: 30,
        startDate: '2026-11-01',
        endDate: '2026-11-20',
        neckline: 70.0,
        keyLow: 62.0,
        keyHigh: 70.0,
        target: 78.0,
        basis: '两低 62.0 / 62.5',
      );
      final s = PriceLevelBuilder.build(bars: b, patterns: [pat]);
      expect(s.resistances.any((r) => (r.price - 70.0).abs() < 0.5), isTrue);
    });

    test('已失效的形态不进清单', () {
      final b = bars(px: 68.0);
      final pat = ChartPattern(
        name: '双底',
        bias: PatternBias.bull,
        state: '已失效',
        startIdx: 10,
        endIdx: 30,
        startDate: '2026-11-01',
        endDate: '2026-11-20',
        neckline: 70.0,
        keyLow: 62.0,
        keyHigh: 70.0,
        target: 78.0,
        basis: 'x',
      );
      final s = PriceLevelBuilder.build(bars: b, patterns: [pat]);
      expect(s.resistances.any((r) => (r.price - 70.0).abs() < 0.5), isFalse);
    });
  });

  group('输出纪律', () {
    test('toJson 带 disclaimer，说明强度不等于转向概率', () {
      final b = bars(px: 68.0);
      final s = PriceLevelBuilder.build(bars: b);
      final j = s.toJson();
      expect(j['disclaimer'], contains('不代表价格一定在此转向'));
      expect(j['last_price'], isNotNull);
    });

    test('空清单渲染为空串（缺失即沉默）', () {
      final s = PriceLevelBuilder.build(bars: const []);
      expect(renderPriceLevels(s), '');
    });

    test('渲染文本每行带依据', () {
      final b = bars(px: 68.0);
      final analysis = ChanAnalyzer.analyze(
        bars: b,
        chan: _chan(b, [box(0, 20, 71.74, 62.24)]),
      );
      final text = renderPriceLevels(PriceLevelBuilder.build(bars: b, analysis: analysis));
      expect(text, contains('【支撑压力清单】'));
      expect(text, contains('压力'));
      expect(text, contains('支撑'));
      expect(text, contains('不代表价格一定在此转向'));
    });
  });
}

/// 把中枢塞进一个最小可用的 ChanResult。
ChanResult _chan(List<Bar> bars, List<ChanBox> boxes) => ChanResult(
  pens: const [],
  boxes: boxes,
  bi: const [],
  stats: ChanStats(bars: bars.length, pens: 0, boxes: boxes.length, errors: 0),
  signals: const [],
  points: const [],
  data: <String, Float64List>{},
  errors: const [],
  bars: bars,
);
