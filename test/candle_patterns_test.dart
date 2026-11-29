import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/candle_patterns.dart';
import 'package:mewhub/stock/chanlun.dart';

/// 蜡烛图形态识别回归测试。
///
/// 每条用例都是**手工构造的确定形态**：数字能心算，判错就一定是代码错了。
/// 不做「随便喂一段真实行情看有没有输出」这种测试——那只能证明不崩。
void main() {
  List<Bar> bars(List<List<double>> rows, {double vol = 1000}) => [
    for (var i = 0; i < rows.length; i++)
      Bar(
        rows[i][0],
        rows[i][1],
        rows[i][2],
        rows[i][3],
        v: rows[i].length > 4 ? rows[i][4] : vol,
        t: '2026110${i + 1}',
      ),
  ];

  test('看涨吞没：前阴被今阳实体完全包住', () {
    // 补足 5 根，避免 scan 的早退
    final input = <Bar>[
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261101'),
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261102'),
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261103'),
      Bar(10.0, 10.1, 9.6, 9.7, v: 1000, t: '20261104'),
      Bar(9.65, 10.1, 9.6, 10.05, v: 1200, t: '20261105'),
    ];
    final out = CandlePatterns.scan(input);
    expect(out.map((e) => e.name), contains('看涨吞没'));
    final p = out.firstWhere((e) => e.name == '看涨吞没');
    expect(p.bias, CandleBias.bull);
    expect(p.bars, 2);
    // 支撑取前低与今低中更低的那个
    expect(p.keyLow, closeTo(9.6, 1e-9));
  });

  test('看跌吞没：前阳被今阴实体完全包住', () {
    final input = <Bar>[
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261101'),
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261102'),
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261103'),
      Bar(9.9, 10.4, 9.85, 10.3, v: 1000, t: '20261104'),
      Bar(10.35, 10.4, 9.8, 9.85, v: 1200, t: '20261105'),
    ];
    final out = CandlePatterns.scan(input);
    expect(out.map((e) => e.name), contains('看跌吞没'));
  });

  test('锤子线：下跌途中下影 ≥ 实体两倍', () {
    final input = <Bar>[
      Bar(11, 11.1, 10.8, 10.9, v: 1000, t: '20261101'),
      Bar(10.9, 11.0, 10.6, 10.7, v: 1000, t: '20261102'),
      Bar(10.7, 10.8, 10.4, 10.5, v: 1000, t: '20261103'),
      Bar(10.5, 10.6, 10.2, 10.3, v: 1000, t: '20261104'),
      // 实体 0.05，下影 0.25，上影 0
      Bar(10.25, 10.30, 10.0, 10.30, v: 1500, t: '20261105'),
    ];
    final out = CandlePatterns.scan(input);
    expect(out.map((e) => e.name), contains('锤子线'));
    final p = out.firstWhere((e) => e.name == '锤子线');
    expect(p.bias, CandleBias.bull);
    expect(p.keyLow, closeTo(10.0, 1e-9));
  });

  test('早晨之星：长阴 → 小实体 → 阳线站上前阴中点', () {
    final input = <Bar>[
      Bar(11, 11.1, 10.9, 11.0, v: 1000, t: '20261101'),
      Bar(11.0, 11.1, 10.6, 10.7, v: 1000, t: '20261102'),
      Bar(10.7, 10.8, 10.4, 10.5, v: 1000, t: '20261103'),
      // 长阴 10.5 → 10.0
      Bar(10.5, 10.55, 9.95, 10.0, v: 1800, t: '20261104'),
      // 小实体
      Bar(9.98, 10.05, 9.9, 10.0, v: 900, t: '20261105'),
      // 阳线收 10.4 > 前阴中点 10.25
      Bar(10.05, 10.45, 10.0, 10.4, v: 2000, t: '20261106'),
    ];
    final out = CandlePatterns.scan(input);
    expect(out.map((e) => e.name), contains('早晨之星'));
  });

  test('红三兵：三连阳逐根抬高', () {
    final input = <Bar>[
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261101'),
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261102'),
      Bar(10.0, 10.3, 9.95, 10.2, v: 1200, t: '20261103'),
      Bar(10.2, 10.5, 10.15, 10.4, v: 1300, t: '20261104'),
      Bar(10.4, 10.7, 10.35, 10.6, v: 1400, t: '20261105'),
    ];
    final out = CandlePatterns.scan(input);
    expect(out.map((e) => e.name), contains('红三兵'));
    final p = out.firstWhere((e) => e.name == '红三兵');
    expect(p.bars, 3);
    expect(p.keyLow, closeTo(9.95, 1e-9));
  });

  test('十字星：实体 ≤ 振幅 10%', () {
    // scan 要求至少 5 根
    final input = <Bar>[
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261101'),
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261102'),
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261103'),
      Bar(10, 10.1, 9.9, 10, v: 1000, t: '20261104'),
      Bar(10, 10.5, 9.5, 10.0, v: 1000, t: '20261105'),
    ];
    final out = CandlePatterns.scan(input);
    expect(out.map((e) => e.name), contains('十字星'));
    final p = out.firstWhere((e) => e.name == '十字星');
    expect(p.bias, CandleBias.neutral);
  });

  test('形态数量上限：maxCount 生效且取最近的', () {
    final rows = <List<double>>[];
    for (var i = 0; i < 40; i++) {
      // 每两根一组制造吞没，保证数量远超上限
      rows.add([10.0, 10.3, 9.9, 10.2]);
      rows.add([10.25, 10.4, 9.8, 9.85]);
    }
    final out = CandlePatterns.scan(bars(rows), maxCount: 3);
    expect(out.length, lessThanOrEqualTo(3));
    expect(out.last.idx, greaterThan(out.first.idx));
  });

  test('退化输入：空 / 单根 / 平盘不抛异常', () {
    expect(CandlePatterns.scan(const []), isEmpty);
    expect(CandlePatterns.scan([Bar(10, 10, 10, 10, v: 0, t: 'd0')]), isEmpty);
    final flat = [for (var i = 0; i < 30; i++) Bar(10, 10, 10, 10, v: 100, t: 'd$i')];
    expect(CandlePatterns.scan(flat), isEmpty);
  });
}
