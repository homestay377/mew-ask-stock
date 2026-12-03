import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/life_line.dart';

/// 主线生命线的回归测试。
///
/// 守三条纪律：
///  1. 只算已经发生的事：缺数据就是缺，不补、不猜
///  2. 「连续第几天」口径明确：逐日比较，断一天就归零
///  3. 幂等：同一天不会写第二行
void main() {
  LifeRecord rec(
    String date, {
    double? mkt,
    Map<String, double?> sectorAmt = const {},
    Map<String, int?> sectorLimitUp = const {},
    Map<String, double?> sectorLeader = const {},
  }) => LifeRecord(
    date: date,
    marketAmountYi: mkt,
    sectors: [
      for (final e in sectorAmt.entries)
        LifeSector(
          name: e.key,
          amountYi: e.value,
          limitUp: sectorLimitUp[e.key],
          leaderChangePct: sectorLeader[e.key],
        ),
    ],
  );

  group('连续放量天数', () {
    test('连续三天放大 → 3', () {
      final rs = [
        rec('2026-11-27', sectorAmt: {'机器人': 800}),
        rec('2026-11-28', sectorAmt: {'机器人': 1000}),
        rec('2026-12-01', sectorAmt: {'机器人': 1300}),
        rec('2026-12-02', sectorAmt: {'机器人': 1600}),
      ];
      expect(LifeStats.expandStreak(rs, '机器人'), 3);
    });

    test('中间断一天，只算最后那一段', () {
      final rs = [
        rec('2026-11-27', sectorAmt: {'机器人': 1000}),
        rec('2026-11-28', sectorAmt: {'机器人': 900}), // 缩了，断开
        rec('2026-12-01', sectorAmt: {'机器人': 1200}),
        rec('2026-12-02', sectorAmt: {'机器人': 1500}),
      ];
      expect(LifeStats.expandStreak(rs, '机器人'), 2);
    });

    test('最后一天在缩 → 0', () {
      final rs = [
        rec('2026-12-01', sectorAmt: {'机器人': 1600}),
        rec('2026-12-02', sectorAmt: {'机器人': 1500}),
      ];
      expect(LifeStats.expandStreak(rs, '机器人'), 0);
    });

    test('只有一天数据 → 0（不猜）', () {
      expect(LifeStats.expandStreak([rec('2026-12-02', sectorAmt: {'机器人': 1600})], '机器人'), 0);
    });

    test('缺某一天的成交额 → 断在缺口，不跳过缺口硬算', () {
      final rs = [
        rec('2026-11-27', sectorAmt: {'机器人': 800}),
        rec('2026-11-28'), // 这天没这个板块，序列在这里断开
        rec('2026-12-01', sectorAmt: {'机器人': 1300}),
        rec('2026-12-02', sectorAmt: {'机器人': 1600}),
      ];
      // 只有 12-01→12-02 这一段可比，缺口前一天不算进去
      expect(LifeStats.expandStreak(rs, '机器人'), 1);
    });
  });

  group('涨停家数序列与趋势', () {
    test('序列按日期升序，缺失的那天直接跳过、不补 0', () {
      final rs = [
        rec('2026-11-27', sectorAmt: {'机器人': 1}, sectorLimitUp: {'机器人': 2}),
        rec('2026-11-28'), // 这天没有该板块
        rec('2026-12-01', sectorAmt: {'机器人': 1}, sectorLimitUp: {'机器人': 9}),
        rec('2026-12-02', sectorAmt: {'机器人': 1}, sectorLimitUp: {'机器人': 12}),
      ];
      expect(LifeStats.limitUpSeries(rs, '机器人'), [2, 9, 12]);
    });

    test('趋势：扩散 / 收缩 / 持平 / 数据不足', () {
      expect(
        LifeStats.limitUpTrend(
          [
            rec('2026-12-01', sectorAmt: {'A': 1}, sectorLimitUp: {'A': 5}),
            rec('2026-12-02', sectorAmt: {'A': 1}, sectorLimitUp: {'A': 9}),
          ],
          'A',
        ),
        '扩散',
      );
      expect(
        LifeStats.limitUpTrend(
          [
            rec('2026-12-01', sectorAmt: {'A': 1}, sectorLimitUp: {'A': 12}),
            rec('2026-12-02', sectorAmt: {'A': 1}, sectorLimitUp: {'A': 9}),
          ],
          'A',
        ),
        '收缩',
      );
      expect(
        LifeStats.limitUpTrend(
          [
            rec('2026-12-01', sectorAmt: {'A': 1}, sectorLimitUp: {'A': 9}),
            rec('2026-12-02', sectorAmt: {'A': 1}, sectorLimitUp: {'A': 9}),
          ],
          'A',
        ),
        '持平',
      );
      expect(LifeStats.limitUpTrend([rec('2026-12-02', sectorAmt: {'A': 1})], 'A'), '数据不足');
    });
  });

  group('在榜天数', () {
    test('连续出现三天 → 3；被挤出过就断', () {
      final rs = [
        rec('2026-11-27', sectorAmt: {'机器人': 800}),
        rec('2026-11-28', sectorAmt: {'机器人': 1000, '半导体': 500}),
        rec('2026-12-01', sectorAmt: {'机器人': 1300}),
        rec('2026-12-02', sectorAmt: {'机器人': 1600}),
      ];
      expect(LifeStats.presenceDays(rs, '机器人'), 4);
      expect(LifeStats.presenceDays(rs, '半导体'), 0);
    });
  });

  group('序列化', () {
    test('JSON 往返不丢字段', () {
      final r = rec(
        '2026-12-02',
        mkt: 18300,
        sectorAmt: {'机器人': 1240},
        sectorLimitUp: {'机器人': 12},
        sectorLeader: {'机器人': 4.1},
      );
      final back = LifeRecord.fromJson(jsonDecode(jsonEncode(r.toJson())));
      expect(back, isNotNull);
      expect(back!.date, '2026-12-02');
      expect(back.marketAmountYi, 18300);
      expect(back.sector('机器人')!.limitUp, 12);
      expect(back.sector('机器人')!.leaderChangePct, 4.1);
    });

    test('坏行不炸：日期非法的整条丢弃', () {
      expect(LifeRecord.fromJson({'date': 'x'}), isNull);
      expect(LifeRecord.fromJson(null), isNull);
      expect(LifeRecord.fromJson({'date': '2026-12-02', 'sectors': 'nope'})!.sectors, isEmpty);
    });
  });

  group('渲染', () {
    test('不足两天返回空串（缺失即沉默）', () {
      expect(LifeLine.render([rec('2026-12-02', mkt: 18300)]), '');
      expect(LifeLine.render(const []), '');
    });

    test('有历史时出现「在榜第 N 天」与涨停序列', () {
      final rs = [
        rec('2026-11-27', mkt: 16000, sectorAmt: {'机器人': 900}, sectorLimitUp: {'机器人': 2}),
        rec('2026-11-28', mkt: 17200, sectorAmt: {'机器人': 1100}, sectorLimitUp: {'机器人': 5}),
        rec('2026-12-01', mkt: 18000, sectorAmt: {'机器人': 1300}, sectorLimitUp: {'机器人': 9}),
        rec('2026-12-02', mkt: 18300, sectorAmt: {'机器人': 1600}, sectorLimitUp: {'机器人': 12}),
      ];
      final text = LifeLine.render(rs);
      expect(text, contains('已连续 3 个交易日放大'));
      expect(text, contains('在榜第 4 天'));
      expect(text, contains('2→5→9→12'));
      expect(text, contains('涨停家数 扩散'));
      expect(text, contains('不是预测'));
    });
  });
}
