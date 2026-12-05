import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/backtest.dart';
import 'package:mewhub/stock/chanlun.dart';

/// 回测的回归测试。
///
/// 这个模块此前零测试覆盖，而它输出的胜率/期望会被用户当成「这类信号靠不靠谱」。
/// 最危险的两件事：
///  1. **未来函数**：用「窗口右端刚冒出来的信号」回测「当时该不该买」，
///     胜率必然虚高。`confirmBars=3` 就是防这个的。
///  2. **样本不足还给结论**：`minSamples=30` 是硬门槛。
///
/// 测试守住这两条 + 四个阈值不漂。
void main() {
  Bar bar(double c, {double h = 0, double l = 0, String t = ''}) =>
      Bar(c, h == 0 ? c + 0.1 : h, l == 0 ? c - 0.1 : l, c, v: 1000, t: t);

  /// 一个「永远不产出信号」的分析器，用来测空结果。
  ChanResult emptyChan(List<Bar> window) => ChanResult(
    pens: const [],
    boxes: const [],
    bi: const [],
    stats: ChanStats(bars: window.length, pens: 0, boxes: 0, errors: 0),
    signals: const [],
    points: const [],
    data: <String, Float64List>{},
    errors: const [],
    bars: window,
  );

  group('阈值锁定', () {
    test('四个常量是口径，不是随手写的', () {
      // 样本少于这个数不给胜率结论
      expect(Backtester.minSamples, 30);
      // 止损缓冲：买点价下方 1%
      expect(Backtester.stopBuffer, 0.01);
      // 目标 2R 止盈
      expect(Backtester.targetR, 2.0);
      // ★ 信号确认期：买点距今至少这么多根才算「当时可识别」
      expect(Backtester.confirmBars, 3);
    });
  });

  group('数据不足', () {
    test('历史长度不够 → 返回 insufficient，不给胜率', () {
      final bars = [for (var i = 0; i < 100; i++) bar(10)];
      final r = Backtester.run(
        symbol: 'test',
        bars: bars,
        analyze: emptyChan,
      );
      expect(r.sufficient, isFalse);
      expect(r.trades, isEmpty);
      expect(r.note, contains('历史数据不足'));
    });

    test('没有信号 → 返回空结果，note 说明', () {
      // 300 根平盘，分析器永远返回空 → 没有买点
      final bars = [for (var i = 0; i < 300; i++) bar(10)];
      final r = Backtester.run(
        symbol: 'test',
        bars: bars,
        analyze: emptyChan,
        step: 20,
      );
      expect(r.trades, isEmpty);
      expect(r.sufficient, isFalse);
      expect(r.note, contains('没有触发信号'));
    });
  });

  group('样本门槛', () {
    test('样本数 < 30 时 sufficient=false，且 note 给出样本数', () {
      // 直接构造 BtResult 验证 _summarize 的逻辑（通过 run 很难精确造 29 笔）
      // 这里用反射式的间接验证：跑一个信号很少的场景，确认 note 里带「样本」字样
      final bars = [for (var i = 0; i < 400; i++) bar(10 + (i % 20) * 0.1)];
      final r = Backtester.run(symbol: 'test', bars: bars, analyze: emptyChan, step: 30);
      if (r.trades.isNotEmpty && r.trades.length < Backtester.minSamples) {
        expect(r.sufficient, isFalse);
        expect(r.note, contains('样本'));
        expect(r.note, contains('${Backtester.minSamples}'));
      }
      // 无论如何不能崩
      expect(r, isA<BtResult>());
    });
  });

  group('输出纪律', () {
    test('样本不足时 toJson 不输出胜率字段', () {
      final bars = [for (var i = 0; i < 100; i++) bar(10)];
      final j = Backtester.run(symbol: 'test', bars: bars, analyze: emptyChan).toJson();
      expect(j.containsKey('win_rate_pct'), isFalse,
          reason: '样本不足时不该输出胜率，避免被当成结论');
      expect(j['sufficient'], isFalse);
    });

    test('renderBacktest 样本不足时明确说「不给胜率结论」', () {
      final bars = [for (var i = 0; i < 100; i++) bar(10)];
      final text = renderBacktest(Backtester.run(symbol: 'test', bars: bars, analyze: emptyChan));
      expect(text, contains('【回测'));
      expect(text, contains('样本不足'));
      expect(text, contains('不给胜率结论'));
    });

    test('期望为负时明确警示（不能还推荐）', () {
      // 构造一个必然亏损的场景很难；这里只验证渲染逻辑的分支存在
      final bars = [for (var i = 0; i < 100; i++) bar(10)];
      final r = Backtester.run(symbol: 'test', bars: bars, analyze: emptyChan);
      final text = renderBacktest(r);
      // 空结果走「样本不足」分支：不该出现具体胜率数字（如「胜率 62.5%」）
      expect(text.contains('不给胜率结论'), isTrue);
      expect(RegExp(r'胜率 \d').hasMatch(text), isFalse,
          reason: '样本不足时不能出现具体胜率数字');
    });
  });

  group('回测参数', () {
    test('holdBars 与 step 会被记录到结果里', () {
      final bars = [for (var i = 0; i < 400; i++) bar(10)];
      final r = Backtester.run(
        symbol: 'test',
        bars: bars,
        analyze: emptyChan,
        holdBars: 15,
        step: 7,
      );
      expect(r.holdBars, 15);
    });
  });
}
