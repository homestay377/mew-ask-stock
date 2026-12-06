/// 判断回验 —— 拿走出来的 K 线，逐条回答「当初说的成不成立」。
///
/// ## 为什么单独一个文件
///
/// 账本只负责存事实，回验负责给**判定规则**。两者分开，规则才能被单独推演和测试，
/// 也才能在规则变严之后，把历史记录整本重算一遍——这是「可复算」的最后一环。
///
/// ## 判定纪律
///
///  - **先看失效，再看目标**：一根 K 线同时触及两端时，日线看不出先后，
///    一律按失效处理。宁可把成绩算低，也不给账本刷胜率。
///  - **窗口没走完不下结论**：只走 2 根就说到期，等于用半截数据判自己输赢。
///  - **没有目标位也算数**：到期按方向是否兑现来定，幅度门槛写死在
///    [kFlatPct] 里，避免「涨 0.1% 也算对」。
///  - **观望只验区间**：给了支撑与压力，就只看收盘有没有贴破；没给区间就明确说无法回验。
library;

import 'chanlun.dart';
import 'review_journal.dart';

/// 到期时视为「方向没有兑现」的死区（百分比）。
///
/// 小于这个幅度的到期，记为「到期未达」而不是成立：股价在观察价附近磨了几天，
/// 既没证明判断，也没否定判断。
const double kFlatPct = 1.0;

/// 回验结论。
enum ReviewOutcome {
  /// 成立。
  hit('hit', '成立'),

  /// 失效。
  miss('miss', '失效'),

  /// 到期未达（既没命中也没被打掉）。
  expired('expired', '到期未达'),

  /// 数据还没走完观察窗口，或取不到数据。
  pending('pending', '待验');

  const ReviewOutcome(this.code, this.label);

  /// 落盘/返回用的稳定标识。
  final String code;

  /// 展示用中文。
  final String label;

  /// 是否已有定论（统计命中率时只算这一类）。
  bool get decided => this == ReviewOutcome.hit || this == ReviewOutcome.miss;
}

/// 单条记录的回验结果。
class VerifyResult {
  VerifyResult({
    required this.entry,
    required this.outcome,
    required this.mfe,
    required this.mae,
    required this.barsSeen,
    this.barsToHit,
    this.hitDate,
    this.hitPrice,
    this.failDate,
    this.failPrice,
    this.note = '',
  });

  /// 被验的记录。
  final ReviewEntry entry;

  /// 结论。
  final ReviewOutcome outcome;

  /// 最大有利偏移（相对观察价，百分比，正数顺方向）。
  final double mfe;

  /// 最大不利偏移（相对观察价，百分比，负数逆方向）。
  final double mae;

  /// 观察窗口内实际看到的根数。
  final int barsSeen;

  /// 命中用了多少根（仅成立时非空）。
  final int? barsToHit;

  /// 命中那根的日期与价格。
  final String? hitDate;
  final double? hitPrice;

  /// 失效那根的日期与价格。
  final String? failDate;
  final double? failPrice;

  /// 判定说明：写清是按哪一条规则下的结论。
  final String note;
}

String _dateOf(String t) => t.length >= 10 ? t.substring(0, 10) : t;

