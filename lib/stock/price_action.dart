/// 价格行为观察维度（Al Brooks 体系的可计算子集）。
///
/// ## 定位：这是**观察维度**，不是信号源
///
/// 本文件只回答「市场现在是什么状态、这一根 K 线是什么性质、突破有没有跟进」，
/// **不回答「该不该买」**。买卖点判定仍然只由 `chan_analysis.dart` 的
/// 三类买卖点 + `buy_opportunity.dart` 的合成逻辑决定。
///
/// 这么做是刻意的：阿布体系里大量判断（急速 vs 窄幅通道、宽幅通道 vs 区间、
/// 「逆势方能否轻松赚钱」）需要人眼读图，代码算不出来。硬用规则近似，
/// 只会产出看起来专业、实际不可复算的结论——那正是用户明确反对的东西。
///
/// 所以这里只做**能落到数字上**的那部分：
///
///  1. K 线分类：趋势棒 / 信号棒 / 内包 / 外包 / 十字星（阈值公开，可复算）
///  2. 市场周期粗判：急速 / 通道 / 交易区间 / 方向不明（用重叠率与斜率，不做细分）
///  3. 突破跟进检查：突破后 1~2 根有没有跟随（这是「假突破」的核心判据）
///  4. H/L 计数：H1/H2/L1/L2（阿布体系的入场计数，规则明确可算）
///
/// ## 与 `candle_patterns.dart` 的区别
///
/// `candle_patterns` 认的是**传统蜡烛图形态**（吞没、早晨之星、红三兵……）。
/// 本文件认的是**阿布价格行为**（趋势棒、信号棒、跟进 K、H2/L2）。
/// 两者判据不同、用途不同，不能互相替代：
///  - 蜡烛形态说「这根长什么样」
///  - 价格行为说「这根在背景里意味着什么、后续有没有确认」
///
/// ## 与缠论的关系
///
/// 完全独立。缠论看结构与级别，这里看逐根 K 线的控制权与跟随。
/// 两边结论可以相反（例如缠论三买 + 价格行为显示突破无跟进），
/// 这种冲突本身就是有价值的信息，应当并列呈现而不是互相覆盖。
library;

import 'chanlun.dart';
import 'data_quality.dart';

/// 单根 K 线的性质。顺序即判定优先级。
enum PaBarType {
  /// 十字星：实体占比 < 10%
  doji('十字星', '实体极小，多空都没控制住'),

  /// 外包柱：完全包含前一根
  outside('外包柱', '高低点都扩张，先破哪边、收在哪边决定含义'),

  /// 内包柱：被前一根完全包含
  inside('内包柱', '高低点收缩，停顿或等待突破'),

  /// 多头趋势棒：阳线 + 实体占比 ≥ 60% + 收在上半部
  trendBull('多头趋势棒', '一方在这根内持续控制价格'),

  /// 空头趋势棒
  trendBear('空头趋势棒', '一方在这根内持续控制价格'),

  /// 多头信号棒：下影长于实体 + 收在上 40% 以上
  signalBull('多头信号棒', '下方曾被推进但被拉回'),

  /// 空头信号棒
  signalBear('空头信号棒', '上方曾被推进但被拉回'),

  /// 普通 K 线
  neutral('普通K线', '无显著特征');

  const PaBarType(this.label, this.meaning);
  final String label;
  final String meaning;
}

/// 一根 K 线的价格行为属性（全部可复算）。
class PaBar {
  PaBar({
    required this.idx,
    required this.date,
    required this.type,
    required this.bodyRatio,
    required this.upperWickRatio,
    required this.lowerWickRatio,
    required this.closePosition,
    required this.range,
  });

  final int idx;
  final String date;
  final PaBarType type;

  /// 实体 / 全振幅。0~1。
  final double bodyRatio;

  /// 上影 / 全振幅。
  final double upperWickRatio;

  /// 下影 / 全振幅。
  final double lowerWickRatio;

  /// 收盘在振幅中的位置：0=最低，1=最高。
  final double closePosition;

  /// 全振幅（绝对值，用于判断「这根够不够大」）。
  final double range;

  Map<String, dynamic> toJson() => {
    'date': date,
    'type': type.name,
    'label': type.label,
    'body_ratio': _r(bodyRatio),
    'upper_wick_ratio': _r(upperWickRatio),
    'lower_wick_ratio': _r(lowerWickRatio),
    'close_position': _r(closePosition),
  };

