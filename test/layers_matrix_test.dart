import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/layers_matrix.dart';
import 'package:mewhub/stock/news_signal.dart';

/// 六层矩阵与消息三栏的回归测试。
///
/// 守两条纪律：
///  1. 缺失即沉默：没有事实的层整行不出现，不许写「无数据」
///  2. 消息三栏按「钱投票」的客观结果分流，不靠模型猜利好利空
void main() {
  group('SixLayerMatrix', () {
    test('空层整行跳过，只出现有事实的层', () {
      final text = SixLayerMatrix.render([
        LayerFacts(key: 'market', label: '市场', facts: ['两市成交额 18300 亿'], asOf: '2026-12-03'),
        LayerFacts(key: 'chan', label: '缠论', facts: const [], asOf: '2026-12-03'),
        LayerFacts(key: 'ma', label: '均线', facts: ['排列 多头排列'], asOf: '2026-12-03'),
      ]);
      expect(text, contains('市场'));
      expect(text, contains('均线'));
      expect(text, isNot(contains('缠论')));
      expect(text, isNot(contains('无数据')));
      expect(text, contains('共振/打架'));
    });

    test('行顺序固定：市场 → 板块 → 缠论 → 均线 → 基本面 → 消息面', () {
      final rows = SixLayerMatrix.ordered([
        LayerFacts(key: 'news', label: '消息面', facts: ['x']),
        LayerFacts(key: 'market', label: '市场', facts: ['y']),
        LayerFacts(key: 'chan', label: '缠论', facts: ['z']),
      ]);
      expect([for (final r in rows) r.key], ['market', 'chan', 'news']);
    });

    test('全空返回空串，不输出一张空表', () {
      expect(SixLayerMatrix.render([LayerFacts(key: 'chan', label: '缠论', facts: const [])]), '');
    });
  });

  group('NewsTriage', () {
    NewsReaction r(String t, {bool? voted, int tier = 2, double? day}) => NewsReaction(
      title: t,
      date: '2026-12-01',
      tier: tier,
      tierLabel: '行业',
      keyword: null,
      votedBull: voted,
      nextDayPct: day,
    );

    test('三栏按 voted_bull 分流，与消息长相无关', () {
      final t = NewsTriage.from([
        r('看起来很好的公告但资金不认', voted: false, day: -1.2),
        r('资金认了的', voted: true, day: 3.4),
        r('消息之后还没交易日', voted: null),
        r('词库没覆盖的', voted: true, tier: 0),
      ]);
      expect(t.support.length, 1);
      expect(t.against.length, 1);
      expect(t.pending.length, 1);
      // 未归类的直接丢掉，不硬塞进任何一栏
      expect(t.support.single, contains('资金认了的'));
      expect(t.against.single, contains('资金不认'));
      expect(t.pending.single, contains('还没交易日'));
    });

    test('渲染时缺的栏不出现，不写「暂无」', () {
      final t = NewsTriage.from([r('只有多头', voted: true, day: 3.0)]);
      final text = t
          .withFermentation(
            FermentationResult(direction: null, bars: 1, tierBreakdown: const {}, verdict: '一次性事件', evidence: const []),
          )
          .render();
      expect(text, contains('支持'));
      expect(text, isNot(contains('反对')));
      expect(text, isNot(contains('暂无')));
      expect(text, contains('一次性事件'));
    });
  });
}
