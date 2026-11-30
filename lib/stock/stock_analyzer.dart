/// 把「取数 + 缠论 + 中文摘要」串成一条链，供 AI 工具直接调用。
///
/// 设计原则：**数据属于 App 自己**，不依赖任何界面状态。AI 要什么就现算，
/// 不需要先切面板、也不需要读屏幕。
library;

import 'buy_opportunity.dart';
import 'candle_patterns.dart';
import 'chan_analysis.dart';
import 'chan_cache.dart';
import 'chan_fractal.dart';
import 'chan_summary.dart';
import 'chanlun.dart';
import 'chart_patterns.dart';
import 'data_quality.dart';
import 'emotion_cycle.dart';
import 'numbers.dart';
import 'stock_source.dart';
import 'weak_to_strong.dart';

/// 单个标的的缠论分析结果（含渲染好的中文摘要）。
class StockAnalysis {
  StockAnalysis({
    required this.series,
    required this.chan,
    required this.analysis,
    required this.summary,
    required this.elapsedMs,
    required this.fractals,
    required this.candles,
    required this.patterns,
    required this.weakToStrong,
    required this.plan,
  });

  final KlineSeries series;
  final ChanResult chan;

  /// 分析层结果：级别、演化、背驰、买卖点、走势类型。
  ///
  /// 公式只管画线（笔、中枢 ZG/ZD），这些判断是分析层补的。
  final ChanAnalysis analysis;

  /// 给模型读的中文摘要，已包含所有关键数字。
  final String summary;
  final int elapsedMs;

  /// 分型（附加层，不参与买卖点判定）。
  final List<Fractal> fractals;

  /// 蜡烛图形态。
  final List<CandlePattern> candles;

  /// 典型形态（双底/头肩/三角/箱体/旗形/缺口/圆弧）。
  final List<ChartPattern> patterns;

  /// 弱转强。
  final WeakToStrong? weakToStrong;

  /// 买入机会合成结果（已含情绪周期，若调用方传入）。
  final BuyPlan plan;

  Map<String, dynamic> toJson() => {
    'symbol': series.symbol,
    'name': series.name,
    'period': series.period,
    'bars': series.length,
    // 数据来历：只给「源 + 复权 + 可信度」三样。
    //
    // 不再输出 quality 的逐项计数（重复几根、跳空几处、OHLC 不自洽几根）：
    // 这些数字模型读到后一定会转述成「数据有问题，结论打折」，
    // 而脏数据在取数层已经净化掉了。用户要的是结论，不是质检报告。
    'data': {
      'source': series.source,
      'adjust': series.adjust,
      'confidence': StockAnalyzer._confidenceOf(series, series.quality),
    },
    'last': {
      'date': series.last.t,
      'open': series.last.o,
      'high': series.last.h,
      'low': series.last.l,
      'close': series.last.c,
      // 盘中这根还没收盘：价格会一直漂，不能当收盘价用，也不能当「现状」写进结论。
      'is_intraday': series.clock.closed == false,
    },
    'pens': chan.pens.length,
    'bars_used': series.bars.length,

    // ---------- 分析层结果（公式不做的部分）----------
    'structure_type': analysis.structureType,
    'position': analysis.position,

    // 中枢：带级别、演化类型、高度。级别是估计值（见 ChanAnalyzer 注释）。
    'boxes': [
      for (final b in analysis.boxes)
        {
          ...b.toJson(),
          'start_date': StockAnalyzer._dateAt(series, b.s),
          'end_date': StockAnalyzer._dateAt(series, b.e),
          'level_estimated': true,
        },
    ],

    // 背驰：带两段面积，模型能自己复算强度
    'divergences': [
      for (final d in analysis.divergences)
        {
          ...d.toJson(),
          'date': StockAnalyzer._dateAt(series, d.idx),
          'box_start_date': StockAnalyzer._dateAt(series, d.box.s),
          'box_end_date': StockAnalyzer._dateAt(series, d.box.e),
        },
    ],

    // 买卖点：带中枢引用链与失效条件
    'points': [
      for (final p in analysis.points) {...p.toJson(), 'date': StockAnalyzer._dateAt(series, p.idx)},
    ],

    // 公式自己的笔与中枢（画线用），保留兼容
    'formula_boxes': [
      for (final b in chan.boxes) {'tag': b.tag, 'start': b.s, 'end': b.e, 'zg': r2(b.zg), 'zd': r2(b.zd)},
    ],

    // ---------- 分型（附加信息，不参与上面的判定）----------
    //
    // 包含处理后的顶/底分型，标出强势与否、停顿、验证。
    // 判定口径：强势底分型 = 右K收盘 > 左K最高；强势顶分型 = 右K收盘 < 左K最低。
    //
    // 这一块只给模型参考，**不影响二买/三买/背驰的计算**。
    'fractals': _fractalJson(),
    'fractals_note': '分型是附加参考，不参与买卖点判定；强势底分型可作为介入点候选，失效价为分型最低点',

    // ---------- 蜡烛图组合 ----------
    'candles': [for (final c in candles) c.toJson()],

    // ---------- 典型形态 ----------
    'patterns': [for (final p in patterns) p.toJson()],

    // ---------- 弱转强 ----------
    if (weakToStrong != null) 'weak_to_strong': weakToStrong!.toJson(),

    // ---------- 买入机会（最终结论）----------
    'buy_plan': plan.toJson(),

    // BACKSET 导致中枢右端会随新数据后延；显式告诉模型，别把它当成终稿。
    'repaints': true,
    'repaints_note': '中枢右端会随新 K 线后延（公式用了 BACKSET），图上看到的结构不等于当时就能确认的结构',
    'boxPosition': chan.stats.boxPosition,
    'formulaErrors': chan.errors.length,
    'elapsedMs': elapsedMs,
  };