  static double? _r(double v) => v.isFinite ? double.parse(v.toStringAsFixed(2)) : null;
}

/// 市场周期粗判。
///
/// **刻意只分四档**，不做阿布体系里的急速/窄幅通道/宽幅通道细分——
/// 那些细分需要判断「回调是否浅」「逆势方能否用限价反复获利」，
/// 代码算不准，硬分会误导。这里只给一个**重叠率 + 斜率**的粗判，
/// 并且明确标注它是粗判。
enum PaCycle {
  /// 趋势：K 线重叠少，价格单向推进
  trend('趋势', 'K 线重叠少，方向明确'),

  /// 通道：有方向但重叠增加、回调更深
  channel('通道', '仍有方向，但回调变深、重叠增加'),

  /// 交易区间：重叠多、上下边界清楚
  range('交易区间', 'K 线重叠多，上下突破常失败'),

  /// 方向不明
  unclear('方向不明', '证据不足，不做判断');

  const PaCycle(this.label, this.note);
  final String label;
  final String note;
}

/// 突破跟进检查结果。
///
/// 这是「假突破」最硬的判据：突破之后 1~2 根有没有继续同向。
class PaFollowThrough {
  PaFollowThrough({
    required this.breakoutIdx,
    required this.breakoutDate,
    required this.direction,
    required this.level,
    required this.followed,
    required this.followCount,
    required this.note,
  });

  final int breakoutIdx;
  final String breakoutDate;

  /// `up` / `down`
  final String direction;

  /// 被突破的价位（区间边界 / 前高前低）。
  final double level;

  /// 后续有没有同向跟进。
  final bool followed;

  /// 跟进的根数（0~2）。
  final int followCount;

  final String note;

  Map<String, dynamic> toJson() => {
    'date': breakoutDate,
    'direction': direction,
    'level': double.parse(level.toStringAsFixed(2)),
    'followed': followed,
    'follow_count': followCount,
    'note': note,
  };
}

/// H/L 计数（阿布体系的回调入场计数）。
///
/// 规则（来自体系，可复算）：
///  - H1：前一根高点第一次被向上突破
///  - H2：先出现高点降低，再次高点抬高才成立（连续抬高不连续计数）
///  - L1 / L2 对称
///
/// 只在明确背景（趋势回调 / 区间边沿）下有意义，单独出现不作为信号。
class PaHLCount {
  PaHLCount({required this.kind, required this.idx, required this.date, required this.price, required this.note});

  /// `H1` / `H2` / `L1` / `L2`
  final String kind;
  final int idx;
  final String date;
  final double price;
  final String note;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'date': date,
    'price': double.parse(price.toStringAsFixed(2)),
    'note': note,
  };
}

/// 价格行为观察结果。
class PriceActionView {
  PriceActionView({
    required this.cycle,
    required this.cycleEvidence,
    required this.overlapRatio,
    required this.lastBars,
    required this.followThrough,
    required this.hlCounts,
    this.note,
  });

  /// 市场周期粗判。
  final PaCycle cycle;

  /// 判定依据（一句话，带数字）。
  final List<String> cycleEvidence;

  /// 最近窗口内的 K 线重叠率（0~1）。越高越像区间。
  final double overlapRatio;

  /// 最近几根 K 线的分类（最多 5 根，从旧到新）。
  final List<PaBar> lastBars;

  /// 最近一次突破的跟进检查。没有突破时为 null。
  final PaFollowThrough? followThrough;

  /// 最近的 H/L 计数（最多 4 条）。
  final List<PaHLCount> hlCounts;

  final String? note;

  bool get isEmpty => lastBars.isEmpty && followThrough == null && hlCounts.isEmpty;

  Map<String, dynamic> toJson() => {
    'cycle': cycle.name,
    'cycle_label': cycle.label,
    'cycle_evidence': cycleEvidence,
    'overlap_ratio': double.parse(overlapRatio.toStringAsFixed(2)),
    'bars': [for (final b in lastBars) b.toJson()],
    if (followThrough != null) 'follow_through': followThrough!.toJson(),
    if (hlCounts.isNotEmpty) 'hl_counts': [for (final h in hlCounts) h.toJson()],
    if (note != null) 'note': note,
    'disclaimer': '价格行为是观察维度，不构成买卖信号；入场判定仍以缠论买卖点为准',
  };
}

