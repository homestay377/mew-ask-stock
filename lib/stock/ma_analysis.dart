/// 均线形态分析。
///
/// ## 为什么单独一层
///
/// 图上早就画了 MA5/10/20/60，但那只是几条线，没有「读法」。
/// 缠论讲结构与力度，均线讲趋势与成本，两者是不同维度——
/// 用户明确要「通过缠论、均线等不同形态来分析」，所以这里把均线也解析成可读的结论。
///
/// ## 只输出事实与形态，不输出买卖结论
/// 排列关系、金叉死叉、粘合、年线位置、乖离率——都是可复算的客观形态。
/// 「能不能买」由 AI/用户判断。
library;

import 'chanlun.dart';

/// 一条均线的当前状态。
class MaPoint {
  MaPoint({
    required this.period,
    required this.value,
    required this.priceVsPct,
    required this.slopePct,
  });

  /// 周期，如 5 / 10 / 20 / 60 / 120 / 250。
  final int period;

  /// 当前均线值。
  final double? value;

  /// 现价相对该均线的偏离（%）。正数=价格在均线上方。
  final double? priceVsPct;

  /// 最近 5 根该均线的斜率（%）。判断方向用。
  final double? slopePct;

  Map<String, dynamic> toJson() => {
    'ma': period,
    'value': value == null ? null : double.parse(value!.toStringAsFixed(2)),
    'price_vs_pct': priceVsPct == null ? null : double.parse(priceVsPct!.toStringAsFixed(2)),
    'slope_5bar_pct': slopePct == null ? null : double.parse(slopePct!.toStringAsFixed(2)),
  };
}

/// 均线分析结果。
class MaAnalysis {
  MaAnalysis({
    required this.points,
    required this.alignment,
    required this.crosses,
    required this.clustered,
    required this.clusterRangePct,
    required this.aboveYearLine,
    required this.biasPct,
    this.note,
  });

  final List<MaPoint> points;

  /// `多头排列` / `空头排列` / `交织` / `数据不足`
  final String alignment;

  /// 最近出现的金叉/死叉（最多 3 条），如 `MA5 上穿 MA10（3 根前）`。
  final List<String> crosses;

  /// 短中期均线是否粘合（5/10/20 极差小于 2%）。
  final bool clustered;

  /// 粘合时这组均线的极差（%）。
  final double? clusterRangePct;

  /// 现价是否在年线（MA250）上方。null = 没有足够数据。
  final bool? aboveYearLine;

  /// 现价相对 MA20 的乖离率（%）。
  final double? biasPct;

  final String? note;

  Map<String, dynamic> toJson() => {
    'points': [for (final p in points) p.toJson()],
    'alignment': alignment,
    'crosses': crosses,
    if (clustered) 'clustered': true,
    if (clusterRangePct != null) 'cluster_range_pct': double.parse(clusterRangePct!.toStringAsFixed(2)),
    if (aboveYearLine != null) 'above_year_line': aboveYearLine,
    if (biasPct != null) 'bias_20_pct': double.parse(biasPct!.toStringAsFixed(2)),
    if (note != null) 'note': note,
  };
}

class MaAnalyzer {
  MaAnalyzer._();

  static const periods = [5, 10, 20, 60, 120, 250];

  /// 均线粘合判定阈值：5/10/20 三线极差小于这个百分比。
  static const clusterTolerance = 2.0;

