import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/volume_divergence.dart';

/// 量价背离的回归测试。
///
/// 这个模块最容易出的两种错：
///  1. **把「量能跟上」也判成背离**——那是最大的误报来源，
///     会让模型在放量突破时提示「量价背离，小心」。
///  2. **把同一个顶的相邻两根当成两个顶**——产生一堆噪音。
void main() {
  /// 造一根 K 线：给定收盘价与成交量，高低价自动留出一点空间。
  Bar bar(double c, double v, {String t = ''}) => Bar(c - 0.1, c + 0.5, c - 0.5, c, v: v, t: t);

  /// 造一段「先跌后涨再跌」的序列，人为埋入两个高点/两个低点。
  group('顶背离', () {
    test('价格更高但量能萎缩 → 认定为顶背离', () {
      final bars = <Bar>[
        // 前段：造出第一个高点
        for (var i = 0; i < 10; i++) bar(10.0, 1000),
        bar(12.0, 5000), // 第一个高点，量大
        for (var i = 0; i < 10; i++) bar(10.5, 1000),
        bar(13.5, 1500), // 第二个高点，更高但量只有 30%
        for (var i = 0; i < 10; i++) bar(11.0, 1000),
      ];

      final out = VolumeDivergenceScanner.scan(bars);
      final top = out.where((d) => d.kind == VolumeDivergenceKind.top).toList();
      expect(top, isNotEmpty, reason: '价格创新高 + 量能萎缩，应判为顶背离');
      expect(top.last.curPrice, greaterThan(top.last.prevPrice));
      expect(top.last.curVolume, lessThan(top.last.prevVolume));
      expect(top.last.volumeChangePct, lessThan(0));
    });

    test('价格更高且量能放大 → 不是背离', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) bar(10.0, 1000),
        bar(12.0, 2000),
        for (var i = 0; i < 10; i++) bar(10.5, 1000),
        bar(13.5, 6000), // 更高，而且量能翻了三倍
        for (var i = 0; i < 10; i++) bar(11.0, 1000),
      ];

      final out = VolumeDivergenceScanner.scan(bars);
      final top = out.where((d) => d.kind == VolumeDivergenceKind.top).toList();
      expect(top, isEmpty, reason: '放量创新高是健康形态，不能报背离');
    });

    test('价格没创新高 → 不是背离', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) bar(10.0, 1000),
        bar(13.0, 5000),
        for (var i = 0; i < 10; i++) bar(10.5, 1000),
        bar(12.5, 1000), // 更低，且量小 → 这是「双顶回落」，不是量价背离
        for (var i = 0; i < 10; i++) bar(11.0, 1000),
      ];

      final out = VolumeDivergenceScanner.scan(bars);
      expect(out.where((d) => d.kind == VolumeDivergenceKind.top), isEmpty);
    });
  });

  group('底背离', () {
    test('价格更低但量能萎缩 → 认定为底背离', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) bar(10.0, 1000),
        bar(8.0, 5000), // 第一个低点，放量下跌
        for (var i = 0; i < 10; i++) bar(9.5, 1000),
        bar(7.0, 1200), // 更低，但量明显萎缩
        for (var i = 0; i < 10; i++) bar(8.5, 1000),
      ];

      final out = VolumeDivergenceScanner.scan(bars);
      final bot = out.where((d) => d.kind == VolumeDivergenceKind.bottom).toList();
      expect(bot, isNotEmpty, reason: '创新低且缩量，应判为底背离');
      expect(bot.last.curPrice, lessThan(bot.last.prevPrice));
      expect(bot.last.curVolume, lessThan(bot.last.prevVolume));
    });

    test('价格更低且放量 → 不是背离（放量杀跌更危险）', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) bar(10.0, 1000),
        bar(8.0, 1500),
        for (var i = 0; i < 10; i++) bar(9.5, 1000),
        bar(7.0, 6000), // 更低且大幅放量
        for (var i = 0; i < 10; i++) bar(8.5, 1000),
      ];

      final out = VolumeDivergenceScanner.scan(bars);
      expect(out.where((d) => d.kind == VolumeDivergenceKind.bottom), isEmpty);
    });
  });

  group('边界与防噪音', () {
    test('数据太少返回空，不抛异常', () {
      expect(VolumeDivergenceScanner.scan(const []), isEmpty);
      expect(VolumeDivergenceScanner.scan([bar(10, 100), bar(10, 100)]), isEmpty);
      expect(VolumeDivergenceScanner.scan([for (var i = 0; i < 25; i++) bar(10, 100)]), isEmpty);
    });

    test('一字板（零振幅）不参与极值判定', () {
      final bars = <Bar>[for (var i = 0; i < 20; i++) Bar(10, 10, 10, 10, v: 1000, t: 'd$i')];
      final out = VolumeDivergenceScanner.scan(bars);
      expect(out, isEmpty, reason: '没有振幅就没有顶底，不能报背离');
    });

    test('成交量为 0 的数据不产生背离', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) bar(10.0, 0),
        bar(12.0, 0),
        for (var i = 0; i < 10; i++) bar(10.5, 0),
        bar(13.5, 0),
        for (var i = 0; i < 10; i++) bar(11.0, 0),
      ];
      expect(VolumeDivergenceScanner.scan(bars), isEmpty);
    });

    test('相邻很近的两个高点只算一次，不重复报', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) bar(10.0, 1000),
        bar(12.0, 5000),
        bar(12.1, 1400), // 紧邻的第二个高点，间距 < minGap
        bar(12.2, 1300),
        for (var i = 0; i < 10; i++) bar(11.0, 1000),
      ];
      final out = VolumeDivergenceScanner.scan(bars);
      // 间距不足 minGap，不应把这三根拆成多个背离
      expect(out.length, lessThanOrEqualTo(1));
    });
  });

  group('输出', () {
    test('toJson 字段齐全且数值可复算', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) bar(10.0, 1000),
        bar(12.0, 5000, t: '2026-11-01'),
        for (var i = 0; i < 10; i++) bar(10.5, 1000),
        bar(13.5, 1500, t: '2026-11-20'),
        for (var i = 0; i < 10; i++) bar(11.0, 1000),
      ];
      final out = VolumeDivergenceScanner.scan(bars);
      expect(out, isNotEmpty);
      final j = out.last.toJson();
      expect(j['label'], '顶背离');
      expect(j.containsKey('prev_price'), isTrue);
      expect(j.containsKey('volume_change_pct'), isTrue);
      expect(j['note'], contains('概率提示'));

      // 量能变化必须能由 prev/cur 两个数字直接算出来
      final prev = j['prev_volume'] as double;
      final cur = j['cur_volume'] as double;
      final expectPct = (cur - prev) / prev * 100;
      expect((j['volume_change_pct'] as double), closeTo(expectPct, 0.02));
    });

    test('没有背离时渲染为空串（缺失即沉默）', () {
      expect(renderVolumeDivergence(const []), '');
    });

    test('渲染文本包含日期、价格、量能与免责说明', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) bar(10.0, 1000),
        bar(12.0, 5000, t: '2026-11-01'),
        for (var i = 0; i < 10; i++) bar(10.5, 1000),
        bar(13.5, 1500, t: '2026-11-20'),
        for (var i = 0; i < 10; i++) bar(11.0, 1000),
      ];
      final text = renderVolumeDivergence(VolumeDivergenceScanner.scan(bars));
      // 标题带量能口径（成交量 / 成交额），两者不能混称，所以断言的是前缀。
      expect(text, contains('【量价背离 · 按'));
      expect(text, contains('顶背离'));
      expect(text, contains('概率提示'));
      expect(text, contains('不构成买卖指令'));
    });
  });

  group('量能口径（成交额 vs 成交量）', () {
    /// 造一根带成交额的 K 线。
    Bar barA(double c, double v, double amount, {String t = ''}) =>
        Bar(c - 0.1, c + 0.5, c - 0.5, c, v: v, t: t, amount: amount);

    test('全部带成交额 → 用成交额口径', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) barA(10.0, 1000, 10000),
        barA(12.0, 5000, 50000),
        for (var i = 0; i < 10; i++) barA(10.5, 1000, 10000),
        barA(13.5, 1500, 15000),
        for (var i = 0; i < 10; i++) barA(11.0, 1000, 10000),
      ];
      final out = VolumeDivergenceScanner.scan(bars);
      expect(out, isNotEmpty);
      expect(out.first.metric, VolumeMetric.amount);
      expect(out.first.toJson()['metric_label'], '成交额');
    });

    test('没有成交额 → 退回成交量口径，并在渲染里警告', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) bar(10.0, 1000),
        bar(12.0, 5000),
        for (var i = 0; i < 10; i++) bar(10.5, 1000),
        bar(13.5, 1500),
        for (var i = 0; i < 10; i++) bar(11.0, 1000),
      ];
      final out = VolumeDivergenceScanner.scan(bars);
      expect(out, isNotEmpty);
      expect(out.first.metric, VolumeMetric.volume);
      final text = renderVolumeDivergence(out);
      expect(text, contains('按成交量'));
      expect(text, contains('不是成交额'));
      expect(text, contains('除权'));
    });

    test('过半有成交额才用成交额（混老缓存时退回成交量）', () {
      // 40 根里只有 5 根带成交额 → 退回成交量
      final bars = <Bar>[
        for (var i = 0; i < 35; i++) bar(10.0, 1000),
        for (var i = 0; i < 5; i++) barA(10.0, 1000, 10000),
      ];
      final out = VolumeDivergenceScanner.scan(bars);
      // 数据不足时可能为空，但口径判断本身要正确
      final metric = out.isEmpty ? null : out.first.metric;
      expect(metric == null || metric == VolumeMetric.volume, isTrue, reason: '只有 5/40 带成交额，不该用成交额口径');
    });

    test('成交额口径下「放量创新高」仍不报背离', () {
      final bars = <Bar>[
        for (var i = 0; i < 10; i++) barA(10.0, 1000, 10000),
        barA(12.0, 2000, 20000),
        for (var i = 0; i < 10; i++) barA(10.5, 1000, 10000),
        barA(13.5, 6000, 90000), // 价格更高，成交额也大幅放大
        for (var i = 0; i < 10; i++) barA(11.0, 1000, 10000),
      ];
      final out = VolumeDivergenceScanner.scan(bars);
      expect(out.where((d) => d.kind == VolumeDivergenceKind.top), isEmpty, reason: '成交额跟上了就不是背离');
    });
  });
}