/// 扫描入口。
class PriceActionScanner {
  const PriceActionScanner._();

  /// 十字星：实体占比低于这个值。
  static const dojiBody = 0.1;

  /// 趋势棒：实体占比不低于这个值。
  static const trendBody = 0.6;

  /// 趋势棒收盘位置：多头要 ≥ 这个值，空头要 ≤ 1-这个值。
  static const trendClose = 0.5;

  /// 信号棒：影线至少是实体的这个倍数。
  static const signalWick = 1.0;

  /// 信号棒收盘位置：多头 > 这个值。
  static const signalClose = 0.4;

  /// 判定周期用的窗口。
  static const cycleWindow = 20;

  /// 重叠率高于这个值视为区间。
  static const rangeOverlap = 0.6;

  /// 重叠率低于这个值且有方向视为趋势。
  static const trendOverlap = 0.3;

  /// 判定斜率用的收盘价变化阈值（%）。
  static const trendSlopePct = 3.0;

  /// 扫描最近 [lookback] 根，产出观察结果。
  static PriceActionView scan(List<Bar> bars, {int lookback = 60}) {
    if (bars.length < 10) {
      return PriceActionView(
        cycle: PaCycle.unclear,
        cycleEvidence: const ['K 线不足 10 根'],
        overlapRatio: 0,
        lastBars: const [],
        followThrough: null,
        hlCounts: const [],
        note: '数据不足，不做价格行为判断',
      );
    }

    final from = bars.length - lookback < 1 ? 1 : bars.length - lookback;
    final window = bars.sublist(from);

    // ---- 1. K 线分类（最近 5 根）----
    final lastBars = <PaBar>[];
    final startIdx = bars.length - 5 < 1 ? 1 : bars.length - 5;
    for (var i = startIdx; i < bars.length; i++) {
      final b = classify(bars, i);
      if (b != null) lastBars.add(b);
    }

    // ---- 2. 周期粗判 ----
    final overlap = _overlapRatio(window);
    final slopePct = _slopePct(window);
    final cycle = _judgeCycle(overlap, slopePct);
    final evidence = <String>[
      '最近 ${window.length} 根重叠率 ${(overlap * 100).toStringAsFixed(0)}%',
      '首尾收盘变化 ${slopePct >= 0 ? '+' : ''}${slopePct.toStringAsFixed(1)}%',
    ];

    // ---- 3. 突破跟进 ----
    final ft = _lastBreakoutFollow(bars);

    // ---- 4. H/L 计数 ----
    final hl = _hlCounts(bars);

    return PriceActionView(
      cycle: cycle,
      cycleEvidence: evidence,
      overlapRatio: overlap,
      lastBars: lastBars,
      followThrough: ft,
      hlCounts: hl,
      note: cycle == PaCycle.unclear ? '方向证据不足，只列 K 线性质' : null,
    );
  }

  /// 分类第 [i] 根。需要 i ≥ 1（外包/内包要与前一根比）。
  static PaBar? classify(List<Bar> bars, int i) {
    if (i < 0 || i >= bars.length) return null;
    final b = bars[i];
    final range = b.h - b.l;
    final date = barDateOf(b.t) ?? b.t;

    // 零振幅（一字板）：没有实体与影线可言，直接标中性，不猜。
    if (range <= 0) {
      return PaBar(
        idx: i,
        date: date,
        type: PaBarType.neutral,
        bodyRatio: 0,
        upperWickRatio: 0,
        lowerWickRatio: 0,
        closePosition: 0.5,
        range: 0,
      );
    }

    final body = (b.c - b.o).abs();
    final upper = b.h - (b.o > b.c ? b.o : b.c);
    final lower = (b.o < b.c ? b.o : b.c) - b.l;
    final bodyRatio = body / range;
    final closePos = (b.c - b.l) / range;
    final isBull = b.c >= b.o;

    PaBarType type;
    // 优先级：十字星 → 内外包 → 趋势棒 → 信号棒 → 普通
    if (bodyRatio < dojiBody) {
      type = PaBarType.doji;
    } else if (i > 0 && b.h > bars[i - 1].h && b.l < bars[i - 1].l) {
      type = PaBarType.outside;
    } else if (i > 0 && b.h < bars[i - 1].h && b.l > bars[i - 1].l) {
      type = PaBarType.inside;
    } else if (isBull && bodyRatio >= trendBody && closePos >= trendClose) {
      type = PaBarType.trendBull;
    } else if (!isBull && bodyRatio >= trendBody && closePos <= trendClose) {
      type = PaBarType.trendBear;
    } else if (lower >= body * signalWick && closePos > signalClose) {
      type = PaBarType.signalBull;
    } else if (upper >= body * signalWick && closePos < 1 - signalClose) {
      type = PaBarType.signalBear;
    } else {
      type = PaBarType.neutral;
    }

    return PaBar(
      idx: i,
      date: date,
      type: type,
      bodyRatio: bodyRatio,
      upperWickRatio: upper / range,
      lowerWickRatio: lower / range,
      closePosition: closePos,
      range: range,
    );
  }

