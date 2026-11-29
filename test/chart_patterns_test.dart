import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/chart_patterns.dart';

/// 典型形态识别回归测试。
///
/// 笔（[Bi]）直接手工构造：形态层只做几何匹配，不自己找转折点，
/// 所以喂进去的笔就是「公式已经画好的那几条」，测起来是确定的。
void main() {
  Bi bi(int from, int to, double fp, double tp, String dir) => Bi(
    from: from,
    to: to,
    fromPrice: fp,
    toPrice: tp,
    dir: dir,
    fromType: dir == 'up' ? '底' : '顶',
    toType: dir == 'up' ? '顶' : '底',
    len: to - from,
  );

  /// 造一段价格序列，最后一根收盘为 [close]。
  List<Bar> bars(int n, double close) => [
    for (var i = 0; i < n; i++)
      Bar(close, close + 0.1, close - 0.1, i == n - 1 ? close : close - 0.05, v: 1000, t: '20261101'),
  ];

  test('双底：两个低点相差 1% 以内，收盘越过颈线判已突破', () {
    final b = [
      bi(0, 5, 12, 10, 'down'),
      bi(5, 10, 10, 12, 'up'),
      bi(10, 15, 12, 10.1, 'down'),
      bi(15, 20, 10.1, 13, 'up'),
    ];
    final out = ChartPatterns.scan(bars(25, 13.0), b);
    final p = out.firstWhere((e) => e.name == '双底');
    expect(p.bias, PatternBias.bull);
    expect(p.state, '已突破');
    expect(p.neckline, closeTo(12, 1e-9));
    expect(p.keyLow, closeTo(10, 1e-9));
    // 量度目标 = 颈线 + 形态高度
    expect(p.target, closeTo(14, 1e-9));
  });

  test('双底：收盘跌破两个低点后判已失效，不输出', () {
    final b = [
      bi(0, 5, 12, 10, 'down'),
      bi(5, 10, 10, 12, 'up'),
      bi(10, 15, 12, 10.1, 'down'),
      bi(15, 20, 10.1, 13, 'up'),
    ];
    final out = ChartPatterns.scan(bars(25, 9.5), b);
    expect(out.map((e) => e.name), isNot(contains('双底')));
  });

  test('双顶：两个高点相差 1% 以内，收盘跌破颈线判已突破', () {
    final b = [
      bi(0, 5, 10, 12, 'up'),
      bi(5, 10, 12, 10, 'down'),
      bi(10, 15, 10, 11.9, 'up'),
      bi(15, 20, 11.9, 9.5, 'down'),
    ];
    final out = ChartPatterns.scan(bars(25, 9.0), b);
    final p = out.firstWhere((e) => e.name == '双顶');
    expect(p.bias, PatternBias.bear);
    expect(p.state, '已突破');
    expect(p.neckline, closeTo(10, 1e-9));
    expect(p.target, closeTo(8, 1e-9));
  });

  test('头肩底：中间低点最低，两肩接近', () {
    final b = [
      bi(0, 4, 12, 10.0, 'down'),
      bi(4, 8, 10.0, 11.8, 'up'),
      bi(8, 12, 11.8, 9.0, 'down'),
      bi(12, 16, 9.0, 11.9, 'up'),
      bi(16, 20, 11.9, 10.1, 'down'),
    ];
    final out = ChartPatterns.scan(bars(25, 12.5), b);
    final p = out.firstWhere((e) => e.name == '头肩底');
    expect(p.state, '已突破');
    expect(p.keyLow, closeTo(9.0, 1e-9));
    expect(p.neckline, closeTo((11.8 + 11.9) / 2, 1e-6));
  });

  test('上升三角：高点持平、低点抬高', () {
    final b = [
      bi(0, 4, 10.0, 12.0, 'up'),
      bi(4, 8, 12.0, 10.5, 'down'),
      bi(8, 12, 10.5, 12.05, 'up'),
      bi(12, 16, 12.05, 11.0, 'down'),
      bi(16, 20, 11.0, 12.02, 'up'),
      bi(20, 24, 12.02, 11.5, 'down'),
    ];
    final out = ChartPatterns.scan(bars(30, 12.1), b);
    final p = out.firstWhere((e) => e.name == '上升三角');
    expect(p.bias, PatternBias.bull);
    expect(p.state, '已突破');
  });

  test('箱体：振幅 12% 以内、上下沿各被碰多次', () {
    final b = [
      bi(0, 4, 10.2, 10.9, 'up'),
      bi(4, 8, 10.9, 10.1, 'down'),
      bi(8, 12, 10.1, 10.95, 'up'),
      bi(12, 16, 10.95, 10.15, 'down'),
    ];
    final out = ChartPatterns.scan(bars(20, 10.5), b);
    final p = out.firstWhere((e) => e.name == '箱体');
    expect(p.state, '形成中');
    expect(p.neckline, closeTo(10.95, 1e-9));
    expect(p.keyLow, closeTo(10.1, 1e-9));
  });

  test('向上缺口：未回补时保留为支撑', () {
    final input = <Bar>[
      for (var i = 0; i < 28; i++) Bar(10, 10.2, 9.9, 10.1, v: 1000, t: '20261101'),
      Bar(10.1, 10.4, 10.05, 10.3, v: 1200, t: '20261102'),
      // 今低 10.6 > 昨高 10.4，缺口 1.9%
      Bar(10.7, 11.0, 10.6, 10.9, v: 1500, t: '20261103'),
      Bar(10.9, 11.2, 10.8, 11.1, v: 1500, t: '20261104'),
    ];
    final out = ChartPatterns.scan(input, const []);
    final g = out.firstWhere((e) => e.name == '向上缺口');
    expect(g.bias, PatternBias.bull);
    expect(g.state, '形成中');
    expect(g.keyLow, closeTo(10.4, 1e-9));
    expect(g.keyHigh, closeTo(10.6, 1e-9));
  });

  test('缺口回补后标记为已失效，不输出', () {
    final input = <Bar>[
      for (var i = 0; i < 28; i++) Bar(10, 10.2, 9.9, 10.1, v: 1000, t: '20261101'),
      Bar(10.1, 10.4, 10.05, 10.3, v: 1200, t: '20261102'),
      Bar(10.7, 11.0, 10.6, 10.9, v: 1500, t: '20261103'),
      // 回补：最低跌回 10.1 < 缺口下沿 10.2
      Bar(10.9, 11.0, 10.1, 10.15, v: 1500, t: '20261104'),
    ];
    final out = ChartPatterns.scan(input, const []);
    expect(out.map((e) => e.name), isNot(contains('向上缺口')));
  });

  test('退化输入：笔不足 / 空 K 线都不抛异常', () {
    expect(ChartPatterns.scan(const [], const []), isEmpty);
    expect(ChartPatterns.scan(bars(25, 10.0), const []), isEmpty);
    final one = [bi(0, 5, 10, 12, 'up')];
    expect(ChartPatterns.scan(bars(25, 10.0), one), isEmpty);
  });
}
