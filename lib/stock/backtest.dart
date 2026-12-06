/// 信号回测引擎。
///
/// ## 做什么
///
/// 取一只股票的历史 K 线，用**滚动窗口**回放：截止到第 t 根时，缠论能识别出
/// 哪些买卖点？这些点在之后 N 根里表现如何？据此统计：
///  - 样本数、胜率、平均盈亏比、期望（R 倍数）、最大回撤
///
/// ## 纪律
///  - 只回放「当时就能识别」的信号：窗口右端 = t，绝不用未来数据
///  - 同一次买入若被多个信号触发，只按最早那个计（避免重复计入同一次机会）
///  - 样本 < [minSamples] 一律标「样本不足」，不给胜率结论
///  - 纯计算，不碰任何现有判定
library;

import 'dart:isolate';

import 'chan_analysis.dart';
import 'chanlun.dart';

/// 单笔回测交易。
class BtTrade {
  BtTrade({
    required this.kind,
    required this.entryIdx,
    required this.entryPrice,
    required this.stop,
    required this.exitIdx,
    required this.exitPrice,
    required this.rMultiple,
    required this.isWin,
    required this.reason,
    required this.mfePct,
    required this.maePct,
  });

  final String kind;
  final int entryIdx;
  final double entryPrice;
  final double stop;
  final int exitIdx;
  final double exitPrice;

  /// 盈亏比（按 R 计：赚的/初始风险）。
  final double rMultiple;
  final bool isWin;

  /// 出场原因：`止盈` / `止损` / `到期`。
  final String reason;

  /// 持仓期内顺向最大浮盈（价格百分比，含出场那根）。
  ///
  /// 口径与 `review_verify` 的 `mfe` 一致：从入场价算起的最大有利偏移，
  /// 不含手续费与滑点。回答「这笔曾经浮盈多少、是不是因为拿不住才亏」用它。
  final double mfePct;

  /// 持仓期内逆向最大浮亏（价格百分比，含出场那根）。
  ///
  /// 与 `review_verify` 的 `mae` 一致：从入场价算起的最大不利偏移。
  /// MAE 明显大于止损缓冲，说明这笔迟早会被扫出去。
  final double maePct;
}

/// 回测汇总。
class BtResult {
  BtResult({
    required this.symbol,
    required this.kind,
    required this.holdBars,
    required this.trades,
    required this.winRate,
    required this.avgR,
    required this.expectancy,
    required this.maxDrawdownR,
    required this.avgMfePct,
    required this.avgMaePct,
    required this.sufficient,
    this.note,
  });

  final String symbol;

  /// 回测的信号类型：`三买` / `二买` / `一买` / `弱转强` / `全部买点`。
  final String kind;
  final int holdBars;
  final List<BtTrade> trades;

  /// 胜率（0-1）。
  final double winRate;

  /// 平均 R 倍数。
  final double avgR;

  /// 期望（每笔平均 R）。
  final double expectancy;

  /// R 序列累计的最大回撤（以 R 计）。
  final double maxDrawdownR;

  /// 每笔顺向最大浮盈的平均值（价格百分比）。
  ///
  /// 和胜率一起看：命中率不低但平均 MFE 只有一两个百分点，说明这类信号肉不多。
  final double avgMfePct;

  /// 每笔逆向最大浮亏的平均值（价格百分比）。
  ///
  /// 明显大于 [Backtester.stopBuffer] 时，代表这些仓位大多先被扫到止损附近才走，
  /// 也就是「方向对了但拿不住」。
  final double avgMaePct;

  /// 样本是否足够（>= 30）才给结论。
  final bool sufficient;
  final String? note;

  int get sampleCount => trades.length;

  Map<String, dynamic> toJson() => {
    'symbol': symbol,
    'kind': kind,
    'hold_bars': holdBars,
    'confirm_bars': Backtester.confirmBars,
    'samples': sampleCount,
    'sufficient': sufficient,
    if (sufficient) 'win_rate_pct': double.parse((winRate * 100).toStringAsFixed(1)),
    if (sufficient) 'avg_r': double.parse(avgR.toStringAsFixed(2)),
    if (sufficient) 'expectancy_r': double.parse(expectancy.toStringAsFixed(2)),
    if (sufficient) 'max_drawdown_r': double.parse(maxDrawdownR.toStringAsFixed(2)),
    if (sufficient) 'avg_mfe_pct': double.parse(avgMfePct.toStringAsFixed(2)),
    if (sufficient) 'avg_mae_pct': double.parse(avgMaePct.toStringAsFixed(2)),
    if (note != null) 'note': note,
    'trades': [
      for (final t in trades.take(20))
        {
          'kind': t.kind,
          'entry_idx': t.entryIdx,
          'entry': double.parse(t.entryPrice.toStringAsFixed(2)),
          'stop': double.parse(t.stop.toStringAsFixed(2)),
          'exit_idx': t.exitIdx,
          'exit': double.parse(t.exitPrice.toStringAsFixed(2)),
          'r': double.parse(t.rMultiple.toStringAsFixed(2)),
          'win': t.isWin,
          'reason': t.reason,
          'mfe_pct': double.parse(t.mfePct.toStringAsFixed(2)),
          'mae_pct': double.parse(t.maePct.toStringAsFixed(2)),
        },
    ],
  };
}

