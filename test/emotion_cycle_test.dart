import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/emotion_cycle.dart';

/// 情绪周期判定回归测试。
///
/// 阶段是**六选一**，判错会直接让仓位建议错一个档，所以每条用例都写清
/// 「哪个维度把结论推到这一档」。
void main() {
  test('高潮：涨停极多、高度很高、量不再放大', () {
    final c = EmotionCycle.judge(
      const EmotionInput(
        limitUp: 120,
        limitDown: 2,
        maxBoards: 7,
        boardCount2Plus: 40,
        advance: 4200,
        decline: 900,
        amountYi: 20000,
        prevAmountYi: 19800,
        indexChangePct: 2.5,
      ),
    );
    expect(c.phase, EmotionPhase.climax);
    expect(c.reduceOnly, isTrue);
    expect(c.canOpenNew, isFalse);
    expect(c.warnings.join(), contains('高度已达'));
  });

  test('发酵：涨停多、高度健康、量能放大', () {
    final c = EmotionCycle.judge(
      const EmotionInput(
        limitUp: 70,
        limitDown: 5,
        maxBoards: 4,
        boardCount2Plus: 20,
        advance: 3300,
        decline: 1600,
        amountYi: 21000,
        prevAmountYi: 18500,
        indexChangePct: 1.2,
      ),
    );
    expect(c.phase, EmotionPhase.ferment);
    expect(c.canOpenNew, isTrue);
    expect(c.phase.positionHint, '5-7 成');
  });

  test('冰点：涨停极少、跌停多、缩量', () {
    final c = EmotionCycle.judge(
      const EmotionInput(
        limitUp: 12,
        limitDown: 45,
        maxBoards: 2,
        boardCount2Plus: 3,
        advance: 900,
        decline: 4300,
        amountYi: 12000,
        prevAmountYi: 15000,
        indexChangePct: -2.4,
      ),
    );
    expect(c.phase, EmotionPhase.ice);
    expect(c.phase.positionHint, '0-1 成');
    expect(c.canOpenNew, isFalse);
  });

  test('退潮：涨停少、跌停多、连板断、量能萎缩', () {
    final c = EmotionCycle.judge(
      const EmotionInput(
        limitUp: 20,
        limitDown: 30,
        maxBoards: 3,
        boardCount2Plus: 5,
        advance: 1500,
        decline: 3400,
        amountYi: 13000,
        prevAmountYi: 17000,
        indexChangePct: -1.0,
      ),
    );
    expect(c.phase, anyOf(EmotionPhase.ebb, EmotionPhase.ice));
    expect(c.reduceOnly, isTrue);
  });

  test('修复：跌停收敛、首板增多、高度回升', () {
    final c = EmotionCycle.judge(
      const EmotionInput(
        limitUp: 45,
        limitDown: 8,
        maxBoards: 3,
        boardCount2Plus: 10,
        advance: 2700,
        decline: 2100,
        amountYi: 16500,
        prevAmountYi: 15800,
        indexChangePct: 0.4,
      ),
    );
    expect(c.phase, anyOf(EmotionPhase.repair, EmotionPhase.ferment));
    expect(c.phase.minPosition, lessThanOrEqualTo(5));
  });

  test('涨停多但跌停也多：必须给出分化警告', () {
    final c = EmotionCycle.judge(
      const EmotionInput(limitUp: 80, limitDown: 20, maxBoards: 5, advance: 3000, decline: 2000),
    );
    expect(c.warnings.join(), contains('分化严重'));
  });

  test('全空输入：不崩溃，返回默认阶段且说明没数据', () {
    final c = EmotionCycle.judge(const EmotionInput());
    expect(c.reasons.join(), contains('没有取到'));
    expect(c.phase, EmotionPhase.ferment);
  });

  test('部分字段缺失：只按拿到的维度判，不按 0 计', () {
    // 只有涨跌家数，且极度偏向上涨
    final c = EmotionCycle.judge(const EmotionInput(advance: 4200, decline: 800));
    expect(c.phase, anyOf(EmotionPhase.ferment, EmotionPhase.climax));
    expect(c.dimensions.containsKey('涨跌家数'), isTrue);
    expect(c.dimensions.containsKey('成交额环比'), isFalse);
  });

  test('阶段仓位区间自洽', () {
    for (final p in EmotionPhase.values) {
      expect(p.minPosition, lessThanOrEqualTo(p.maxPosition), reason: '${p.label} 仓位区间反了');
      expect(p.minPosition, greaterThanOrEqualTo(0));
      expect(p.maxPosition, lessThanOrEqualTo(10));
    }
  });

  test('toJson 字段完整', () {
    final j = EmotionCycle.judge(const EmotionInput(limitUp: 60, limitDown: 6, advance: 3000, decline: 1800)).toJson();
    expect(j['phase'], isA<String>());
    expect(j['phase_label'], isA<String>());
    expect(j['position'], isA<String>());
    expect(j['can_open_new'], isA<bool>());
    expect(j['reduce_only'], isA<bool>());
    expect(j['reasons'], isA<List<dynamic>>());
    expect(j['dimensions'], isA<Map<String, dynamic>>());
  });
}
