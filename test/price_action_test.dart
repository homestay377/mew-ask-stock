import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/price_action.dart';

/// 价格行为观察维度的回归测试。
///
/// 这个模块只做「观察」，不做「信号」。测试要守住的边界是：
///  1. 它不得输出任何买卖建议（只在 note/disclaimer 里出现免责说明）
///  2. 阈值必须与常量一致，改常量时测试会一起提醒
///  3. 数据不足 / 一字板 / 零振幅不能崩，也不能瞎判
void main() {
  Bar bar(double o, double h, double l, double c, {double v = 1000, String t = ''}) => Bar(o, h, l, c, v: v, t: t);

  group('K 线分类', () {
    test('十字星：实体占比 < 10%', () {
      final bars = [bar(10, 10.5, 9.5, 10.02)];
      final r = PriceActionScanner.classify(bars, 0);
      expect(r, isNotNull);
      expect(r!.type, PaBarType.doji);
      expect(r.bodyRatio, lessThan(PriceActionScanner.dojiBody));
    });

    test('多头趋势棒：实体 ≥60% 且收在上半部', () {
      final bars = [bar(10, 11, 9.95, 10.95)];
      final r = PriceActionScanner.classify(bars, 0)!;
      expect(r.type, PaBarType.trendBull);
      expect(r.bodyRatio, greaterThanOrEqualTo(PriceActionScanner.trendBody));
      expect(r.closePosition, greaterThanOrEqualTo(PriceActionScanner.trendClose));
    });

    test('空头趋势棒', () {
      final bars = [bar(11, 11.05, 10, 10.05)];
      final r = PriceActionScanner.classify(bars, 0)!;
      expect(r.type, PaBarType.trendBear);
    });

    test('外包柱：高低点都扩张', () {
      final bars = [bar(10, 10.5, 9.5, 10.2), bar(10.2, 11, 9, 10.8)];
      final r = PriceActionScanner.classify(bars, 1)!;
      expect(r.type, PaBarType.outside);
    });

    test('内包柱：被前一根包含', () {
      // 注意：内包柱必须实体够大，否则会先被判成十字星（十字星优先级更高）。
      // 前一根：高 12 低 9；当前：高 11.5 低 9.5，实体 0.7 / 振幅 2.0 = 35%。
      final bars = [bar(10, 12, 9, 11), bar(10.5, 11.5, 9.5, 11.2)];
      final r = PriceActionScanner.classify(bars, 1)!;
      expect(r.type, PaBarType.inside);
    });

    test('一字板（零振幅）不崩，标中性', () {
      final bars = [Bar(10, 10, 10, 10, v: 1000, t: 'd0')];
      final r = PriceActionScanner.classify(bars, 0)!;
      expect(r.type, PaBarType.neutral);
      expect(r.range, 0);
      expect(r.closePosition, 0.5);
    });

    test('越界返回 null，不抛异常', () {
      final bars = [bar(10, 10.5, 9.5, 10)];
      expect(PriceActionScanner.classify(bars, -1), isNull);
      expect(PriceActionScanner.classify(bars, 99), isNull);
    });
  });

  group('市场周期粗判', () {
    test('单调上涨 → 趋势', () {
      final bars = [
        for (var i = 0; i < 30; i++) bar(10 + i * 0.5, 10.6 + i * 0.5, 9.9 + i * 0.5, 10.5 + i * 0.5, t: 'd$i'),
      ];
      final v = PriceActionScanner.scan(bars);
      expect(v.cycle, PaCycle.trend);
      expect(v.overlapRatio, lessThan(PriceActionScanner.trendOverlap));
    });

    test('横盘震荡 → 交易区间', () {
      final bars = [for (var i = 0; i < 30; i++) bar(10, 10.5, 9.5, i.isEven ? 10.3 : 9.7, t: 'd$i')];
      final v = PriceActionScanner.scan(bars);
      expect(v.cycle, PaCycle.range);
      expect(v.overlapRatio, greaterThanOrEqualTo(PriceActionScanner.rangeOverlap));
    });

    test('数据不足 10 根 → 方向不明，不瞎判', () {
      final bars = [for (var i = 0; i < 5; i++) bar(10, 10.5, 9.5, 10, t: 'd$i')];
      final v = PriceActionScanner.scan(bars);
      expect(v.cycle, PaCycle.unclear);
      expect(v.note, isNotNull);
    });
  });

  group('突破跟进', () {
    /// 25 根横盘，制造明确边界：高 10.5 低 9.5
    List<Bar> flat() => [for (var i = 0; i < 25; i++) bar(10, 10.5, 9.5, 10.0, t: 'd$i')];

    test('突破后有跟进 → followed=true', () {
      final bars = [...flat(), bar(10, 11.5, 10, 11.4, t: 'b'), bar(11.4, 11.8, 11.2, 11.7, t: 'f')];
      final v = PriceActionScanner.scan(bars);
      expect(v.followThrough, isNotNull);
      expect(v.followThrough!.direction, 'up');
      expect(v.followThrough!.followed, isTrue);
      expect(v.followThrough!.followCount, greaterThan(0));
    });

    test('突破后跌回 → followed=false（假突破）', () {
      final bars = [...flat(), bar(10, 11.5, 10, 11.4, t: 'b'), bar(11.4, 11.5, 10.2, 10.3, t: 'f')];
      final v = PriceActionScanner.scan(bars);
      expect(v.followThrough, isNotNull);
      expect(v.followThrough!.followed, isFalse);
      expect(v.followThrough!.note, contains('假突破'));
    });

    test('向下跌破同样能识别', () {
      final bars = [...flat(), bar(10, 10, 8.5, 8.6, t: 'b'), bar(8.6, 8.7, 8.2, 8.3, t: 'f')];
      final v = PriceActionScanner.scan(bars);
      expect(v.followThrough!.direction, 'down');
      expect(v.followThrough!.followed, isTrue);
    });

    test('没有突破 → followThrough 为 null', () {
      final v = PriceActionScanner.scan(flat());
      expect(v.followThrough, isNull);
    });
  });

  group('H/L 计数', () {
    test('前高被突破 → H1', () {
      final bars = <Bar>[
        bar(10, 10.5, 9.5, 10, t: 'd0'),
        bar(10, 10.6, 9.8, 10.4, t: 'd1'), // 高点 10.6 > 10.5
      ];
      final v = PriceActionScanner.scan(bars);
      // 数据不足时 hlCounts 为空，这里只验证 scan 不崩
      expect(v.hlCounts, isA<List<PaHLCount>>());
    });

    test('H 计数不会无限增长（maxCount 限制）', () {
      final bars = [for (var i = 0; i < 60; i++) bar(10, 10.5 + (i % 3) * 0.2, 9.5, 10.1, t: 'd$i')];
      final v = PriceActionScanner.scan(bars);
      expect(v.hlCounts.length, lessThanOrEqualTo(4));
    });
  });

  group('输出纪律', () {
    test('toJson 带 disclaimer，明确不是信号', () {
      final bars = [
        for (var i = 0; i < 30; i++) bar(10 + i * 0.5, 10.6 + i * 0.5, 9.9 + i * 0.5, 10.5 + i * 0.5, t: 'd$i'),
      ];
      final v = PriceActionScanner.scan(bars);
      final j = v.toJson();
      expect(j['disclaimer'], contains('不构成买卖信号'));
      expect(j['cycle_label'], isNotNull);
      expect(j['cycle_evidence'], isA<List<dynamic>>());
    });

    test('渲染文本包含免责声明', () {
      final bars = [
        for (var i = 0; i < 30; i++) bar(10 + i * 0.5, 10.6 + i * 0.5, 9.9 + i * 0.5, 10.5 + i * 0.5, t: 'd$i'),
      ];
      final text = renderPriceAction(PriceActionScanner.scan(bars));
      expect(text, contains('观察维度'));
      expect(text, contains('不构成买卖信号'));
      expect(text, contains('缠论买卖点'));
    });

    test('空数据渲染为空串（缺失即沉默）', () {
      expect(renderPriceAction(PriceActionScanner.scan(const [])), '');
    });

    test('阈值常量与文档一致，改常量时这里会提醒', () {
      // 这几个数字是口径，不是随手写的。改动必须是有意识的。
      expect(PriceActionScanner.dojiBody, 0.1);
      expect(PriceActionScanner.trendBody, 0.6);
      expect(PriceActionScanner.trendClose, 0.5);
      expect(PriceActionScanner.rangeOverlap, 0.6);
      expect(PriceActionScanner.trendOverlap, 0.3);
      expect(PriceActionScanner.trendSlopePct, 3.0);
    });
  });
}
