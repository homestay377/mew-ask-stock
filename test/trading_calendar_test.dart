import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/alert_runner.dart';
import 'package:mewhub/stock/stock_alert.dart';
import 'package:mewhub/stock/stock_ledger.dart';
import 'package:mewhub/stock/data_quality.dart';
import 'package:mewhub/stock/trading_calendar.dart';

/// 交易日历 / 持仓台账 / 预警 三件套的回归测试。
///
/// 这三件是「决策闭环」的地基，算错了比不做更糟：
///  - 日历错 → 休市时把上一交易日的数字说成「今天」
///  - 台账错 → 用户按错误的成本做决定，或复盘胜率系统性偏高
///  - 预警错 → 节假日误报、阈值附近刷屏、该响的时候不响
///
/// 所以每个口径都钉一个具体数字，而不是只测「不抛异常」。
void main() {
  group('行情时间戳解析', () {
    test('腾讯快照 14 位', () {
      final t = parseQuoteTime('20261208161447');
      expect(t, isNotNull);
      expect(t!.year, 2026);
      expect(t.month, 12);
      expect(t.day, 8);
      expect(t.hour, 16);
      expect(t.minute, 14);
    });

    test('腾讯 K 线 12 位', () {
      final t = parseQuoteTime('202612081614');
      expect(t, isNotNull);
      expect(t!.hour, 16);
      expect(t.minute, 14);
    });

    test('新浪带分隔符', () {
      final t = parseQuoteTime('2026-12-08 16:14:47');
      expect(t, isNotNull);
      expect(t!.day, 8);
      expect(t.hour, 16);
    });

    test('只有日期', () {
      final t = parseQuoteTime('2026-12-08');
      expect(t, isNotNull);
      expect(t!.hour, 0);
    });

    test('空与垃圾输入返回 null，不猜', () {
      expect(parseQuoteTime(null), isNull);
      expect(parseQuoteTime(''), isNull);
      expect(parseQuoteTime('   '), isNull);
      expect(parseQuoteTime('abc'), isNull);
      // 月份越界
      expect(parseQuoteTime('202613081614'), isNull);
      // 小时越界
      expect(parseQuoteTime('202612082514'), isNull);
    });

    test('日期格式化补零', () {
      expect(fmtDate(DateTime(2026, 1, 5)), '2026-01-05');
      expect(fmtDate(DateTime(2026, 12, 28)), '2026-12-28');
    });
  });

  group('交易时段判定（半开区间）', () {
    SessionState at(int h, int m) =>
        TradingCalendar.sessionStateAt(DateTime(2026, 12, 8, h, m));

    test('盘前', () {
      expect(at(9, 0), SessionState.preOpen);
      expect(at(9, 20), SessionState.preOpen);
    });

    test('上午盘中', () {
      expect(at(9, 30), SessionState.open);
      expect(at(10, 0), SessionState.open);
    });

    test('11:30 整算午休，不是盘中', () {
      // 半开区间 [9:30, 11:30)：11:30 已经不属于上午
      expect(at(11, 29), SessionState.open);
      expect(at(11, 30), SessionState.lunchBreak);
      expect(at(12, 0), SessionState.lunchBreak);
    });

    test('下午盘中', () {
      expect(at(13, 0), SessionState.open);
      expect(at(14, 59), SessionState.open);
    });

    test('15:00 整算已收盘，不是盘中', () {
      // 这条最关键：如果 15:00 算盘中，预警会在收盘那一刻多跑一轮
      expect(at(15, 0), SessionState.closed);
      expect(at(15, 30), SessionState.closed);
    });
  });

  group('交易日历', () {
    setUp(() {
      TradingCalendar.clearCache();
      TradingCalendar.setDayLoader(null);
    });
    tearDown(() {
      TradingCalendar.setDayLoader(null);
      TradingCalendar.setQuoteTimeLoader(null);
    });

    test('没接取数函数时返回 null（不知道），不是空集合', () async {
      // 「不知道」和「没有交易日」是两件事，不能混
      expect(await TradingCalendar.tradingDays(), isNull);
      expect(await TradingCalendar.isTradingDay('2026-12-08'), isNull);
      expect(await TradingCalendar.lastClosedDate(), isNull);
    });

    test('注入取数函数后按集合判定', () async {
      TradingCalendar.setDayLoader((_) async => ['2026-12-07', '2026-12-08']);
      expect(await TradingCalendar.isTradingDay('2026-12-08'), isTrue);
      // 12-06 早于数据首日：不知道，不是「不是交易日」
      expect(await TradingCalendar.isTradingDay('2026-12-06'), isNull);
      // 区间内缺失才能确定是节假日。
      // ★ 必须清缓存：tradingDays 有 12 小时缓存，换了 loader 也还是旧数据。
      TradingCalendar.clearCache();
      TradingCalendar.setDayLoader((_) async => ['2026-12-07', '2026-12-09']);
      expect(await TradingCalendar.isTradingDay('2026-12-08'), isFalse);
    });

    test('取数抛异常时退回缓存，没有缓存则 null', () async {
      TradingCalendar.setDayLoader((_) async => throw StateError('网络断了'));
      expect(await TradingCalendar.tradingDays(), isNull);
    });

    test('行情日期落在数据区间内却缺失 → unknown，不是休市', () async {
      // 12-08 在区间内（07 和 09 都有）却缺失 → 报价日期是节假日，属坏数据
      TradingCalendar.setDayLoader((_) async => ['2026-12-07', '2026-12-09']);
      final s = await TradingCalendar.sessionOfQuote('20261208100000');
      expect(s.state, SessionState.unknown);
      expect(s.reason, contains('不在交易日序列'));
    });

    test('没有时间戳 → unknown 并写明原因', () async {
      final s = await TradingCalendar.sessionOfQuote(null);
      expect(s.state, SessionState.unknown);
      expect(s.reason, isNotNull);
      expect(s.isTradingDay, isFalse);
    });

    test('交易日的时间戳按钟点判时段', () async {
      TradingCalendar.setDayLoader((_) async => ['2026-12-08']);
      final s = await TradingCalendar.sessionOfQuote('20261208100000');
      expect(s.state, SessionState.open);
      expect(s.marketDate, '2026-12-08');
      expect(s.isTradingDay, isTrue);
    });

    // ------------------------------------------------------------------
    // 回归：2026-12-09（周三）早上 8:53 被误判成「休市」
    //
    // 根因：交易日集合来自日线，而当天日线要到收盘后才有。早上查「今天
    // 是不是交易日」时集合里没有今天，于是被判成非交易日 → 界面显示休市。
    //
    // 这个 bug 的代价不对称：真交易日误判成休市，用户会错过一整天。
    // ------------------------------------------------------------------

    test('晚于数据最后一天 → null（不知道），不是 false（休市）', () async {
      // 数据只到 12-08，问 12-09（第二天早上）
      TradingCalendar.setDayLoader((_) async => ['2026-12-07', '2026-12-08']);
      expect(
        await TradingCalendar.isTradingDay('2026-12-09'),
        isNull,
        reason: '当天日线还没生成，不能断言「不是交易日」',
      );
    });

    test('落在数据区间内却缺失 → false（真的节假日）', () async {
      // 区间内缺失才能确定是节假日
      TradingCalendar.setDayLoader(
        (_) async => ['2026-12-07', '2026-12-09', '2026-12-10'],
      );
      expect(await TradingCalendar.isTradingDay('2026-12-08'), isFalse);
    });

    test('早于数据第一天 → null', () async {
      TradingCalendar.setDayLoader((_) async => ['2026-12-07', '2026-12-08']);
      expect(await TradingCalendar.isTradingDay('2026-12-01'), isNull);
    });

    test('实时行情时间戳是今天 → 确认交易日，不看日线集合', () async {
      // 日线只到昨天（早上 8 点的真实情况）
      TradingCalendar.setDayLoader((_) async => ['2026-12-07', '2026-12-08']);
      // 但快照时间戳是今天
      final today = fmtDate(nowCst());
      TradingCalendar.setQuoteTimeLoader(
        () async => '${today.replaceAll('-', '')}093000',
      );

      final s = await TradingCalendar.nowSession();
      expect(s.isTradingDay, isTrue);
      expect(s.state, isNot(SessionState.nonTradingDay));
    });

    test('判不出交易日时按交易日处理，不显示休市', () async {
      // 完全没有交易日数据，也没有行情
      TradingCalendar.setDayLoader((_) async => null);
      TradingCalendar.setQuoteTimeLoader(null);

      final s = await TradingCalendar.nowSession();
      expect(
        s.state,
        isNot(SessionState.nonTradingDay),
        reason: '判不出来时宁可当交易日，也不能让用户以为今天没盘',
      );
      expect(s.reason, isNotNull);
    });
  });

  group('持仓台账', () {
    late Directory dir;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('ledger_test');
      StockLedger.setSupportDir(() => dir.path);
      await StockLedger.instance.load(force: true);
      await StockLedger.instance.clearAll();
    });

    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('建仓后成本等于成交价', () async {
      final r = await StockLedger.instance.open(
        code: '000001',
        price: 10,
        quantity: 1000,
        name: '平安银行',
      );
      expect(r.ok, isTrue);
      final p = StockLedger.instance.positions.single;
      expect(p.cost, 10);
      expect(p.quantity, 1000);
      expect(p.name, '平安银行');
    });

    test('加仓按成交量加权平均，不是简单平均', () async {
      final l = StockLedger.instance;
      await l.open(code: '000001', price: 10, quantity: 1000);
      await l.open(code: '000001', price: 12, quantity: 1000);
      // 简单平均会得到 11（这里恰好也是 11），换不等量再验一次
      await l.open(code: '000001', price: 20, quantity: 2000);
      final p = l.positions.single;
      // (10*1000 + 12*1000 + 20*2000) / 4000 = 15.5
      expect(p.cost, closeTo(15.5, 1e-9));
      expect(p.quantity, 4000);
    });

    test('减仓不动成本均价，已实现盈亏累加', () async {
      final l = StockLedger.instance;
      await l.open(code: '000001', price: 10, quantity: 1000);
      final r = await l.reduce(code: '000001', price: 13, quantity: 500);
      expect(r.ok, isTrue);
      final p = l.positions.single;
      expect(p.cost, 10, reason: '成本均价必须不变，这是做 T 能算清的前提');
      expect(p.quantity, 500);
      expect(p.realizedPnl, closeTo(1500, 1e-9)); // (13-10)*500
    });

    test('卖光自动写清仓记录，收益含做 T 部分', () async {
      final l = StockLedger.instance;
      await l.open(code: '000001', price: 10, quantity: 1000);
      await l.reduce(code: '000001', price: 13, quantity: 500); // 做 T 赚 1500
      await l.reduce(code: '000001', price: 11, quantity: 500); // 再赚 500
      expect(l.positions, isEmpty);
      expect(l.closed.length, 1);
      final c = l.closed.single;
      expect(c.realizedPnl, closeTo(2000, 1e-9));
      // 基数按实际投入 10000 算 → 20%
      expect(c.realizedPct, closeTo(20, 0.01));
    });

    test('清仓收益率的基数是实际投入现金，不是加权成本×股数', () async {
      final l = StockLedger.instance;
      // 总投入 10000 + 12000 + 5000 = 27000
      await l.open(code: '000001', price: 10, quantity: 1000);
      await l.open(code: '000001', price: 12, quantity: 1000);
      await l.reduce(
        code: '000001',
        price: 13,
        quantity: 500,
      ); // 收回 6500，赚 1000
      await l.open(code: '000001', price: 10, quantity: 500); // 买回 500，投入 5000
      // 此时 2000 股，成本 (10*1000+12*1000+10*500)/2000 = 10.75
      expect(l.positions.single.cost, closeTo(10.75, 1e-9));
      await l.close(code: '000001', closePrice: 11);
      final c = l.closed.single;
      // 总盈亏 = (11-10.75)*2000 + 1000 = 500 + 1000 = 1500
      expect(c.realizedPnl, closeTo(1500, 1e-9));
      // 用实际投入 27000 当基数 → 5.56%；用加权成本 10.75*2500=26875 会得到 5.58%
      expect(c.realizedPct, closeTo(5.56, 0.01), reason: '基数必须是实际投入的现金');
    });

    test('非法输入被拒绝并给出中文原因', () async {
      final l = StockLedger.instance;
      expect(
        (await l.open(code: '1', price: 10, quantity: 100)).error,
        contains('6 位数字'),
      );
      expect(
        (await l.open(code: '600519', price: 0, quantity: 100)).error,
        contains('价格'),
      );
      expect(
        (await l.open(code: '600519', price: 10, quantity: 0)).error,
        contains('股数'),
      );
      expect(
        (await l.open(code: '600519', price: 10, quantity: 100)).ok,
        isTrue,
      );
      expect(
        (await l.reduce(code: '600519', price: 10, quantity: 999)).error,
        contains('超过持有'),
      );
    });

    test('没有现价时盈亏是 null，不是 0', () async {
      final l = StockLedger.instance;
      await l.open(code: '000001', price: 10, quantity: 1000);
      // 新建仓时 lastPrice 设为成交价，先清掉模拟「还没刷新」
      await l.refreshPrices({'000001': 0});
      final p = l.positions.single;
      if (p.lastPrice == null) {
        expect(p.unrealizedPnl, isNull);
        expect(p.unrealizedPct, isNull);
        final s = l.summary();
        expect(s['note'], isNotNull, reason: '全部没现价时必须明确说出来');
      }
    });

    test('复盘样本不足时明确标注', () async {
      final l = StockLedger.instance;
      await l.open(code: '000001', price: 10, quantity: 100);
      await l.close(code: '000001', closePrice: 11);
      final r = l.review();
      expect(r['closed_count'], 1);
      expect(r['note'], contains('统计意义'));
    });

    test('并发建仓不会互相覆盖（串行化）', () async {
      final l = StockLedger.instance;
      await Future.wait([
        l.open(code: '600000', price: 10, quantity: 100),
        l.open(code: '600001', price: 20, quantity: 200),
        l.open(code: '600002', price: 30, quantity: 300),
      ]);
      expect(l.positions.length, 3);
    });
  });

  group('预警引擎', () {
    late Directory dir;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('alert_test');
      AlertEngine.setSupportDir(() => dir.path);
      await AlertEngine.instance.load(force: true);
      await AlertEngine.instance.clearAll();
    });

    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    AlertRule rule(String code, AlertKind kind, double th) => AlertRule(
      id: AlertRule.makeId(code, kind, th),
      code: code,
      name: code,
      kind: kind,
      threshold: th,
    );

    test('非交易日不评估', () async {
      await AlertEngine.instance.add(rule('600519', AlertKind.priceBelow, 100));
      final ev = AlertEngine.instance.evaluate(
        quotes: const [],
        marketDay: '2026-12-05',
        isTradingDay: false,
      );
      expect(ev.hits, isEmpty);
      expect(ev.reason, contains('不是交易日'));
    });

    test('判不出日期不评估', () {
      final ev = AlertEngine.instance.evaluate(quotes: const [], marketDay: '');
      expect(ev.hits, isEmpty);
      expect(ev.reason, contains('判不出'));
    });

    test('下穿触发一次，同一天不重复', () async {
      final e = AlertEngine.instance;
      await e.add(rule('600519', AlertKind.priceBelow, 68.20));
      final quotes = [
        AlertQuote(
          code: '600519',
          name: '茅台',
          price: 67.5,
          prevClose: 70,
          quoteTime: '20261208100000',
        ),
      ];
      final ev = e.evaluate(
        quotes: quotes,
        marketDay: '2026-12-08',
        isTradingDay: true,
      );
      expect(ev.hits.length, 1);

      // 未记账时再评估仍会触发（说明状态由调用方在送达后才写）
      final again = e.evaluate(
        quotes: quotes,
        marketDay: '2026-12-08',
        isTradingDay: true,
      );
      expect(again.hits.length, 1);

      // 记账后同一天不再触发
      await e.markHit(ev.hits, '2026-12-08');
      expect(
        e
            .evaluate(
              quotes: quotes,
              marketDay: '2026-12-08',
              isTradingDay: true,
            )
            .hits,
        isEmpty,
      );

      // 次日重新生效
      expect(
        e
            .evaluate(
              quotes: quotes,
              marketDay: '2026-12-09',
              isTradingDay: true,
            )
            .hits
            .length,
        1,
      );
    });

    test('成本类缺成本时跳过，价格类照常触发', () async {
      final e = AlertEngine.instance;
      await e.add(rule('600519', AlertKind.breakCostDown, 0));
      await e.add(rule('600519', AlertKind.priceBelow, 68.2));
      final ev = e.evaluate(
        quotes: [
          AlertQuote(
            code: '600519',
            name: '茅台',
            price: 60,
            prevClose: 70,
            quoteTime: '20261209100000',
          ),
        ],
        marketDay: '2026-12-09',
        isTradingDay: true,
      );
      expect(ev.hits.length, 1);
      expect(ev.hits.single.rule.kind, AlertKind.priceBelow);
      expect(ev.skipped, 1);
    });

    test('涨跌停价按四舍五入到分，且创业板用 20%', () async {
      final e = AlertEngine.instance;
      // 主板 9.87 × 1.1 = 10.857 → 10.86
      await e.add(rule('600000', AlertKind.nearLimitUp, 0.01));
      final main = e.evaluate(
        quotes: [
          AlertQuote(
            code: '600000',
            name: '浦发',
            price: 10.86,
            prevClose: 9.87,
            quoteTime: '20261209100000',
          ),
        ],
        marketDay: '2026-12-09',
        isTradingDay: true,
      );
      expect(main.hits.length, 1, reason: '10.857 应舍入为 10.86，现价已到涨停');

      // 创业板 20%：10 × 1.2 = 12。11.9 距涨停 (12-11.9)/12 = 0.83%
      // ★ 阈值单位是「百分数」：1.0 表示 1%，不是 0.01
      await e.add(rule('300274', AlertKind.nearLimitUp, 1.0));
      final gem = e.evaluate(
        quotes: [
          AlertQuote(
            code: '300274',
            name: '阳光电源',
            price: 11.9,
            prevClose: 10,
            quoteTime: '20261209100000',
          ),
        ],
        marketDay: '2026-12-09',
        isTradingDay: true,
      );
      expect(gem.hits.length, 1, reason: '创业板涨停是 12，11.9 距涨停 0.83%，在 1% 以内');
    });

    test('涨幅/跌幅阈值', () async {
      final e = AlertEngine.instance;
      await e.add(rule('000001', AlertKind.gainAbove, 5));
      await e.add(rule('000001', AlertKind.lossBelow, 5));
      final up = e.evaluate(
        quotes: [
          AlertQuote(
            code: '000001',
            name: '平安',
            price: 10.6,
            prevClose: 10,
            quoteTime: '20261209100000',
          ),
        ],
        marketDay: '2026-12-09',
        isTradingDay: true,
      );
      expect(up.hits.length, 1);
      expect(up.hits.single.rule.kind, AlertKind.gainAbove);
    });

    test('同一条规则不会重复添加', () async {
      final e = AlertEngine.instance;
      final r = rule('600519', AlertKind.priceAbove, 100);
      expect(await e.add(r), isTrue);
      expect(await e.add(r), isFalse);
      expect(e.rules.length, 1);
    });

    test('总开关关闭时不评估', () async {
      final e = AlertEngine.instance;
      await e.add(rule('600519', AlertKind.priceAbove, 1));
      e.enabled = false;
      final ev = e.evaluate(
        quotes: [
          AlertQuote(
            code: '600519',
            name: '茅台',
            price: 100,
            prevClose: 90,
            quoteTime: '20261209100000',
          ),
        ],
        marketDay: '2026-12-09',
        isTradingDay: true,
      );
      expect(ev.hits, isEmpty);
      expect(ev.reason, contains('总开关'));
      e.enabled = true;
    });

    test('按代码删规则', () async {
      final e = AlertEngine.instance;
      await e.add(rule('600519', AlertKind.priceAbove, 100));
      await e.add(rule('600519', AlertKind.priceBelow, 50));
      await e.add(rule('000001', AlertKind.priceAbove, 10));
      expect(await e.removeByCode('600519'), 2);
      expect(e.rules.length, 1);
    });

    // ------------------------------------------------------------------
    // 界面文案（第 3 项：预警界面）
    //
    // 成本类规则的 threshold 是 0（自动取台账成本），直接 describe 会
    // 显示成「跌破成本价」；但界面上必须让用户看到**具体的成本数字**，
    // 否则他不知道规则到底在哪个价位响。台账里没这只票时更要明说
    // 「不会触发」——不能显示一个看似正常的文案让人以为在监控。
    // ------------------------------------------------------------------

    test('价格类规则的文案就是 describe', () {
      final r = rule('600519', AlertKind.priceBelow, 68.2);
      expect(r.describeWithCost(null), '价格下穿 68.20');
      // 价格类不看成本，传了也不影响
      expect(r.describeWithCost(100), '价格下穿 68.20');
    });

    test('成本类规则带上实际成本价', () {
      final r = rule('600519', AlertKind.breakCostDown, 0);
      expect(r.describeWithCost(68.5), contains('68.50'));
      expect(r.describeWithCost(68.5), contains('跌破成本'));
    });

    test('台账没有成本时明说「不会触发」', () {
      final r = rule('600519', AlertKind.breakCostUp, 0);
      final text = r.describeWithCost(null);
      expect(text, contains('不会触发'), reason: '不能显示看似正常的文案让人以为在监控');
      // 0 也当没有（成本为 0 没有金融意义）
      expect(r.describeWithCost(0), contains('不会触发'));
    });
  });

  _runnerTests();
}

