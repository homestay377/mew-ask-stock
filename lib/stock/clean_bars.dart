/// K 线净化：把三家源给的脏序列洗成可以算指标的干净序列。
///
/// ## 为什么要单独一层
///
/// 三个源各自过滤，口径不一：
///  - 腾讯有 `<= 0` 过滤，东财/新浪原来没有（已补上）
///  - 去重、排序、OHLC 自洽性，三家都没做
///
/// 源头过滤只挡得住「明显非法」，挡不住「重复」「倒序」「high < max(o,c)」。
/// 这些都会让指标算歪，而且不会报错——算出来的数字看着正常，其实是错的。
///
/// ## 处理顺序
///
///  1. 解析时间（解析不出来就没法排序/判重，丢弃）
///  2. 排序（后面所有「相邻两根」的判断都依赖单调性）
///  3. 去重（同一时间戳保留最后一根：后到的通常是收盘后的最终数据）
///  4. 剔非法（负价/零价/NaN）
///  5. 修浮点误差（high 略小于 max(o,c) 时拉平，差太多才丢）
///
/// **不补跳空**：A 股停牌是真事，补出来的 K 线是编的。
library;

import 'chanlun.dart';
import 'data_quality.dart';

/// 净化结果。
class CleanBars {
  const CleanBars({
    required this.bars,
    required this.dropped,
    required this.duplicates,
    required this.reordered,
    required this.fixed,
  });

  final List<Bar> bars;

  /// 被丢弃的根数（非法值 + 时间解析失败）。
  final int dropped;

  /// 合并的重复根数。
  final int duplicates;

  /// 原序列是否倒序（已重排）。
  final bool reordered;

  /// 就地修正的浮点误差根数。
  final int fixed;

  bool get changed => dropped > 0 || duplicates > 0 || reordered || fixed > 0;

  int get length => bars.length;
}

/// 净化一批 K 线。
///
/// [period] 只用于判断时间戳格式（分钟线 12 位数字，日线 8 位或带横线）。
CleanBars cleanBars(List<Bar> input, {required String period}) {
  if (input.isEmpty) {
    return const CleanBars(bars: [], dropped: 0, duplicates: 0, reordered: false, fixed: 0);
  }

  // ---------- 1. 解析时间 ----------
  final parsed = <(DateTime, Bar)>[];
  var dropped = 0;
  for (final b in input) {
    final t = parseBarTime(b.t);
    if (t == null) {
      dropped++;
      continue;
    }
    parsed.add((t, b));
  }
  if (parsed.isEmpty) {
    return const CleanBars(bars: [], dropped: 0, duplicates: 0, reordered: false, fixed: 0);
  }

  // ---------- 2. 排序 ----------
  var reordered = false;
  for (var i = 1; i < parsed.length; i++) {
    if (parsed[i].$1.isBefore(parsed[i - 1].$1)) {
      reordered = true;
      break;
    }
  }
  if (reordered) parsed.sort((a, b) => a.$1.compareTo(b.$1));

  // ---------- 3. 去重：同一时间戳保留最后一根 ----------
  final dedup = <(DateTime, Bar)>[];
  var duplicates = 0;
  for (final e in parsed) {
    if (dedup.isNotEmpty && dedup.last.$1 == e.$1) {
      dedup[dedup.length - 1] = e;
      duplicates++;
      continue;
    }
    dedup.add(e);
  }

  // ---------- 4 & 5. 剔非法 + 修浮点误差 ----------
  final clean = <Bar>[];
  var fixed = 0;
  for (final (_, b) in dedup) {
    final o = b.o;
    final c = b.c;
    var h = b.h;
    var l = b.l;

    // 非有限值或非正数：直接丢
    if (!o.isFinite || !h.isFinite || !l.isFinite || !c.isFinite) {
      dropped++;
      continue;
    }
    if (o <= 0 || h <= 0 || l <= 0 || c <= 0) {
      dropped++;
      continue;
    }

    // OHLC 自洽：high 应 >= max(o,c)，low 应 <= min(o,c)
    final maxOC = o > c ? o : c;
    final minOC = o < c ? o : c;
    if (h < maxOC) {
      // 千分之一以内当浮点误差拉平，差太多说明这根本是坏数据
      if (maxOC - h <= maxOC * 1e-3) {
        h = maxOC;
        fixed++;
      } else {
        dropped++;
        continue;
      }
    }
    if (l > minOC) {
      if (l - minOC <= minOC * 1e-3) {
        l = minOC;
        fixed++;
      } else {
        dropped++;
        continue;
      }
    }
    if (h < l) {
      dropped++;
      continue;
    }

    // 成交量：负值/NaN 归零（停牌日本来就是 0，不算错误）
    final v = (!b.v.isFinite || b.v < 0) ? 0.0 : b.v;
    // 成交额：同样归零。0 的语义是「该源没提供」，不是「成交额为 0」，
    // 下游用之前必须自己判 amount > 0。
    final amt = (!b.amount.isFinite || b.amount < 0) ? 0.0 : b.amount;
    clean.add(Bar(o, h, l, c, v: v, t: b.t, amount: amt));
  }

  return CleanBars(bars: clean, dropped: dropped, duplicates: duplicates, reordered: reordered, fixed: fixed);
}