/// 回验一条记录。
///
/// [bars] 应当是**含观察日在内**的连续 K 线，周期与 `entry.period` 一致；
/// 观察日之后的 bar 才会参与判定。
VerifyResult verifyEntry(ReviewEntry e, List<Bar> bars) {
  final after = <Bar>[];
  for (final b in bars) {
    if (_dateOf(b.t).compareTo(e.observDate) > 0) after.add(b);
  }
  if (after.isEmpty) {
    return VerifyResult(
      entry: e,
      outcome: ReviewOutcome.pending,
      mfe: 0,
      mae: 0,
      barsSeen: 0,
      note: '观察日（${e.observDate}）之后还没有 K 线',
    );
  }

  final complete = after.length >= e.horizon;
  final window = complete ? after.sublist(0, e.horizon) : after;
  final base = e.observClose;

  var mfe = 0.0;
  var mae = 0.0;
  for (final b in window) {
    final up = (b.h - base) / base * 100;
    final down = (b.l - base) / base * 100;
    if (e.direction == ReviewDirection.bear) {
      // 看空时，最低价才是顺方向。
      if (-down > mfe) mfe = -down;
      if (-up < mae) mae = -up;
    } else {
      if (up > mfe) mfe = up;
      if (down < mae) mae = down;
    }
  }

  if (e.direction == ReviewDirection.neutral) {
    return _verifyNeutral(e, window, complete, mfe, mae);
  }

  final inv = e.invalidation;
  final tg = e.target;
  for (var i = 0; i < window.length; i++) {
    final b = window[i];
    final touchedInv = inv != null && (e.direction == ReviewDirection.bull ? b.l <= inv : b.h >= inv);
    final touchedTg = tg != null && (e.direction == ReviewDirection.bull ? b.h >= tg : b.l <= tg);
    if (touchedInv && touchedTg) {
      return VerifyResult(
        entry: e,
        outcome: ReviewOutcome.miss,
        mfe: mfe,
        mae: mae,
        barsSeen: window.length,
        failDate: _dateOf(b.t),
        failPrice: inv,
        note: '同一根内目标与失效位都被触及，按保守原则记为失效',
      );
    }
    if (touchedInv) {
      return VerifyResult(
        entry: e,
        outcome: ReviewOutcome.miss,
        mfe: mfe,
        mae: mae,
        barsSeen: window.length,
        failDate: _dateOf(b.t),
        failPrice: inv,
        note: '触及失效位 $inv',
      );
    }
    if (touchedTg) {
      return VerifyResult(
        entry: e,
        outcome: ReviewOutcome.hit,
        mfe: mfe,
        mae: mae,
        barsSeen: window.length,
        barsToHit: i + 1,
        hitDate: _dateOf(b.t),
        hitPrice: tg,
        note: '触及目标位 $tg，用时 ${i + 1} 根',
      );
    }
  }

  if (!complete) {
    return VerifyResult(
      entry: e,
      outcome: ReviewOutcome.pending,
      mfe: mfe,
      mae: mae,
      barsSeen: window.length,
      note: '观察窗口 ${e.horizon} 根，目前走了 ${window.length} 根，尚未触及任何关键位',
    );
  }

  final last = window.last;
  final chg = (last.c - base) / base * 100;
  if (tg != null) {
    return VerifyResult(
      entry: e,
      outcome: ReviewOutcome.expired,
      mfe: mfe,
      mae: mae,
      barsSeen: window.length,
      note: '${e.horizon} 根内未达目标位 $tg（到期涨跌 ${chg.toStringAsFixed(2)}%）',
    );
  }
  final signed = e.direction == ReviewDirection.bull ? chg : -chg;
  if (signed >= kFlatPct) {
    return VerifyResult(
      entry: e,
      outcome: ReviewOutcome.hit,
      mfe: mfe,
      mae: mae,
      barsSeen: window.length,
      barsToHit: window.length,
      hitDate: _dateOf(last.t),
      hitPrice: last.c,
      note: '无目标位，到期方向兑现 ${chg.toStringAsFixed(2)}%',
    );
  }
  if (signed <= -kFlatPct) {
    return VerifyResult(
      entry: e,
      outcome: ReviewOutcome.miss,
      mfe: mfe,
      mae: mae,
      barsSeen: window.length,
      failDate: _dateOf(last.t),
      failPrice: last.c,
      note: '无目标位，到期方向相反 ${chg.toStringAsFixed(2)}%',
    );
  }
  return VerifyResult(
    entry: e,
    outcome: ReviewOutcome.expired,
    mfe: mfe,
    mae: mae,
    barsSeen: window.length,
    note: '无目标位，到期涨跌仅 ${chg.toStringAsFixed(2)}%，落在 $kFlatPct% 死区内',
  );
}

/// 观望判断：只验区间有没有被收盘价贴破。
VerifyResult _verifyNeutral(ReviewEntry e, List<Bar> window, bool complete, double mfe, double mae) {
  final lo = e.support.isEmpty ? null : e.support.reduce((a, b) => a < b ? a : b);
  final hi = e.resistance.isEmpty ? null : e.resistance.reduce((a, b) => a > b ? a : b);
  if (lo == null || hi == null) {
    return VerifyResult(
      entry: e,
      outcome: ReviewOutcome.expired,
      mfe: mfe,
      mae: mae,
      barsSeen: window.length,
      note: '观望判断缺少支撑或压力位，无法回验区间',
    );
  }
  for (final b in window) {
    if (b.c < lo || b.c > hi) {
      return VerifyResult(
        entry: e,
        outcome: ReviewOutcome.miss,
        mfe: mfe,
        mae: mae,
        barsSeen: window.length,
        failDate: _dateOf(b.t),
        failPrice: b.c,
        note: '收盘 ${b.c} 越出区间 [$lo, $hi]',
      );
    }
  }
  if (!complete) {
    return VerifyResult(
      entry: e,
      outcome: ReviewOutcome.pending,
      mfe: mfe,
      mae: mae,
      barsSeen: window.length,
      note: '观察窗口 ${e.horizon} 根，目前走了 ${window.length} 根，仍在区间内',
    );
  }
  return VerifyResult(
    entry: e,
    outcome: ReviewOutcome.hit,
    mfe: mfe,
    mae: mae,
    barsSeen: window.length,
    barsToHit: window.length,
    hitDate: _dateOf(window.last.t),
    hitPrice: window.last.c,
    note: '${e.horizon} 根内收盘始终在 [$lo, $hi] 区间内',
  );
}

