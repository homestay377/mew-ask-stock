import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/market_card.dart';

/// 市场卡片的回归测试。
///
/// 卡片的作用是「让模型不用复述数字」，所以测的重点是：
///  - 数据有没有被正确搬进格子（错一个数字，用户就会引用错）
///  - 缺数据时有没有产生空层（空层会让卡片看起来「这里没数据」，其实是工具没返回）
///  - 格式化会不会丢精度（18420.5 取整成 18421 就是半个亿的误差）
void main() {
  group('marketOverviewCard', () {
    test('指数 / 涨跌分布 / 板块 / 涨停 各成一层', () {
      final card = marketOverviewCard({
        'as_of': '2026-12-09 10:30',
        'indices': [
          {'name': '上证指数', 'price': 3412.55, 'change_pct': 0.82},
          {'name': '深证成指', 'price': 10876.21, 'change_pct': 1.15},
        ],
        'breadth': {'advance': 3120, 'decline': 1890, 'limit_up': 68, 'limit_down': 5, 'date': '2026-12-09'},
        'sectors_title': '涨幅榜',
        'sectors': [
          {'name': '半导体', 'change_pct': 4.21, 'net_inflow_yi': 44.5},
        ],
        'limit_up': {
          'count': 68,
          'items': [
            {'name': '华胜天成', 'boards': 3},
            {'name': '常山北明', 'boards': 1},
          ],
        },
      });
      expect(card, isNotNull);
      expect(card!.asOf, '2026-12-09 10:30');
      final keys = [for (final l in card.layers) l.key];
      expect(keys, containsAll(['index', 'breadth', 'sector', 'limit_up']));
    });

    test('指数带正负号，涨跌都正确', () {
      final card = marketOverviewCard({
        'indices': [
          {'name': '上证指数', 'price': 3412.55, 'change_pct': 0.82},
          {'name': '创业板指', 'price': 2231.08, 'change_pct': -1.23},
        ],
      });
      final facts = card!.layers.first.facts;
      expect(facts[0], contains('+0.82%'));
      expect(facts[1], contains('-1.23%'));
    });

    test('连板数大于 1 才标注', () {
      final card = marketOverviewCard({
        'limit_up': {
          'count': 2,
          'items': [
            {'name': 'A股', 'boards': 3},
            {'name': 'B股', 'boards': 1},
          ],
        },
      });
      final facts = card!.layers.first.facts;
      expect(facts[1], contains('A股(3板)'));
      expect(facts[1], isNot(contains('B股(1板)')));
    });

    test('大额资金不丢精度', () {
      final card = marketOverviewCard({
        'margin': [
          {'date': '2026-12-08', 'balance_yi': 18420.5},
        ],
      });
      final facts = card!.layers.first.facts;
      // 取整成 18421 会丢半个亿
      expect(facts.first, contains('18420.5'));
    });

    test('空 payload 返回 null，不产生空卡', () {
      expect(marketOverviewCard({}), isNull);
      expect(marketOverviewCard({'indices': []}), isNull);
    });

    test('缺的模块不产生空层', () {
      final card = marketOverviewCard({
        'indices': [
          {'name': '上证指数', 'price': 3412.55, 'change_pct': 0.82},
        ],
      });
      // 只有指数一层，没有 breadth / sector 的空层
      expect(card!.layers.length, 1);
      expect(card.layers.first.key, 'index');
    });

    test('指数缺价格时跳过该条，不显示空名字', () {
      final card = marketOverviewCard({
        'indices': [
          {'name': '上证指数', 'price': 3412.55, 'change_pct': 0.82},
          {'name': '坏数据'},
        ],
      });
      expect(card!.layers.first.facts.length, 1);
    });
  });

  group('marketEmotionCard', () {
    test('情绪事实与派生指标分层', () {
      final card = marketEmotionCard({
        'trade_date': '2026-12-09',
        'facts': {'limit_up': 68, 'limit_down': 5, 'max_boards': 5, 'advance': 3120},
        'limit_ratio': 13.6,
        'up_ratio': 62.3,
      });
      expect(card, isNotNull);
      final keys = [for (final l in card!.layers) l.key];
      expect(keys, ['emotion', 'derived']);
      expect(card.layers[1].facts.any((f) => f.contains('13.6')), isTrue);
    });

    test('空 payload 返回 null', () {
      expect(marketEmotionCard({}), isNull);
      expect(marketEmotionCard({'facts': {}}), isNull);
    });
  });

  group('marketMainlineCard', () {
    test('市场与板块分层', () {
      final card = marketMainlineCard({
        'trade_date': '2026-12-09',
        'market': {'amount_yi': 9820.5, 'change_pct': 0.82},
        'sectors': [
          {'name': '半导体', 'share_pct': 8.2, 'stage': '主升'},
        ],
      });
      expect(card, isNotNull);
      expect([for (final l in card!.layers) l.key], ['market', 'sector']);
      expect(card.layers[1].facts.first, contains('半导体'));
      expect(card.layers[1].facts.first, contains('主升'));
    });

    test('空 payload 返回 null', () {
      expect(marketMainlineCard({}), isNull);
    });
  });

  group('screenMarketCard', () {
    test('漏斗一行串起来，结果另起一层', () {
      final card = screenMarketCard({
        'funnel': [
          {'stage': '全市场快照', 'count': 6186},
          {'stage': '板块/ST/新股', 'count': 5708},
          {'stage': '成交额', 'count': 1079},
        ],
        'stocks': [
          {'code': '600410', 'name': '华胜天成', 'change_pct': 9.98, 'amount_yi': 32.5},
        ],
      });
      expect(card, isNotNull);
      expect(card!.layers[0].facts.first, '全市场快照 6186 → 板块/ST/新股 5708 → 成交额 1079');
      expect(card.layers[1].facts.first, contains('华胜天成'));
    });

    test('空 payload 返回 null', () {
      expect(screenMarketCard({}), isNull);
    });
  });
}