class Backtester {
  Backtester._();

  /// 样本少于这个数不下结论（统计上毫无意义）。
  static const minSamples = 30;

  /// 每笔交易止损缓冲：买点价下方多少作为失效（与 buy_opportunity 口径一致）。
  static const stopBuffer = 0.01;

  /// 目标 R 倍数：达到就记止盈（默认 2R，对应盈亏比 1:2）。
  static const targetR = 2.0;

  /// 信号确认期（根）。
  ///
  /// ★ 这是防未来函数的关键。BACKSET 让中枢右端随新 K 线后延，
  ///   一笔/一个中枢在形成后还要若干根才能被确认。如果允许「窗口右端刚出现
  ///   的买点」立刻入场，等于用「事后才知道的信号」回测「当时该不该买」，
  ///   胜率必然虚高。所以要求买点距今至少 [confirmBars] 根，才算当时可识别。
  static const confirmBars = 3;

  /// 回测一只股票。[kind] 为 null 表示「全部买点」。
  static BtResult run({
    required String symbol,
    required List<Bar> bars,
    required ChanResult Function(List<Bar> window) analyze,
    String? kind,
    int step = 5,
    int holdBars = 20,
    int minWindow = 260,
  }) {
    final trades = <BtTrade>[];
    final n = bars.length;

    if (n < minWindow + holdBars + 10) {
      return BtResult(
        symbol: symbol,
        kind: kind ?? '全部买点',
        holdBars: holdBars,
        trades: const [],
        winRate: 0,
        avgR: 0,
        expectancy: 0,
        maxDrawdownR: 0,
        avgMfePct: 0,
        avgMaePct: 0,
        sufficient: false,
        note: '历史数据不足（$n 根），无法回测',
      );
    }

    // 已触发过的买点起点，避免同一笔机会被相邻窗口重复计入
    var lastCoveredUntil = -1;

    for (var t = minWindow; t <= n - holdBars - 1; t += step) {
      final window = bars.sublist(0, t + 1);
      final chan = analyze(window);
      final an = ChanAnalyzer.analyze(bars: window, chan: chan);

      // 只看最近 30 根内、当时就能识别的买点（避免用太久远的陈旧点）
      final fresh = an.points.where((p) => p.isBuy && (t - p.idx) <= 30).toList();
      if (fresh.isEmpty) continue;

      // 取最早的一个尚未覆盖的买点
      fresh.sort((a, b) => a.idx.compareTo(b.idx));
      final p = fresh.first;
      if (p.idx <= lastCoveredUntil) continue;
      // ★ 右侧边界：买点必须已经「确认」，不能是窗口最后一根才冒出来的
      if (t - p.idx < confirmBars) continue;
      if (kind != null && kind != '全部买点' && p.kind != kind) continue;

      final entryIdx = t; // 窗口右端即「当下」，以其收盘价入场
      final entry = bars[entryIdx].c;
      final stop = p.price * (1 - stopBuffer);
      if (entry <= stop) continue; // 价格已在止损下方，无效

      final risk = entry - stop;
      if (risk <= 0) continue;

      // 往后看 holdBars，先触发哪个算哪个
      var exitIdx = entryIdx + holdBars;
      var exitPrice = bars[exitIdx].c;
      var reason = '到期';
      // 窗口内的顺向最大浮盈 / 逆向最大浮亏（含触发那根，与 review_verify 同口径）。
      var best = entry;
      var worst = entry;
      for (var k = entryIdx + 1; k <= entryIdx + holdBars && k < n; k++) {
        final b = bars[k];
        if (b.h > best) best = b.h;
        if (b.l < worst) worst = b.l;
        if (b.l <= stop) {
          exitIdx = k;
          exitPrice = stop;
          reason = '止损';
          break;
        }
        if ((b.h - entry) / risk >= targetR) {
          exitIdx = k;
          exitPrice = entry + risk * targetR;
          reason = '止盈';
          break;
        }
      }

      final r = (exitPrice - entry) / risk;
      trades.add(
        BtTrade(
          kind: p.kind,
          entryIdx: entryIdx,
          entryPrice: entry,
          stop: stop,
          exitIdx: exitIdx,
          exitPrice: exitPrice,
          rMultiple: r,
          isWin: r > 0,
          reason: reason,
          mfePct: (best - entry) / entry * 100,
          maePct: (entry - worst) / entry * 100,
        ),
      );
      lastCoveredUntil = entryIdx + 1;
    }

    return _summarize(symbol, kind ?? '全部买点', holdBars, trades);
  }