/// 一组回验结果的统计。
class ReviewStats {
  ReviewStats({
    required this.total,
    required this.hits,
    required this.misses,
    required this.expired,
    required this.pending,
    required this.avgMfe,
    required this.avgMae,
    required this.avgBarsToHit,
  });

  /// 总条数。
  final int total;

  /// 成立条数。
  final int hits;

  /// 失效条数。
  final int misses;

  /// 到期未达条数。
  final int expired;

  /// 待验条数。
  final int pending;

  /// 平均顺方向最大偏移（%）。
  final double avgMfe;

  /// 平均逆方向最大偏移（%）。
  final double avgMae;

  /// 命中平均用时（根），无命中为 0。
  final double avgBarsToHit;

  /// 命中率（%）：分母只含「成立 + 失效」。
  ///
  /// 「到期未达」不进分母，因为它既没证明判断，也没否定判断；
  /// 把它算成失败会让命中率随行情清淡程度漂移。
  double get hitRate {
    final decided = hits + misses;
    if (decided == 0) return 0;
    return hits / decided * 100;
  }

  /// 已定论条数。
  int get decided => hits + misses;

  /// 聚合。
  static ReviewStats of(List<VerifyResult> rs) {
    if (rs.isEmpty) {
      return ReviewStats(total: 0, hits: 0, misses: 0, expired: 0, pending: 0, avgMfe: 0, avgMae: 0, avgBarsToHit: 0);
    }
    var hits = 0;
    var misses = 0;
    var expired = 0;
    var pending = 0;
    var sumMfe = 0.0;
    var sumMae = 0.0;
    var sumBars = 0;
    var seen = 0;
    for (final r in rs) {
      switch (r.outcome) {
        case ReviewOutcome.hit:
          hits++;
          break;
        case ReviewOutcome.miss:
          misses++;
          break;
        case ReviewOutcome.expired:
          expired++;
          break;
        case ReviewOutcome.pending:
          pending++;
          break;
      }
      if (r.barsSeen > 0) {
        sumMfe += r.mfe;
        sumMae += r.mae;
        seen++;
      }
      final n = r.barsToHit;
      if (r.outcome == ReviewOutcome.hit && n != null) sumBars += n;
    }
    return ReviewStats(
      total: rs.length,
      hits: hits,
      misses: misses,
      expired: expired,
      pending: pending,
      avgMfe: seen == 0 ? 0 : sumMfe / seen,
      avgMae: seen == 0 ? 0 : sumMae / seen,
      avgBarsToHit: hits == 0 ? 0 : sumBars / hits,
    );
  }
}

/// 把统计翻译成一句给模型看的话。
///
/// 这是整个复盘闭环的落点：模型在写新判断之前，先被自己的历史成绩约束一次。
String calibrate(ReviewStats s) {
  if (s.total == 0) return '账本还是空的：这是第一条记录，先如实写，从下次开始才有对照。';
  if (s.decided == 0) return '已有 ${s.total} 条记录，但都还没走到定论（待验 ${s.pending} / 到期未达 ${s.expired}），暂时没有命中率。';
  final rate = s.hitRate;
  final base =
      '最近 ${s.total} 条中已定论 ${s.decided} 条，命中率 ${rate.toStringAsFixed(0)}%'
      '（成立 ${s.hits} / 失效 ${s.misses}），平均顺向 ${s.avgMfe.toStringAsFixed(1)}%、'
      '逆向 ${s.avgMae.toStringAsFixed(1)}%。';
  if (rate >= 60) {
    return '$base 近期判断偏准，可以维持现有确信度，但仍要把失效位写清楚。';
  }
  if (rate >= 40) {
    return '$base 命中率接近随机，业绩支撑不了强结论：把话说软，多写条件和失效位。';
  }
  return '$base 命中率偏低，先别给方向：只写结构与关键位，把仓位依据交给用户判断。';
}
