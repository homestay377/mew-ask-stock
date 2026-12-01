import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/emotion_cycle.dart';

/// 情绪层回归测试。
///
/// ★ 口径已变：这一层**不再输出阶段判断**（冰点/发酵/高潮…），只输出原始事实
///   与纯算术派生值。阶段由 AI 结合个股/主线/消息面自己判断。
///   所以这里测的是「派生值算得对不对」，不是「判到哪个阶段」。
void main() {
  group('派生值计算', () {
    test('涨跌停比：涨停 70 / 跌停 5 = 14.0', () {
      final f = EmotionFacts.from(
        const EmotionInput(limitUp: 70, limitDown: 5),
      );
      expect(f.limitRatio, closeTo(14.0, 1e-9));
    });

    test('跌停为 0 时涨跌停比返回 null，不产生 ∞', () {
      final f = EmotionFacts.from(
        const EmotionInput(limitUp: 80, limitDown: 0),
      );
      expect(f.limitRatio, isNull);
    });

    test('上涨占比：3300 / (3300 + 1600)', () {
      final f = EmotionFacts.from(
        const EmotionInput(advance: 3300, decline: 1600),
      );
      expect(f.advancePct, closeTo(3300 / 4900 * 100, 1e-6));
    });

    test('成交额环比：(21000 - 18500) / 18500', () {
      final f = EmotionFacts.from(
        const EmotionInput(amountYi: 21000, prevAmountYi: 18500),
      );
      expect(f.amountChangePct, closeTo((21000 - 18500) / 18500 * 100, 1e-6));
    });

    test('昨日成交额为 0 时不除零', () {
      final f = EmotionFacts.from(
        const EmotionInput(amountYi: 21000, prevAmountYi: 0),
      );
      expect(f.amountChangePct, isNull);
    });

    test('全部字段缺失时 isEmpty 为真', () {
      final f = EmotionFacts.from(const EmotionInput());
      expect(f.isEmpty, isTrue);
    });

    test('有一个字段就非空', () {
      final f = EmotionFacts.from(const EmotionInput(limitUp: 30));
      expect(f.isEmpty, isFalse);
    });
  });

  group('渲染：只给数字，不给结论', () {
    test('渲染结果含原始数字', () {
      final f = EmotionFacts.from(
        const EmotionInput(
          limitUp: 70,
          limitDown: 5,
          maxBoards: 4,
          boardCount2Plus: 20,
          advance: 3300,
          decline: 1600,
          amountYi: 21000,
          prevAmountYi: 18500,
        ),
      );
      final text = renderEmotionFacts(f);
      expect(text, contains('涨停 70'));
      expect(text, contains('跌停 5'));
      expect(text, contains('最高 4 连板'));
      expect(text, contains('二板及以上 20 家'));
      expect(text, contains('21000'));
    });

    test('渲染结果不含任何阶段名', () {
      final f = EmotionFacts.from(
        const EmotionInput(
          limitUp: 120,
          limitDown: 2,
          maxBoards: 7,
          boardCount2Plus: 40,
          advance: 4200,
          decline: 900,
          amountYi: 20000,
          prevAmountYi: 19800,
        ),
      );
      final text = renderEmotionFacts(f);
      // 这是本层最重要的纪律：不许输出阶段结论，判断权在 AI
      for (final phase in ['冰点', '修复', '发酵', '高潮', '分歧', '退潮']) {
        expect(text.contains(phase), isFalse, reason: '渲染里不应出现阶段名「$phase」');
      }
    });

    test('空数据渲染为空串，调用方据此不显示', () {
      expect(renderEmotionFacts(EmotionFacts.from(const EmotionInput())), '');
    });
  });
}