  /// 异步回测：整轮窗口回放放进后台 isolate。
  ///
  /// 一轮回测 =（800 - 260）/step 个窗口 × 每窗口一次全量画笔，放主线程必然卡界面。
  /// 整轮丢进 isolate，只把 [BtResult] 搬回来；窗口内直接用 [Chanlun.analyze]，
  /// 不经过主 isolate 的缓存表——独立堆里也不该共享可变状态。
  static Future<BtResult> runAsync({
    required String symbol,
    required List<Bar> bars,
    required String formula,
    String? kind,
    int step = 5,
    int holdBars = 20,
    int minWindow = 260,
  }) {
    return Isolate.run(
      () => run(
        symbol: symbol,
        bars: bars,
        kind: kind,
        step: step,
        holdBars: holdBars,
        minWindow: minWindow,
        analyze: (window) => Chanlun.analyze(window, formula, symbol: symbol),
      ),
    );
  }

  static BtResult _summarize(String symbol, String kind, int holdBars, List<BtTrade> trades) {
    if (trades.isEmpty) {
      return BtResult(
        symbol: symbol,
        kind: kind,
        holdBars: holdBars,
        trades: const [],
        winRate: 0,
        avgR: 0,
        expectancy: 0,
        maxDrawdownR: 0,
        avgMfePct: 0,
        avgMaePct: 0,
        sufficient: false,
        note: '该窗口内没有触发信号',
      );
    }
    final wins = trades.where((t) => t.isWin).length;
    final winRate = wins / trades.length;
    final avgR = trades.fold<double>(0, (a, t) => a + t.rMultiple) / trades.length;

    // 最大回撤（按 R 的累计曲线）
    var cum = 0.0;
    var peak = 0.0;
    var maxDd = 0.0;
    for (final t in trades) {
      cum += t.rMultiple;
      if (cum > peak) peak = cum;
      final dd = peak - cum;
      if (dd > maxDd) maxDd = dd;
    }

    final avgMfe = trades.fold<double>(0, (a, t) => a + t.mfePct) / trades.length;
    final avgMae = trades.fold<double>(0, (a, t) => a + t.maePct) / trades.length;

    final sufficient = trades.length >= minSamples;
    return BtResult(
      symbol: symbol,
      kind: kind,
      holdBars: holdBars,
      trades: trades,
      winRate: winRate,
      avgR: avgR,
      expectancy: avgR,
      maxDrawdownR: maxDd,
      avgMfePct: avgMfe,
      avgMaePct: avgMae,
      sufficient: sufficient,
      note: sufficient ? null : '样本 ${trades.length} 条 < $minSamples，统计意义不足，仅供参考',
    );
  }
}

/// 渲染成给模型读的中文块。
String renderBacktest(BtResult r) {
  final b = StringBuffer();
  b.writeln('【回测 · ${r.symbol} · ${r.kind} · 持有 ${r.holdBars} 根】');
  b.writeln('样本 ${r.sampleCount} 笔');
  if (r.sufficient) {
    b.writeln(
      '胜率 ${(r.winRate * 100).toStringAsFixed(1)}% · '
      '期望 ${r.expectancy.toStringAsFixed(2)}R · '
      '平均 ${r.avgR.toStringAsFixed(2)}R · '
      '最大回撤 ${r.maxDrawdownR.toStringAsFixed(2)}R',
    );
    b.writeln(
      '平均浮盈 ${r.avgMfePct.toStringAsFixed(2)}% · 平均浮亏 ${r.avgMaePct.toStringAsFixed(2)}%'
      '（持仓期内的最大有利/不利偏移）',
    );
    if (r.expectancy <= 0) {
      b.writeln('⚠ 期望为负：这类信号在本股历史上是亏钱的，不要拿它当买入理由。');
    } else if (r.expectancy < 0.3) {
      b.writeln('期望偏低（<0.3R），信号质量一般。');
    }
  } else {
    b.writeln('⚠ 样本不足（<${Backtester.minSamples}），不给胜率结论。');
  }
  if (r.note != null) b.writeln('说明：${r.note}');
  return b.toString().trimRight();
}