  /// 窗口内的 K 线重叠率：相邻两根的 [low, high] 交集之和 / 并集之和。
  ///
  /// 重叠率越高，越像区间（反复在同一区域成交）。
  static double _overlapRatio(List<Bar> bars) {
    if (bars.length < 2) return 0;
    var inter = 0.0;
    var union = 0.0;
    for (var i = 1; i < bars.length; i++) {
      final a = bars[i - 1];
      final b = bars[i];
      final lo = a.l > b.l ? a.l : b.l;
      final hi = a.h < b.h ? a.h : b.h;
      final ov = hi - lo;
      final un = (a.h > b.h ? a.h : b.h) - (a.l < b.l ? a.l : b.l);
      if (un <= 0) continue;
      inter += ov > 0 ? ov : 0;
      union += un;
    }
    return union <= 0 ? 0 : (inter / union).clamp(0.0, 1.0);
  }

  /// 窗口首尾收盘价变化（%）。
  static double _slopePct(List<Bar> bars) {
    if (bars.length < 2) return 0;
    final a = bars.first.c;
    final b = bars.last.c;
    if (a == 0 || !a.isFinite) return 0;
    return (b - a) / a * 100;
  }

  static PaCycle _judgeCycle(double overlap, double slopePct) {
    final absSlope = slopePct.abs();
    if (overlap >= rangeOverlap) return PaCycle.range;
    if (overlap <= trendOverlap && absSlope >= trendSlopePct) return PaCycle.trend;
    // 有方向但重叠不低 → 通道；有方向但斜率不够 → 方向不明
    if (absSlope >= trendSlopePct) return PaCycle.channel;
    if (overlap < trendOverlap) return PaCycle.channel;
    return PaCycle.unclear;
  }

  /// 最近一次「突破前 N 根极值」并检查后续 1~2 根有没有跟进。
  ///
  /// 突破定义：收盘价超过前 [lookback] 内（不含当根）的最高价 / 跌破最低价。
  /// 跟进定义：突破后 1~2 根里，至少一根继续同向收在突破价之外。
  static PaFollowThrough? _lastBreakoutFollow(List<Bar> bars) {
    if (bars.length < 25) return null;
    // 从后往前找最近一次突破
    for (var i = bars.length - 2; i >= 20; i--) {
      final prevHigh = _maxHigh(bars, i - 20, i);
      final prevLow = _minLow(bars, i - 20, i);
      final b = bars[i];

      String? dir;
      double? level;
      if (b.c > prevHigh) {
        dir = 'up';
        level = prevHigh;
      } else if (b.c < prevLow) {
        dir = 'down';
        level = prevLow;
      }
      if (dir == null || level == null) continue;

      // 检查后续 1~2 根
      var followCount = 0;
      for (var k = i + 1; k < bars.length && k <= i + 2; k++) {
        final ok = dir == 'up' ? bars[k].c > level : bars[k].c < level;
        if (ok) followCount++;
      }
      final date = barDateOf(b.t) ?? b.t;
      final followed = followCount > 0;
      return PaFollowThrough(
        breakoutIdx: i,
        breakoutDate: date,
        direction: dir,
        level: level,
        followed: followed,
        followCount: followCount,
        note: followed
            ? '突破后 $followCount 根仍在突破位之外，视为有跟进'
            : '突破后没有一根收在突破位之外，属于「突破无跟进」，假突破概率高',
      );
    }
    return null;
  }

