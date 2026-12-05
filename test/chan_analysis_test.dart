import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chan_analysis.dart';
import 'package:mewhub/stock/chanlun.dart';

/// 缠论分析层的回归测试。
///
/// 这个模块此前**零测试覆盖**，而它输出的级别、演化、买卖点会被直接写进报告。
/// 阈值（divRatio 0.85 / nearRatio 1.5 / BoxLevel 的 9·21·60）一旦漂移，
/// 报告就会悄悄说错话。
///
/// 这里测的是**分析层自己的判定**，不测公式解释器（那是 chanlun.dart 的事）。
/// 所以用人工构造的 ChanResult 喂进去，避免依赖真实 K 线和公式。
void main() {
  /// 造一根 K 线。
  Bar bar(double c, {String t = ''}) => Bar(c, c + 0.2, c - 0.2, c, v: 1000, t: t);

  /// 造一个中枢。
  ChanBox box(int s, int e, double zg, double zd) => ChanBox(tag: '红', s: s, e: e, zg: zg, zd: zd, mid: (zg + zd) / 2);

  /// 造一个笔端点（penCount 数的是 pens，不是 bi）。
  PenPoint pen(int idx, double price, String type) => PenPoint(idx: idx, price: price, type: type);

  /// 把中枢 + 笔 + 端点 + K 线打包成 ChanResult。
  ChanResult result({required List<Bar> bars, List<ChanBox> boxes = const [], List<PenPoint> pens = const []}) =>
      ChanResult(
        pens: pens,
        boxes: boxes,
        bi: const [],
        stats: ChanStats(bars: bars.length, pens: pens.length, boxes: boxes.length, errors: 0),
        signals: const [],
        points: const [],
        data: <String, Float64List>{},
        errors: const [],
        bars: bars,
      );

  group('BoxLevel.fromSpan 阈值', () {
    test('9 / 21 / 60 是分界点，边界值归属要明确', () {
      // <9 → 笔级别
      expect(BoxLevel.fromSpan(0), BoxLevel.bi);
      expect(BoxLevel.fromSpan(8), BoxLevel.bi);
      // 9..20 → 线段级别
      expect(BoxLevel.fromSpan(9), BoxLevel.segment);
      expect(BoxLevel.fromSpan(20), BoxLevel.segment);
      // 21..59 → 本级别
      expect(BoxLevel.fromSpan(21), BoxLevel.daily);
      expect(BoxLevel.fromSpan(59), BoxLevel.daily);
      // >=60 → 更高级别
      expect(BoxLevel.fromSpan(60), BoxLevel.higher);
      expect(BoxLevel.fromSpan(200), BoxLevel.higher);
    });

    test('rank 单调递增，用于比较级别高低', () {
      expect(BoxLevel.bi.rank, lessThan(BoxLevel.segment.rank));
      expect(BoxLevel.segment.rank, lessThan(BoxLevel.daily.rank));
      expect(BoxLevel.daily.rank, lessThan(BoxLevel.higher.rank));
    });
  });

  group('中枢演化判定', () {
    test('第一个中枢是新生', () {
      final bars = [for (var i = 0; i < 30; i++) bar(10)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(bars: bars, boxes: [box(0, 10, 11, 9)]),
      );
      expect(r.boxes.first.evolution, BoxEvolution.fresh);
    });

    test('与前一中枢价格重叠 → 延伸', () {
      final bars = [for (var i = 0; i < 60; i++) bar(10)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(
          bars: bars,
          boxes: [
            box(0, 10, 11, 9), // 高 2
            box(20, 28, 11, 9), // 同区间、同高度
          ],
        ),
      );
      expect(r.boxes[1].evolution, BoxEvolution.extend);
    });

    test('区间明显变大 → 扩展', () {
      final bars = [for (var i = 0; i < 60; i++) bar(10)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(
          bars: bars,
          boxes: [
            box(0, 10, 11, 9), // 高 2
            box(20, 30, 14, 8), // 高 6 = 3 倍 > 1.2 倍
          ],
        ),
      );
      expect(r.boxes[1].evolution, BoxEvolution.expand);
    });

    test('完全不重叠 → 新生', () {
      final bars = [for (var i = 0; i < 80; i++) bar(10)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(
          bars: bars,
          boxes: [
            box(0, 10, 11, 9),
            box(40, 50, 21, 19), // 时间与价格都不重叠
          ],
        ),
      );
      expect(r.boxes[1].evolution, BoxEvolution.fresh);
    });
  });

  group('中枢内笔数与高度', () {
    test('penCount 只数 idx 落在 [s,e] 内的端点', () {
      final bars = [for (var i = 0; i < 60; i++) bar(10)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(
          bars: bars,
          boxes: [box(0, 20, 11, 9)],
          pens: [
            pen(0, 9, '底'),
            pen(5, 11, '顶'),
            pen(10, 9, '底'),
            pen(15, 11, '顶'),
            pen(30, 9, '底'), // 落在中枢跨度外，不该被数进去
          ],
        ),
      );
      expect(r.boxes.first.penCount, 4);
    });

    test('中枢高度 = ZG - ZD，可复算', () {
      final bars = [for (var i = 0; i < 40; i++) bar(10)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(bars: bars, boxes: [box(0, 20, 12.5, 8.5)]),
      );
      expect(r.boxes.first.height, closeTo(4.0, 1e-9));
    });
  });

  group('现价位置判定', () {
    test('价格在 ZG 之上 → 中枢上方', () {
      final bars = [
        for (var i = 0; i < 19; i++) bar(10),
        bar(15), // 现价 15 > ZG 11
      ];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(bars: bars, boxes: [box(0, 10, 11, 9)]),
      );
      expect(r.position, '中枢上方');
    });

    test('价格在 ZD 之下 → 中枢下方', () {
      final bars = [for (var i = 0; i < 19; i++) bar(10), bar(5)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(bars: bars, boxes: [box(0, 10, 11, 9)]),
      );
      expect(r.position, '中枢下方');
    });

    test('价格在区间内 → 中枢内', () {
      final bars = [for (var i = 0; i < 19; i++) bar(10), bar(10)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(bars: bars, boxes: [box(0, 10, 11, 9)]),
      );
      expect(r.position, '中枢内');
    });

    test('没有中枢 → 无中枢（不是「中枢内」）', () {
      final bars = [for (var i = 0; i < 20; i++) bar(10)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(bars: bars),
      );
      expect(r.position, '无中枢');
    });
  });

  group('空数据与边界', () {
    test('零根 K 线不崩，返回空结构', () {
      final r = ChanAnalyzer.analyze(
        bars: const [],
        chan: result(bars: const []),
      );
      expect(r.boxes, isEmpty);
      expect(r.points, isEmpty);
      expect(r.divergences, isEmpty);
      expect(r.structureType, '无中枢');
      expect(r.position, '无数据');
    });

    test('有中枢但没笔 → 不崩', () {
      final bars = [for (var i = 0; i < 20; i++) bar(10)];
      final r = ChanAnalyzer.analyze(
        bars: bars,
        chan: result(bars: bars, boxes: [box(0, 10, 11, 9)]),
      );
      expect(r.boxes, isNotEmpty);
      expect(r.points, isEmpty, reason: '没有笔就产不出买卖点');
    });
  });

  group('阈值锁定', () {
    test('背驰与买卖点的阈值是口径，不是随手写的', () {
      // 面积缩到前段 85% 以下才算力度衰竭
      expect(ChanAnalyzer.divRatio, 0.85);
      // 零面积守卫
      expect(ChanAnalyzer.epsArea, 1e-6);
      // 买卖点与中枢边界的接近容差（相对中枢高度）
      expect(ChanAnalyzer.nearRatio, 1.5);
    });
  });
}
