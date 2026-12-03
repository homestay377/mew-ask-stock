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
  static List<KeyRejection> scan(List<Bar> bars, {List<ChanBox> boxes = const []}) {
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

/// 均线反压：一段上涨之后 MA5/MA10 拐头向下，价格反抽打到均线过不去。
///
/// ## 用户口径
///
/// 「一段上涨之后均线开始向下，然后出现一个反抽上影线，且上影线打到均线时
///   过不去，出现了被反压的状态。一般是 5 日和 10 日。」
///
/// 与 KeyLevelRejection 的区别：
///  - 那个是「碰到压力位」，可以是上涨途中
///  - 这个是「下跌趋势里的反抽失败」，更凶，因为它是趋势转折后的确认
///
/// ## 四条判据（全部满足）
///  1. 均线本身向下：MA5 或 MA10 的 5 根斜率 < 0
///  2. 价格在均线下方：收盘 < 该均线
///  3. 上影线打到均线：均线值落在「实体顶 ~ 最高价」区间内（含容差）
///  4. 收盘仍在该均线下方 —— 冲了、没过去、被压回来
class MaRejection {
  MaRejection({
    required this.idx,
    required this.date,
    required this.high,
    required this.close,
    required this.maPeriod,
    required this.maValue,
    required this.maSlopePct,
    required this.gapPct,
  });

  final int idx;
  final String date;
  final double high;
  final double close;

  /// 被反压的是哪条均线（5 或 10）。
  final int maPeriod;
  final double maValue;

  /// 该均线 5 根斜率（%，负值 = 向下）。
  final double maSlopePct;

  /// 收盘价距该均线的百分比（负值 = 在均线下方）。
  final double gapPct;

  Map<String, dynamic> toJson() => {
    'idx': idx,
    'date': date,
    'high': double.parse(high.toStringAsFixed(2)),
    'close': double.parse(close.toStringAsFixed(2)),
    'ma': maPeriod,
    'ma_value': double.parse(maValue.toStringAsFixed(2)),
    'ma_slope_5bar_pct': double.parse(maSlopePct.toStringAsFixed(2)),
    'close_vs_ma_pct': double.parse(gapPct.toStringAsFixed(2)),
    'note': '均线反压 = 下跌趋势里反抽失败，是下跌前兆的概率提示，不是断言',
  };
}

class MaRejectionScanner {
  MaRejectionScanner._();

  /// 只看最近多少根。
  static const lookback = 10;

  /// 上影至少占振幅多少，才算「有上影」。
  static const minShadowRatio = 0.3;

  /// 均线值必须落在上影带的这个容差内（按振幅比例）。
  static const levelTolerance = 0.3;

  static List<MaRejection> scan(List<Bar> bars) {
    if (bars.length < 30) return const [];

    double? maAt(int period, int endExclusive) {
      if (endExclusive < period) return null;
      var sum = 0.0;
      for (var i = endExclusive - period; i < endExclusive; i++) {
        sum += bars[i].c;
      }
      return sum / period;
    }

    final n = bars.length;
    final from = n - lookback < 12 ? 12 : n - lookback;
    final out = <MaRejection>[];

    for (var i = from; i < n; i++) {
      final b = bars[i];
      final range = b.h - b.l;
      if (range <= 0) continue;

      final bodyTop = b.o > b.c ? b.o : b.c;
      final upper = b.h - bodyTop;
      if (upper <= 0) continue;
      if (upper / range < minShadowRatio) continue;

      for (final period in const [5, 10]) {
        final now = maAt(period, i + 1);
        final prev5 = maAt(period, i - 4);
        if (now == null || prev5 == null || prev5 == 0) continue;

        // 1) 均线向下
        final slope = (now - prev5) / prev5 * 100;
        if (slope >= 0) continue;

        // 2) 收盘在均线下方
        if (b.c >= now) continue;

        // 3) 上影打到均线（均线值落在实体顶~最高价之间，含容差）
        final tol = range * levelTolerance;
        if (now < bodyTop - tol || now > b.h + tol) continue;

        out.add(
          MaRejection(
            idx: i,
            date: b.t,
            high: b.h,
            close: b.c,
            maPeriod: period,
            maValue: now,
            maSlopePct: slope,
            gapPct: (b.c - now) / now * 100,
          ),
        );
        break; // 同一根只记一次（MA5 优先）
      }
    }
    return out;
  }
}

/// 渲染均线反压。没有信号返回空串。
String renderMaRejection(List<MaRejection> list) {
  if (list.isEmpty) return '';
  final b = StringBuffer();
  b.writeln('【均线反压】');
  for (final r in list) {
    b.writeln(
      '  ${r.date} 冲高 ${r.high.toStringAsFixed(2)} 收 ${r.close.toStringAsFixed(2)}'
      ' · MA${r.maPeriod} ${r.maValue.toStringAsFixed(2)} 已向下 ${r.maSlopePct.toStringAsFixed(1)}%'
      ' · 收盘在其下方 ${r.gapPct.abs().toStringAsFixed(1)}%',
    );
  }
  b.writeln('  说明：上涨后均线拐头向下、反抽打均线不过，是下跌前兆的概率提示，不是断言。');
  return b.toString().trimRight();
}