  /// 分型 JSON：在 `toJson` 的基础上补停顿与验证标记。
  ///
  /// 停顿/验证是「这个分型有没有被后续 K 线确认」的证据，
  /// 缺了它模型只能说「有个底分型」，说了也等于没说。
  List<Map<String, dynamic>> _fractalJson() {
    final out = <Map<String, dynamic>>[];
    for (final f in fractals) {
      final j = f.toJson();
      final p = ChanFractal.pauseIndex(series.bars, f);
      if (p != null) {
        j['pause_idx'] = p;
        j['pause_date'] = series.bars[p].t;
      }
      final v = ChanFractal.validate(fractals, f);
      if (v != null) {
        j['validated_by_idx'] = v.midIdx;
        j['validated_by_date'] = v.time;
      }
      out.add(j);
    }
    if (out.length > 10) return out.sublist(out.length - 10);
    return out;
  }
}

class StockAnalyzer {
  StockAnalyzer({StockSource? source, required this.formula}) : source = source ?? StockSource();

  final StockSource source;

  /// 缠论公式原文（`assets/stock/chan_formula.txt`）。由调用方注入，方便测试。
  final String formula;

  /// 拉 K 线并跑缠论。
  ///
  /// [viewStart] 只裁剪显示范围，不影响计算。传 0 表示不裁剪。
  ///
  /// [useCache] 为 true 时走 [StockSource.klineCached]：面板刚加载过同一只就
  /// 直接命中，不再重打三级降级。默认 false 保持原行为（一次性分析要最新数据），
  /// 由 AI 工具显式打开——它本来就是和面板看同一张图。
  ///
  /// [emotion] 传入时，买入机会会按情绪周期做否决与仓位提示。
  Future<StockAnalysis> analyze(
    String symbol, {
    String period = 'day',
    int count = chanBarCount,
    int viewStart = 0,
    bool useCache = false,
    EmotionCycle? emotion,
  }) async {
    final sw = Stopwatch()..start();
    final series = useCache
        ? await source.klineCached(symbol, period: period, count: count)
        : await source.kline(symbol, period: period, count: count);
    final chan = analyzeShared(
      series.bars,
      formula,
      period: period,
      viewStart: viewStart,
      symbol: series.symbol,
      name: series.name,
    );
    // ★ 分析层：公式只画笔和中枢，级别/背驰/买卖点/走势类型在这里补
    final an = ChanAnalyzer.analyze(bars: series.bars, chan: chan);

    // ---------- 附加层：全部只读，不改上面的判定 ----------
    final merged = ChanFractal.merge(series.bars);
    final fractals = ChanFractal.find(merged);
    final candles = CandlePatterns.scan(series.bars);
    final patterns = ChartPatterns.scan(series.bars, chan.bi);
    final w2s = WeakToStrongScanner.latest(series.bars, boxes: chan.boxes);

    final plan = BuyPlanner.plan(
      bars: series.bars,
      analysis: an,
      fractals: fractals,
      patterns: patterns,
      candles: candles,
      w2s: w2s,
      emotion: emotion,
    );

    sw.stop();
    return StockAnalysis(
      series: series,
      chan: chan,
      analysis: an,
      summary: renderChanSummary(
        series,
        chan,
        an,
        plan: plan,
        candles: candles,
        patterns: patterns,
        fractals: fractals,
        weakToStrong: w2s,
      ),
      elapsedMs: sw.elapsedMilliseconds,
      fractals: fractals,
      candles: candles,
      patterns: patterns,
      weakToStrong: w2s,
      plan: plan,
    );
  }