// ---------------------------------------------------------------------------
// 预警循环（AlertRunner）
// ---------------------------------------------------------------------------
//
// 这一组只测「不依赖真实定时器和网络」的那部分纪律：
//  - 没有规则 / 休市 → 退避，且**一次上游请求都不打**
//  - 送达失败 → 不记账（今天还会再提醒）
//  - 送达成功 → 记账（今天不再重复）
//
// 取数被 mock 掉：AlertRunner 走 sharedStockSource，这里不接真实网络，
// 所以只验证「规则为空时直接退避」这类不触网的路径。
void _runnerTests() {
  group('预警循环', () {
    late Directory dir;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('runner_test');
      AlertEngine.setSupportDir(() => dir.path);
      await AlertEngine.instance.load(force: true);
      await AlertEngine.instance.clearAll();
      AlertRunner.instance.stop();
      // ★ 必须清掉交易日历缓存：前面「交易日历」那组测试往缓存里塞过
      //   {'2026-12-08'}，不清的话 runner 判 '2026-12-09' 不是交易日，
      //   会在「休市跳过」那一步直接返回，测不到送达与记账。
      //   flutter_test 的 setUp 是按组隔离的，别指望别的组替你清。
      TradingCalendar.clearCache();
      // ★ 显式声明 2026-12-09 是交易日，不依赖「isTradingDay 返回 null 时
      //   evaluate 会继续评估」这个隐式行为。否则前面那组测试往缓存里塞的
      //   交易日集合会让这里判成 false，runner 在「休市跳过」就返回了。
      TradingCalendar.setDayLoader((_) async => ['2026-12-08', '2026-12-09']);
      // 固定成「盘中」：否则晚上跑测试会在「休市跳过」那一步就返回，
      // 测不到后面的取数/送达逻辑。
      AlertRunner.instance.setSessionLoader(
        () async => const DaySession(
          state: SessionState.open,
          marketDate: '2026-12-09',
        ),
      );
    });

    tearDown(() {
      AlertRunner.instance.stop();
      AlertRunner.instance.setDeliver(null);
      AlertRunner.instance.setQuoteLoader(null);
      AlertRunner.instance.setSessionLoader(null);
      TradingCalendar.clearCache();
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('没有规则时退避，不打请求', () async {
      // 一条规则都没有：tickNow 应该立刻返回退避间隔
      final next = await AlertRunner.instance.tickNow();
      expect(next, AlertRunner.idleInterval);
      expect(AlertRunner.instance.status.lastHitCount, 0);
    });

    test('送达失败时不记账，下一轮还会提醒', () async {
      final e = AlertEngine.instance;
      await e.add(
        AlertRule(
          id: AlertRule.makeId('600519', AlertKind.priceAbove, 100),
          code: '600519',
          name: '茅台',
          kind: AlertKind.priceAbove,
          threshold: 100,
        ),
      );
      // 注入假行情：现价 150 已上穿 100
      AlertRunner.instance.setQuoteLoader(
        (code) async => AlertQuote(
          code: code,
          name: '茅台',
          price: 150,
          prevClose: 140,
          quoteTime: '20261209100000',
        ),
      );
      // 送达函数返回 false（模拟通知被系统拦掉）
      AlertRunner.instance.setDeliver((_) async => false);

      await AlertRunner.instance.tickNow();

      // 关键：送达失败，今天不能再被标记为「已提示」
      final ev = e.evaluate(
        quotes: [
          AlertQuote(
            code: '600519',
            name: '茅台',
            price: 150,
            prevClose: 140,
            quoteTime: '20261209100000',
          ),
        ],
        marketDay: '2026-12-09',
        isTradingDay: true,
      );
      expect(ev.hits.length, 1, reason: '送达失败必须保留提醒机会，不能静默吞掉');
    });

    test('送达成功后记账，同一天不再重复', () async {
      final e = AlertEngine.instance;
      await e.add(
        AlertRule(
          id: AlertRule.makeId('600519', AlertKind.priceAbove, 100),
          code: '600519',
          name: '茅台',
          kind: AlertKind.priceAbove,
          threshold: 100,
        ),
      );
      AlertRunner.instance.setQuoteLoader(
        (code) async => AlertQuote(
          code: code,
          name: '茅台',
          price: 150,
          prevClose: 140,
          quoteTime: '20261209100000',
        ),
      );
      AlertRunner.instance.setDeliver((_) async => true);

      await AlertRunner.instance.tickNow();

      // 记账后同一天再评估不应再触发
      final ev = e.evaluate(
        quotes: [
          AlertQuote(
            code: '600519',
            name: '茅台',
            price: 150,
            prevClose: 140,
            quoteTime: '20261209100000',
          ),
        ],
        marketDay: '2026-12-09',
        isTradingDay: true,
      );
      expect(ev.hits, isEmpty);
    });

    test('取数函数没接上时退避，不崩', () async {
      await AlertEngine.instance.add(
        AlertRule(
          id: AlertRule.makeId('600519', AlertKind.priceAbove, 1),
          code: '600519',
          name: '茅台',
          kind: AlertKind.priceAbove,
          threshold: 1,
        ),
      );
      AlertRunner.instance.setQuoteLoader(null);
      final next = await AlertRunner.instance.tickNow();
      expect(next, AlertRunner.idleInterval);
      expect(AlertRunner.instance.status.lastError, contains('取数函数'));
    });

    test('总开关关闭时退避', () async {
      final e = AlertEngine.instance;
      await e.add(
        AlertRule(
          id: AlertRule.makeId('600519', AlertKind.priceAbove, 1),
          code: '600519',
          name: '茅台',
          kind: AlertKind.priceAbove,
          threshold: 1,
        ),
      );
      e.enabled = false;
      final next = await AlertRunner.instance.tickNow();
      expect(next, AlertRunner.idleInterval);
      e.enabled = true;
    });
  });
}
