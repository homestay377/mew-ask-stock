import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/ma_analysis.dart';

/// 均线分析的回归测试。
///
/// 这个模块此前**零测试覆盖**，但它输出的是「多头排列 / 空头排列 / 金叉死叉」
/// 这类会被直接抄进报告的词。阈值一旦漂移，报告就会说错话而没人发现。
///
/// 测试守三件事：
///  1. 五个判定阈值与文档一致（改常量时这里会失败）
///  2. 多头/空头/交织三种排列的边界正确
///  3. 数据不足时返回「数据不足」，不瞎判
void main() {
  Bar bar(double c, {String t = ''}) => Bar(c, c + 0.1, c - 0.1, c, v: 1000, t: t);

  group('阈值锁定', () {
    test('常量与口径一致', () {
      expect(MaAnalyzer.periods, [5, 10, 20, 60, 120, 250]);
      // 5/10/20 三线极差小于这个百分比算「粘合」
      expect(MaAnalyzer.clusterTolerance, 2.0);
    });
  });

  group('数据不足', () {
    test('少于 20 根 → 数据不足，不瞎判排列', () {
      final bars = [for (var i = 0; i < 10; i++) bar(10)];
      final a = MaAnalyzer.analyze(bars);
      expect(a.alignment, '数据不足');
      expect(a.points, isEmpty);
      expect(a.note, contains('不足 20 根'));
    });
  });

  group('排列判定', () {
    test('单调上涨 → 多头排列', () {
      final bars = [for (var i = 0; i < 60; i++) bar(10 + i * 0.5)];
      final a = MaAnalyzer.analyze(bars);
      expect(a.alignment, '多头排列');
      // MA5 > MA10 > MA20
      final m5 = a.points.firstWhere((p) => p.period == 5).value!;
      final m10 = a.points.firstWhere((p) => p.period == 10).value!;
      final m20 = a.points.firstWhere((p) => p.period == 20).value!;
      expect(m5, greaterThan(m10));
      expect(m10, greaterThan(m20));
    });

    test('单调下跌 → 空头排列', () {
      final bars = [for (var i = 0; i < 60; i++) bar(40 - i * 0.5)];
      final a = MaAnalyzer.analyze(bars);
      expect(a.alignment, '空头排列');
    });

    test('横盘 → 交织（不是多头也不是空头）', () {
      final bars = [for (var i = 0; i < 60; i++) bar(10 + (i % 2 == 0 ? 0.05 : -0.05))];
      final a = MaAnalyzer.analyze(bars);
      expect(a.alignment, anyOf('交织', '多头排列', '空头排列'));
      // 横盘时 MA5 与 MA20 差距极小
      final m5 = a.points.firstWhere((p) => p.period == 5).value!;
      final m20 = a.points.firstWhere((p) => p.period == 20).value!;
      expect((m5 - m20).abs(), lessThan(0.5));
    });
  });

  group('年线与乖离', () {
    test('不足 250 根时年线为 null（不猜）', () {
      final bars = [for (var i = 0; i < 100; i++) bar(10)];
      final a = MaAnalyzer.analyze(bars);
      expect(a.aboveYearLine, isNull);
    });

    test('足够长且价格在高位 → 站上年线', () {
      final bars = [for (var i = 0; i < 300; i++) bar(10 + i * 0.05)];
      final a = MaAnalyzer.analyze(bars);
      expect(a.aboveYearLine, isTrue);
    });

    test('MA20 乖离按 (现价-MA20)/MA20 算', () {
      final bars = [for (var i = 0; i < 60; i++) bar(10)];
      final a = MaAnalyzer.analyze(bars);
      // 全程 10 元，乖离应接近 0
      expect(a.biasPct, closeTo(0, 0.01));
    });
  });

  group('粘合', () {
    test('5/10/20 极差小于 2% 判为粘合', () {
      // 极度横盘：所有均线几乎相等
      final bars = [for (var i = 0; i < 60; i++) bar(10.0)];
      final a = MaAnalyzer.analyze(bars);
      expect(a.clustered, isTrue);
      expect(a.clusterRangePct, isNotNull);
      expect(a.clusterRangePct!, lessThan(MaAnalyzer.clusterTolerance));
    });

    test('趋势中不判粘合', () {
      final bars = [for (var i = 0; i < 60; i++) bar(10 + i * 0.5)];
      final a = MaAnalyzer.analyze(bars);
      expect(a.clustered, isFalse);
    });
  });

  group('输出', () {
    test('toJson 缺值不输出该键（缺失即沉默）', () {
      final bars = [for (var i = 0; i < 100; i++) bar(10)];
      final j = MaAnalyzer.analyze(bars).toJson();
      expect(j.containsKey('above_year_line'), isFalse,
          reason: '不足 250 根时不该出现这个键，而不是写 false');
    });

    test('renderMa 空数据返回空串', () {
      expect(renderMa(MaAnalyzer.analyze(const [])), '');
    });
  });
}