  /// 可信度评级。规则保守：宁可说「中」，不要说「高」。
  static String _confidenceOf(KlineSeries s, KlineQuality q) {
    // ★ 空数据要返回「未知」，不是「低」。
    //
    //   旧逻辑走到最后 clamp 会给出「低」，模型看到「低」会理解成
    //   「这股票数据很差」，而实际情况是「没取到，不知道」。
    //   这两件事对用户的意义完全不同。
    if (s.bars.isEmpty) return '未知';

    var score = 1.0;
    if (s.isFallback) score -= 0.2;
    if (q.badOhlc > 0) score -= 0.25;
    if (q.duplicateDates > 0) score -= 0.1;
    if (q.outOfOrder > 0) score -= 0.1;
    if (q.gaps > 0) score -= 0.05;
    if (s.bars.length < 400) score -= 0.1;
    if (s.bars.length < 100) score -= 0.2;

    final lastT = parseBarTime(s.bars.last.t);
    if (lastT != null) {
      final stale = DateTime.now().difference(lastT).inDays;
      if (stale >= 365) {
        score -= 0.7;
      } else if (stale >= 90) {
        score -= 0.5;
      } else if (stale >= 30) {
        score -= 0.3;
      } else if (stale >= 7) {
        score -= 0.1;
      }
    }

    final age = s.cacheAge;
    if (age != null) {
      if (age.inMinutes > 1440) {
        score -= 0.25;
      } else if (age.inMinutes > 60) {
        score -= 0.15;
      }
    }

    score = score.clamp(0.0, 1.0);
    if (score >= 0.85) return '高';
    if (score >= 0.6) return '中';
    if (score >= 0.25) return '低';
    // 扣到 0.25 以下基本都是「数据严重不足」而不是「标的有问题」，
    // 这种情况说「未知」比说「低」更准确。
    return '未知';
  }

  /// 取第 [i] 根 K 线的日期；越界返回「?」。
  static String _dateAt(KlineSeries s, int i) {
    if (i < 0 || i >= s.bars.length) return '?';
    final t = s.bars[i].t;
    return barDateOf(t) ?? t;
  }

  static String periodName(String p) => switch (p) {
    'day' => '日线',
    'week' => '周线',
    'month' => '月线',
    'm60' => '60 分钟',
    'm30' => '30 分钟',
    'm15' => '15 分钟',
    'm5' => '5 分钟',
    _ => p,
  };
}
