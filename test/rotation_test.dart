import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/life_line.dart';
import 'package:mewhub/stock/rotation.dart';

/// 主线轮动的回归测试。
///
/// 这个模块只做「跨日相对位置比较」，不做判定。测试要守住三件事：
///  1. 五种状态各自能被正确触发，且**普涨不会被误判成主线**
///  2. 数据不足时如实说不足，不用单日数据假装有趋势
///  3. 掉出榜单不被解释为资金撤离
void main() {
  /// 造一条归档记录。
  ///
  /// ★ `amount` 必须给：`LifeStats.expandStreak` 比的是**成交额绝对值**（amountYi），
  ///   不是占比（sharePct）。只给 share 的话 expandStreak 永远返回 0，
  ///   「连续放量」就永远不会触发——这个坑我踩过一次。
  LifeRecord rec(
    String date, {
    double? mkt,
    required List<({String name, double? share, int? limitUp, double? amount})> sectors,
  }) => LifeRecord(
    date: date,
    marketAmountYi: mkt,
    sectors: [
      for (final s in sectors) LifeSector(name: s.name, sharePct: s.share, limitUp: s.limitUp, amountYi: s.amount),
    ],
  );

  group('数据不足', () {
    test('零条归档 → insufficient，且说明原因', () {
      final r = RotationAnalyzer.analyze(const []);
      expect(r.state, RotationState.insufficient);
      expect(r.coveredDays, 0);
      expect(r.unknown.any((u) => u.contains('还没有任何归档')), isTrue);
      expect(r.today, isNull);
      expect(r.prevDay, isNull);
    });

    test('只有 1 天 → insufficient，不用单日假装有趋势', () {
      final r = RotationAnalyzer.analyze([
        rec('2026-12-01', mkt: 10000, sectors: [(name: '甲', share: 10, limitUp: 1, amount: 10 * 100)]),
      ]);
      expect(r.state, RotationState.insufficient);
      expect(r.coveredDays, 1);
      expect(r.unknown.any((u) => u.contains('只有 1 天')), isTrue);
    });
  });

  group('全市场普涨不应归因单一主线', () {
    test('成交额环比 +20% 且多板块同涨 → broadMarket', () {
      final r = RotationAnalyzer.analyze([
        rec(
          '2026-12-01',
          mkt: 10000,
          sectors: [
            (name: '甲', share: 10, limitUp: 3, amount: 10 * 100),
            (name: '乙', share: 9, limitUp: 2, amount: 9 * 100),
            (name: '丙', share: 8, limitUp: 1, amount: 8 * 100),
            (name: '丁', share: 7, limitUp: 0, amount: 7 * 100),
          ],
        ),
        rec(
          '2026-12-02',
          mkt: 12000,
          sectors: [
            (name: '甲', share: 11, limitUp: 5, amount: 11 * 100),
            (name: '乙', share: 10, limitUp: 4, amount: 10 * 100),
            (name: '丙', share: 9, limitUp: 3, amount: 9 * 100),
            (name: '丁', share: 8, limitUp: 2, amount: 8 * 100),
          ],
        ),
      ]);
      expect(r.state, RotationState.broadMarket);
      expect(r.against.any((a) => a.contains('普涨')), isTrue, reason: '必须明确说明这不是某条主线独占资金');
    });
  });

  group('切换与观察', () {
    test('新方向连续放量 + 旧方向走弱 → switching', () {
      final r = RotationAnalyzer.analyze([
        rec(
          '2026-12-01',
          mkt: 10000,
          sectors: [
            (name: '甲', share: 10, limitUp: 2, amount: 10 * 100),
            (name: '乙', share: 12, limitUp: 5, amount: 12 * 100),
          ],
        ),
        rec(
          '2026-12-02',
          mkt: 10200,
          sectors: [
            (name: '甲', share: 12, limitUp: 4, amount: 12 * 100),
            (name: '乙', share: 10, limitUp: 3, amount: 10 * 100),
          ],
        ),
        rec(
          '2026-12-03',
          mkt: 10400,
          sectors: [
            (name: '甲', share: 15, limitUp: 7, amount: 15 * 100),
            (name: '乙', share: 8, limitUp: 1, amount: 8 * 100),
          ],
        ),
      ]);
      expect(r.state, RotationState.switching);
      expect(r.stronger.any((s) => s.name == '甲'), isTrue);
      expect(r.weaker.any((s) => s.name == '乙'), isTrue);
      expect(r.supports.any((s) => s.contains('连续')), isTrue);
    });

    test('只有新方向变强、没有旧方向走弱 → watching（不冒充切换）', () {
      final r = RotationAnalyzer.analyze([
        rec(
          '2026-12-01',
          mkt: 10000,
          sectors: [
            (name: '甲', share: 10, limitUp: 2, amount: 10 * 100),
            (name: '乙', share: 11, limitUp: 3, amount: 11 * 100),
          ],
        ),
        rec(
          '2026-12-02',
          mkt: 10100,
          sectors: [
            (name: '甲', share: 12, limitUp: 4, amount: 12 * 100),
            (name: '乙', share: 11, limitUp: 3, amount: 11 * 100),
          ],
        ),
        rec(
          '2026-12-03',
          mkt: 10200,
          sectors: [
            (name: '甲', share: 15, limitUp: 6, amount: 15 * 100),
            (name: '乙', share: 11, limitUp: 3, amount: 11 * 100),
          ],
        ),
      ]);
      expect(r.state, RotationState.watching);
      expect(r.against.any((a) => a.contains('暂不能说是「切换」')), isTrue);
    });

    test('头部板块不动 → continuing', () {
      final r = RotationAnalyzer.analyze([
        rec(
          '2026-12-01',
          mkt: 10000,
          sectors: [
            (name: '甲', share: 15, limitUp: 3, amount: 15 * 100),
            (name: '乙', share: 12, limitUp: 2, amount: 12 * 100),
          ],
        ),
        rec(
          '2026-12-02',
          mkt: 10050,
          sectors: [
            (name: '甲', share: 15.2, limitUp: 3, amount: 15.2 * 100),
            (name: '乙', share: 12.1, limitUp: 2, amount: 12.1 * 100),
          ],
        ),
      ]);
      expect(r.state, RotationState.continuing);
      expect(r.supports.any((s) => s.contains('在榜')), isTrue);
    });
  });

  group('边界与纪律', () {
    test('掉出榜单不被解释为资金撤离', () {
      final r = RotationAnalyzer.analyze([
        rec(
          '2026-12-01',
          mkt: 10000,
          sectors: [
            (name: '甲', share: 15, limitUp: 3, amount: 15 * 100),
            (name: '乙', share: 5, limitUp: 1, amount: 5 * 100),
          ],
        ),
        rec('2026-12-02', mkt: 10000, sectors: [(name: '甲', share: 15, limitUp: 3, amount: 15 * 100)]),
      ]);
      expect(r.dropped.any((s) => s.name == '乙'), isTrue);
      expect(r.unknown.any((u) => u.contains('不等于资金撤离')), isTrue, reason: '这是最容易被误读的一条，必须写在输出里');
    });

    test('缺失占比的板块不参与排名，且计入 unknown', () {
      final r = RotationAnalyzer.analyze([
        rec(
          '2026-12-01',
          mkt: 10000,
          sectors: [
            (name: '甲', share: 15, limitUp: 3, amount: 15 * 100),
            (name: '乙', share: null, limitUp: 1, amount: null),
          ],
        ),
        rec(
          '2026-12-02',
          mkt: 10000,
          sectors: [
            (name: '甲', share: 15, limitUp: 3, amount: 15 * 100),
            (name: '乙', share: null, limitUp: 1, amount: null),
          ],
        ),
      ]);
      // 乙 没有 share，不进排名
      expect(r.stronger.any((s) => s.name == '乙'), isFalse);
      expect(r.unknown.any((u) => u.contains('占比有缺失')), isTrue);
    });

    test('市场成交额缺失 → 明确说明无法区分普涨', () {
      final r = RotationAnalyzer.analyze([
        rec('2026-12-01', sectors: [(name: '甲', share: 15, limitUp: 3, amount: 15 * 100)]),
        rec('2026-12-02', sectors: [(name: '甲', share: 15, limitUp: 3, amount: 15 * 100)]),
      ]);
      expect(r.marketEvidence.any((m) => m.contains('缺失')), isTrue);
      expect(r.unknown.any((u) => u.contains('全市场普涨')), isTrue);
    });

    test('归档不足 5 天时提示可信度有限', () {
      final r = RotationAnalyzer.analyze([
        rec('2026-12-01', mkt: 10000, sectors: [(name: '甲', share: 15, limitUp: 3, amount: 15 * 100)]),
        rec('2026-12-02', mkt: 10000, sectors: [(name: '甲', share: 15, limitUp: 3, amount: 15 * 100)]),
      ]);
      expect(r.unknown.any((u) => u.contains('建议 ≥5 天')), isTrue);
    });

    test('toJson 带 note，明确掉榜不等于撤离', () {
      final r = RotationAnalyzer.analyze([
        rec('2026-12-01', mkt: 10000, sectors: [(name: '甲', share: 15, limitUp: 3, amount: 15 * 100)]),
        rec('2026-12-02', mkt: 10000, sectors: [(name: '甲', share: 15, limitUp: 3, amount: 15 * 100)]),
      ]);
      final j = r.toJson();
      expect(j['note'], contains('不等于资金撤离'));
      expect(j['state_label'], isNotNull);
      expect(j['covered_days'], 2);
    });

    test('render 文本包含状态、支持证据与反对证据', () {
      final r = RotationAnalyzer.analyze([
        rec(
          '2026-12-01',
          mkt: 10000,
          sectors: [
            (name: '甲', share: 10, limitUp: 2, amount: 10 * 100),
            (name: '乙', share: 12, limitUp: 5, amount: 12 * 100),
          ],
        ),
        rec(
          '2026-12-02',
          mkt: 10200,
          sectors: [
            (name: '甲', share: 12, limitUp: 4, amount: 12 * 100),
            (name: '乙', share: 10, limitUp: 3, amount: 10 * 100),
          ],
        ),
        rec(
          '2026-12-03',
          mkt: 10400,
          sectors: [
            (name: '甲', share: 15, limitUp: 7, amount: 15 * 100),
            (name: '乙', share: 8, limitUp: 1, amount: 8 * 100),
          ],
        ),
      ]);
      final text = renderRotation(r);
      expect(text, contains('【主线轮动】'));
      expect(text, contains('切换证据增强'));
      expect(text, contains('支持证据'));
      expect(text, contains('反对证据'));
      expect(text, contains('不是预测'));
    });
  });
}