  /// H1/H2/L1/L2 计数。
  ///
  /// 规则：
  ///  - H1 = 前一根高点被向上突破
  ///  - H2 = H1 之后先出现高点降低，再出现高点抬高
  ///  - L1 / L2 对称
  ///
  /// 只返回最近 [maxCount] 条，从新到旧。
  static List<PaHLCount> _hlCounts(List<Bar> bars, {int maxCount = 4}) {
    if (bars.length < 10) return const [];
    final out = <PaHLCount>[];
    final from = bars.length - 40 < 1 ? 1 : bars.length - 40;

    // 记录最近一次 H/L 的序号与「是否已出现反向（高点降低）」
    int? lastHIdx;
    var hPulledBack = false;
    int? lastLIdx;
    var lPulledBack = false;

    for (var i = from; i < bars.length; i++) {
      final b = bars[i];
      final prev = bars[i - 1];
      final date = barDateOf(b.t) ?? b.t;

      // 高点降低 → 标记「已回调」，下一个高点抬高才算 H2
      if (b.h < prev.h) hPulledBack = true;
      if (b.l > prev.l) lPulledBack = true;

      // H 计数
      if (b.h > prev.h) {
        if (lastHIdx == null) {
          out.add(PaHLCount(kind: 'H1', idx: i, date: date, price: b.h, note: '前一根高点首次被突破'));
          lastHIdx = i;
          hPulledBack = false;
        } else if (hPulledBack) {
          out.add(PaHLCount(kind: 'H2', idx: i, date: date, price: b.h, note: '先出现高点降低，再次抬高（二推回调）'));
          lastHIdx = i;
          hPulledBack = false;
        }
      }

      // L 计数
      if (b.l < prev.l) {
        if (lastLIdx == null) {
          out.add(PaHLCount(kind: 'L1', idx: i, date: date, price: b.l, note: '前一根低点首次被跌破'));
          lastLIdx = i;
          lPulledBack = false;
        } else if (lPulledBack) {
          out.add(PaHLCount(kind: 'L2', idx: i, date: date, price: b.l, note: '先出现低点抬高，再次降低（二推反弹）'));
          lastLIdx = i;
          lPulledBack = false;
        }
      }
    }

    // 只保留最近的几条，从新到旧
    final sorted = out.reversed.take(maxCount).toList();
    return sorted;
  }

  static double _maxHigh(List<Bar> bars, int from, int to) {
    var v = bars[from].h;
    for (var i = from + 1; i < to && i < bars.length; i++) {
      if (bars[i].h > v) v = bars[i].h;
    }
    return v;
  }

  static double _minLow(List<Bar> bars, int from, int to) {
    var v = bars[from].l;
    for (var i = from + 1; i < to && i < bars.length; i++) {
      if (bars[i].l < v) v = bars[i].l;
    }
    return v;
  }
}

/// 渲染成给模型读的一段文字。没有内容时返回空串（缺失即沉默）。
String renderPriceAction(PriceActionView v) {
  if (v.isEmpty && v.cycle == PaCycle.unclear) return '';
  final b = StringBuffer();
  b.writeln('【价格行为（观察维度，非信号）】');

  b.write('市场周期：${v.cycle.label}');
  if (v.cycleEvidence.isNotEmpty) b.write('（${v.cycleEvidence.join('，')}）');
  b.writeln();
  b.writeln('  ${v.cycle.note}');

  if (v.lastBars.isNotEmpty) {
    b.writeln('最近 K 线：');
    for (final bar in v.lastBars) {
      b.writeln(
        '  ${bar.date} ${bar.type.label}'
        '（实体 ${(bar.bodyRatio * 100).toStringAsFixed(0)}%，'
        '收盘位 ${(bar.closePosition * 100).toStringAsFixed(0)}%）',
      );
    }
  }

  final ft = v.followThrough;
  if (ft != null) {
    b.writeln(
      '突破跟进：${ft.breakoutDate} ${ft.direction == 'up' ? '向上突破' : '向下跌破'} '
      '${ft.level.toStringAsFixed(2)} → ${ft.followed ? '有跟进（${ft.followCount} 根）' : '无跟进'}',
    );
    b.writeln('  ${ft.note}');
  }

  if (v.hlCounts.isNotEmpty) {
    b.writeln('H/L 计数：${v.hlCounts.map((h) => '${h.kind}(${h.date})').join(' · ')}');
  }

  if (v.note != null) b.writeln('说明：${v.note}');
  b.writeln('⚠ 价格行为是观察维度，不构成买卖信号；入场判定仍以缠论买卖点为准。');
  return b.toString().trimRight();
}
