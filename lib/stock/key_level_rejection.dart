/// 关键位长上影（冲高回落）识别。
///
/// ## 用户口径
///
/// 「如果是在重要的压力位或重要均线出现了长上影线，则要特别小心是可能是下跌的前兆」
///
/// 这是**位置 + 形态**的组合判据，不是单纯的 K 线形态：
///  - 单独的射击之星/倒锤子（上影 ≥ 实体×2）已经由 candle_patterns 覆盖
///  - 这里多问一句：这根上影线**打在了什么位置**？
///
/// ## 判「重要」的四类位置
///  1. 关键均线：MA20 / MA60 / MA120 / MA250（收盘价在上影区间内穿过）
///  2. 中枢上沿 ZG（缠论压力）
///  3. 前高：最近 N 根的最高价
///  4. 整数关口（仅提示，不作主判据）
///
/// ## 纪律
/// 只输出「在哪条关键位上出现了多长的上影」，不给「一定会跌」的结论。
/// 下跌前兆是概率提示，不是断言——这一点必须写进输出。
library;

import 'chanlun.dart';
import 'ma_analysis.dart';

/// 一次关键位长上影事件。
class KeyRejection {
  KeyRejection({
    required this.idx,
    required this.date,
    required this.high,
    required this.close,
    required this.upperShadowPct,
    required this.levels,
    required this.severity,
  });

  /// 在原始 K 线序列中的索引。
  final int idx;
  final String date;
  final double high;
  final double close;

  /// 上影线占整根振幅的百分比。
  final double upperShadowPct;

  /// 命中的关键位，如 `MA20 42.50` / `中枢上沿 ZG 43.10` / `前高 44.00`。
  final List<String> levels;

  /// `强` / `中`。强 = 命中 2 个以上关键位，或上影占比 ≥ 60%。
  final String severity;

  Map<String, dynamic> toJson() => {
    'idx': idx,
    'date': date,
    'high': double.parse(high.toStringAsFixed(2)),
    'close': double.parse(close.toStringAsFixed(2)),
    'upper_shadow_pct': double.parse(upperShadowPct.toStringAsFixed(1)),
    'levels': levels,
    'severity': severity,
    'note': '关键位长上影是下跌前兆的概率提示，不是断言；需结合结构与量能看',
  };
}

class KeyLevelRejection {
  KeyLevelRejection._();

  /// 上影线至少占振幅的多少，才算「长上影」。
  static const minShadowRatio = 0.45;

  /// 只看最近多少根内的信号（太久远的没有交易价值）。
  static const lookback = 10;

  /// 关键位命中容差：价格与关键位的距离在振幅的这个比例内算命中。
  static const levelTolerance = 0.25;

  /// [boxes] 传公式算出的中枢（ChanBox），用于 ZG 压力判定。
  static List<KeyRejection> scan(
    List<Bar> bars, {
    List<ChanBox> boxes = const [],
  }) {
    if (bars.length < 20) return const [];

    final ma = MaAnalyzer.analyze(bars);
    // 关键均线值（只在有值的周期上判）
    final maLevels = <String, double>{};
    for (final p in ma.points) {
      if (p.value == null) continue;
      if (p.period == 20 || p.period == 60 || p.period == 120 || p.period == 250) {
        maLevels['MA${p.period}'] = p.value!;
      }
    }

    final n = bars.length;
    final from = n - lookback < 1 ? 1 : n - lookback;
    final out = <KeyRejection>[];

    for (var i = from; i < n; i++) {
      final b = bars[i];
      final range = b.h - b.l;
      if (range <= 0) continue; // 一字板没有上影可言

      final bodyTop = b.o > b.c ? b.o : b.c;
      final upper = b.h - bodyTop;
      if (upper <= 0) continue;

      final shadowRatio = upper / range;
      if (shadowRatio < minShadowRatio) continue;

      // 上影区间的价格带：从实体顶到最高
      final zoneLow = bodyTop;
      final zoneHigh = b.h;
      final tol = range * levelTolerance;

      final hits = <String>[];

      // 1) 关键均线：均线值落在上影区间（含容差）内
      for (final e in maLevels.entries) {
        final v = e.value;
        if (v >= zoneLow - tol && v <= zoneHigh + tol) {
          hits.add('${e.key} ${v.toStringAsFixed(2)}');
        }
      }

      // 2) 中枢上沿 ZG：只认已经结束的中枢（避免 BACKSET 未确认的）
      for (final box in boxes) {
        if (box.e > i) continue;
        final zg = box.zg;
        if (zg >= zoneLow - tol && zg <= zoneHigh + tol) {
          hits.add('中枢上沿 ZG ${zg.toStringAsFixed(2)}');
        }
      }

      // 3) 前高：最近 60 根内、本根之前的最高价
      final prevFrom = i - 60 < 0 ? 0 : i - 60;
      var prevHigh = 0.0;
      for (var k = prevFrom; k < i; k++) {
        if (bars[k].h > prevHigh) prevHigh = bars[k].h;
      }
      if (prevHigh > 0 && prevHigh >= zoneLow - tol && prevHigh <= zoneHigh + tol) {
        hits.add('前高 ${prevHigh.toStringAsFixed(2)}');
      }

      if (hits.isEmpty) continue;

      final strong = hits.length >= 2 || shadowRatio >= 0.6;
      out.add(
        KeyRejection(
          idx: i,
          date: b.t,
          high: b.h,
          close: b.c,
          upperShadowPct: shadowRatio * 100,
          levels: hits,
          severity: strong ? '强' : '中',
        ),
      );
    }
    return out;
  }
}

/// 渲染成给模型读的中文块。没有信号返回空串（缺失即沉默）。
String renderKeyRejection(List<KeyRejection> list) {
  if (list.isEmpty) return '';
  final b = StringBuffer();
  b.writeln('【关键位长上影】');
  for (final r in list) {
    b.writeln(
      '  ${r.date} 冲高 ${r.high.toStringAsFixed(2)} 收 ${r.close.toStringAsFixed(2)}'
      ' · 上影占振幅 ${r.upperShadowPct.toStringAsFixed(0)}% · ${r.severity}'
      ' · 打在 ${r.levels.join(' / ')}',
    );
  }
  b.writeln('  说明：关键位长上影是下跌前兆的概率提示，不是断言；要结合结构与量能判断。');
  return b.toString().trimRight();
}
