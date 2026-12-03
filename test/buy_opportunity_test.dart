import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/buy_opportunity.dart';
import 'package:mewhub/stock/chan_analysis.dart';
import 'package:mewhub/stock/chanlun.dart';

/// 买入机会合成回归测试。
///
/// 重点是三条纪律：
///  1. 每条机会都必须有 trigger / stop / target，没有 stop 的不许输出
///  2. 情绪退潮/冰点必须把结论降级为「等确认」（phase_blocked）
///  3. 现价高于触发价 3% 以上必须标 chase
void main() {
  ChanBox box({double zg = 10, double zd = 9, int s = 0, int e = 20}) =>
      ChanBox(tag: '红', s: s, e: e, zg: zg, zd: zd, mid: (zg + zd) / 2);

  ChanAnalysis analysisWith(TradePoint p) => ChanAnalysis(
    boxes: [
      AnalyzedBox(
        box: p.box,
        level: BoxLevel.daily,
        evolution: BoxEvolution.fresh,
        penCount: 9,
        height: p.box.zg - p.box.zd,
      ),
    ],
    divergences: const [],
    points: [p],
    structureType: '盘整',
    position: '中枢上方',
    lastBox: null,
  );

  List<Bar> bars(double close) => [
    for (var i = 0; i < 40; i++)
      Bar(close, close + 0.05, close - 0.05, i == 39 ? close : close - 0.02, v: 1000, t: '20261101'),
  ];

  test('三买：输出可买/观察，且触发价在 ZG 上方、止损就是 ZG', () {
    final b = box(zg: 10, zd: 9);
    final p = TradePoint(idx: 30, kind: '三买', price: 10.4, box: b, note: '回调不破 ZG');
    final plan = BuyPlanner.plan(
      bars: bars(10.6),
      analysis: analysisWith(p),
      fractals: const [],
      patterns: const [],
      candles: const [],
    );
    expect(plan.opportunities, isNotEmpty);
    final o = plan.opportunities.first;
    expect(o.title, contains('三买'));
    expect(o.trigger, greaterThan(10.4));
    expect(o.stop, closeTo(10.0, 1e-9), reason: '三买止损必须回到 ZG');
    expect(o.target, greaterThan(o.trigger));
    expect(o.grade, anyOf(BuyGrade.buy, BuyGrade.watch, BuyGrade.confirm));
    expect(o.evidence, isNotEmpty);
    expect(o.risk, isNotEmpty);
    // 2026-12-03：止损必须带级别
    expect(o.level, isNotEmpty);
    expect(o.invalidation, isNotEmpty);
    expect(o.invalidation, contains('ZG'));
  });

  test('止损带级别：三买失效条件说的是 ZG，级别来自中枢', () {
    final b = box(zg: 10, zd: 9);
    final p = TradePoint(idx: 30, kind: '三买', price: 10.4, box: b);
    final o = BuyPlanner.plan(
      bars: bars(10.6),
      analysis: analysisWith(p),
      fractals: const [],
      patterns: const [],
      candles: const [],
    ).opportunities.first;
    expect(o.invalidation, contains('10.00'));
    expect(o.level, contains('中枢'));
  });

  test('JSON 里不再出现 score（不可复算的数字不进输出）', () {
    final b = box(zg: 10, zd: 9);
    final p = TradePoint(idx: 30, kind: '三买', price: 10.4, box: b);
    final j = BuyPlanner.plan(
      bars: bars(10.6),
      analysis: analysisWith(p),
      fractals: const [],
      patterns: const [],
      candles: const [],
    ).toJson();
    final first = (j['opportunities'] as List).first as Map<String, dynamic>;
    expect(first.containsKey('score'), isFalse);
    expect(first['level'], isNotNull);
    expect(first['invalidation'], isNotNull);
  });

  test('追高识别：现价高于触发价 3% 以上标 chase', () {
    final b = box(zg: 10, zd: 9);
    final p = TradePoint(idx: 30, kind: '三买', price: 10.4, box: b);
    // 触发价 = 10.4*1.01 = 10.504，现价 11.0 高出 4.7%
    final plan = BuyPlanner.plan(
      bars: bars(11.0),
      analysis: analysisWith(p),
      fractals: const [],
      patterns: const [],
      candles: const [],
    );
    expect(plan.opportunities.first.chase, isTrue);
  });

  test('没有买点、没有形态、没有分型：返回空清单且说明理由', () {
    final plan = BuyPlanner.plan(
      bars: bars(10.0),
      analysis: ChanAnalysis(
        boxes: const [],
        divergences: const [],
        points: const [],
        structureType: '无中枢',
        position: '无中枢',
      ),
      fractals: const [],
      patterns: const [],
      candles: const [],
    );
    expect(plan.opportunities, isEmpty);
    expect(plan.summary, contains('没有可执行的买入机会'));
  });

  test('空 K 线：不抛异常', () {
    final plan = BuyPlanner.plan(
      bars: const [],
      analysis: ChanAnalysis(
        boxes: const [],
        divergences: const [],
        points: const [],
        structureType: '无中枢',
        position: '无数据',
      ),
      fractals: const [],
      patterns: const [],
      candles: const [],
    );
    expect(plan.opportunities, isEmpty);
  });

  test('盈亏比可算且字段完整', () {
    final b = box(zg: 10, zd: 9);
    final p = TradePoint(idx: 30, kind: '三买', price: 10.4, box: b);
    final j = BuyPlanner.plan(
      bars: bars(10.6),
      analysis: analysisWith(p),
      fractals: const [],
      patterns: const [],
      candles: const [],
    ).toJson();
    expect(j['opportunities'], isA<List<dynamic>>());
    final first = (j['opportunities'] as List).first as Map<String, dynamic>;
    expect(first['grade'], isA<String>());
    expect(first['trigger'], isNotNull);
    expect(first['stop'], isNotNull);
    expect(first['target'], isNotNull);
    expect(first['rr'], isA<String>());
    expect(first['evidence'], isA<List<dynamic>>());
  });
}