  static MaAnalysis analyze(List<Bar> bars) {
    if (bars.length < 20) {
      return MaAnalysis(
        points: const [],
        alignment: '数据不足',
        crosses: const [],
        clustered: false,
        clusterRangePct: null,
        aboveYearLine: null,
        biasPct: null,
        note: 'K 线不足 20 根，无法计算均线',
      );
    }

    final closes = [for (final b in bars) b.c];
    final last = closes.last;

    double? maAt(int period, int endExclusive) {
      if (endExclusive < period) return null;
      var sum = 0.0;
      for (var i = endExclusive - period; i < endExclusive; i++) {
        sum += closes[i];
      }
      return sum / period;
    }

    final points = <MaPoint>[];
    for (final p in periods) {
      final v = maAt(p, closes.length);
      final prev5 = maAt(p, closes.length - 5);
      double? slope;
      if (v != null && prev5 != null && prev5 != 0) {
        slope = (v - prev5) / prev5 * 100;
      }
      points.add(
        MaPoint(
          period: p,
          value: v,
          priceVsPct: (v != null && v != 0) ? (last - v) / v * 100 : null,
          slopePct: slope,
        ),
      );
    }

    double? valOf(int p) {
      for (final x in points) {
        if (x.period == p) return x.value;
      }
      return null;
    }

    // 排列：MA5 > MA10 > MA20 且 MA20 向上 → 多头；反向 → 空头
    final m5 = valOf(5);
    final m10 = valOf(10);
    final m20 = valOf(20);
    var alignment = '交织';
    if (m5 != null && m10 != null && m20 != null) {
      if (m5 > m10 && m10 > m20) {
        alignment = '多头排列';
      } else if (m5 < m10 && m10 < m20) {
        alignment = '空头排列';
      }
    }

    // 金叉死叉：最近 10 根内 MA5 与 MA10 的穿越
    final crosses = <String>[];
    for (var back = 1; back <= 10 && crosses.length < 3; back++) {
      final end = closes.length - back;
      if (end - 10 < 0) break;
      final a1 = maAt(5, end);
      final b1 = maAt(10, end);
      final a0 = maAt(5, end - 1);
      final b0 = maAt(10, end - 1);
      if (a1 == null || b1 == null || a0 == null || b0 == null) continue;
      if (a0 <= b0 && a1 > b1) crosses.add('MA5 上穿 MA10（$back 根前，金叉）');
      if (a0 >= b0 && a1 < b1) crosses.add('MA5 下穿 MA10（$back 根前，死叉）');
    }

    // 粘合：5/10/20 极差
    double? clusterRange;
    var clustered = false;
    if (m5 != null && m10 != null && m20 != null) {
      final lo = [m5, m10, m20].reduce((a, b) => a < b ? a : b);
      final hi = [m5, m10, m20].reduce((a, b) => a > b ? a : b);
      if (lo > 0) {
        clusterRange = (hi - lo) / lo * 100;
        clustered = clusterRange < clusterTolerance;
      }
    }

    final year = valOf(250);
    final bool? aboveYear = year == null ? null : last > year;
    final bias = (m20 != null && m20 != 0) ? (last - m20) / m20 * 100 : null;

    String? note;
    if (year == null) {
      note = 'K 线不足 250 根，没有年线';
    }

    return MaAnalysis(
      points: points,
      alignment: alignment,
      crosses: crosses,
      clustered: clustered,
      clusterRangePct: clusterRange,
      aboveYearLine: aboveYear,
      biasPct: bias,
      note: note,
    );
  }
}

/// 渲染成给模型读的中文块。只给形态与数字，不给买卖结论。
String renderMa(MaAnalysis a) {
  if (a.points.isEmpty) return '';
  final b = StringBuffer();
  b.writeln('【均线形态】');

  final parts = <String>[];
  for (final p in a.points) {
    if (p.value == null) continue;
    final vs = p.priceVsPct == null ? '' : '（现价${p.priceVsPct! >= 0 ? '上' : '下'}方${p.priceVsPct!.abs().toStringAsFixed(1)}%）';
    parts.add('MA${p.period} ${p.value!.toStringAsFixed(2)}$vs');
  }
  if (parts.isNotEmpty) b.writeln(parts.join(' · '));

  final facts = <String>[];
  facts.add('排列：${a.alignment}');
  if (a.aboveYearLine != null) facts.add(a.aboveYearLine! ? '站上年线' : '在年线下方');
  if (a.biasPct != null) facts.add('MA20 乖离 ${a.biasPct!.toStringAsFixed(1)}%');
  if (a.clustered && a.clusterRangePct != null) {
    facts.add('5/10/20 粘合（极差 ${a.clusterRangePct!.toStringAsFixed(1)}%，方向待选择）');
  }
  b.writeln(facts.join(' · '));

  if (a.crosses.isNotEmpty) {
    b.writeln('近期穿越：${a.crosses.join('；')}');
  }
  if (a.note != null) b.writeln('说明：${a.note}');
  return b.toString().trimRight();
}
