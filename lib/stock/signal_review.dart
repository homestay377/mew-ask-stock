/// 历史买卖点的事后检验（本股，不是全市场回测）。
///
/// ## 为什么要它
///
/// 回测（`backtest.dart`）回答的是「这类信号在本股历史上整体靠不靠谱」，
/// 但它把每次交易都混在一起，用户看不到**图上那个具体买卖点**后来怎么了。
///
/// 这里做的事很小：拿图上已经标出来的每一个历史买卖点，往后数 N 根，
/// 报出「最高涨到多少 / 最低跌到多少 / 第 N 根收盘多少」。
/// 全部是已经发生的事实，可被任何人拿 K 线独立复算。
///
/// ## 三条纪律
///
///  - **纯事后，不给预测**：只能用来检验，绝不能被当成信号或未来数据。
///  - **不碰判定**：不修改笔/中枢/买卖点，只读取已有的 points。
///  - **不满 N 根就不输出**：未来还没发生的，一个字都不写。
library;

import 'chan_analysis.dart';
import 'chanlun.dart';

/// 一个历史买卖点之后的实际走势。
class PointOutcome {
  PointOutcome({
    required this.kind,
    required this.idx,
    required this.date,
    required this.price,
    required this.holdBars,
    required this.maxPct,
    required this.minPct,
    required this.endPct,
    required this.maxAtIdx,
    required this.minAtIdx,
    required this.endAtIdx,
    required this.endDate,
  });

  final String kind;
  final int idx;
  final String date;

  /// 买点（或卖点）当时的价格。
  final double price;

  /// 往后回看的根数。
  final int holdBars;

  /// 之后最高价相对信号价的涨幅（%）。买点看正、卖点看负。
  final double maxPct;

  /// 之后最低价相对信号价的涨跌幅（%）。
  final double minPct;

  /// 第 [holdBars] 根收盘相对信号价的涨跌幅（%）。
  final double endPct;

  final int maxAtIdx;
  final int minAtIdx;
  final int endAtIdx;
  final String endDate;

  bool get isBuy => kind.contains('买');

  /// 对买点而言「事后对了」= 期间最高涨幅 >= 一个正数且末端没破信号价太多。
  /// 这里只用来排序展示，不用作胜率统计（胜率归 backtest）。
  double get headlinePct => isBuy ? maxPct : -minPct;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'idx': idx,
    'date': date,
    'price': _r(price),
    'hold_bars': holdBars,
    'max_pct': _r(maxPct),
    'min_pct': _r(minPct),
    'end_pct': _r(endPct),
    'end_date': endDate,
    'note': '事后检验，不是信号；只描述之后实际发生了什么',
  };

  static double? _r(double v) => v.isFinite ? double.parse(v.toStringAsFixed(2)) : null;
}

class SignalReview {
  const SignalReview._();

  /// 默认回看 20 根。
  static const defaultHold = 20;

  /// 给每个买卖点算事后走势。未来根数不够的整条跳过（缺失即沉默）。
  ///
  /// [limit] 只取最近几条——历史久了没参考价值。
  static List<PointOutcome> review(
    List<Bar> bars,
    List<TradePoint> points, {
    int holdBars = defaultHold,
    int limit = 6,
  }) {
    if (bars.isEmpty || points.isEmpty) return const [];
    final out = <PointOutcome>[];
    final n = bars.length;
    // 从最近的往前取，保证 limit 给的是最新的
    final recent = [...points]..sort((a, b) => b.idx.compareTo(a.idx));
    for (final p in recent) {
      if (out.length >= limit) break;
      final end = p.idx + holdBars;
      if (p.idx < 0 || end >= n) continue; // 未来还没走完，不写
      final base = p.price;
      if (!base.isFinite || base <= 0) continue;
      var hi = double.negativeInfinity;
      var lo = double.infinity;
      var hiIdx = p.idx;
      var loIdx = p.idx;
      for (var i = p.idx + 1; i <= end; i++) {
        final b = bars[i];
        if (b.h > hi) {
          hi = b.h;
          hiIdx = i;
        }
        if (b.l < lo) {
          lo = b.l;
          loIdx = i;
        }
      }
      final endBar = bars[end];
      out.add(
        PointOutcome(
          kind: p.kind,
          idx: p.idx,
          date: _dateOf(bars[p.idx].t),
          price: base,
          holdBars: holdBars,
          maxPct: (hi - base) / base * 100,
          minPct: (lo - base) / base * 100,
          endPct: (endBar.c - base) / base * 100,
          maxAtIdx: hiIdx,
          minAtIdx: loIdx,
          endAtIdx: end,
          endDate: _dateOf(endBar.t),
        ),
      );
    }
    return out;
  }

  /// 渲染成给模型读的块。空就返回空串（缺失即沉默）。
  static String render(List<PointOutcome> list, {int holdBars = defaultHold}) {
    if (list.isEmpty) return '';
    final b = StringBuffer();
    b.writeln('【历史信号事后检验 · 之后 $holdBars 根】');
    b.writeln('（只描述已经发生的事，不是信号，不能当买入理由）');
    for (final o in list) {
      b.writeln(
        '  ${o.kind} ${o.date} @${o.price.toStringAsFixed(2)} → '
        '最高 ${_s(o.maxPct)} 最低 ${_s(o.minPct)} '
        '${o.endDate} 收 ${_s(o.endPct)}',
      );
    }
    return b.toString().trimRight();
  }

  static String _s(double v) => v.isFinite ? '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)}%' : '—';

  static String _dateOf(String t) => t.length >= 10 ? t.substring(0, 10) : t;
}
