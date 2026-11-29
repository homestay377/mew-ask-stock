/// 把「取数 + 缠论 + 中文摘要」串成一条链，供 AI 工具直接调用。
///
/// 设计原则：**数据属于 App 自己**，不依赖任何界面状态。AI 要什么就现算，
/// 不需要先切面板、也不需要读屏幕。
library;

import 'chan_cache.dart';
import 'chanlun.dart';
import 'data_quality.dart';
import 'numbers.dart';
import 'stock_fundamental.dart';
import 'stock_source.dart';

/// 单个标的的缠论分析结果（含渲染好的中文摘要）。
class StockAnalysis {
  StockAnalysis({required this.series, required this.chan, required this.summary, required this.elapsedMs});

  final KlineSeries series;
  final ChanResult chan;

  /// 给模型读的中文摘要，已包含所有关键数字。
  final String summary;
  final int elapsedMs;

  Map<String, dynamic> toJson() => {
    'symbol': series.symbol,
    'name': series.name,
    'period': series.period,
    'bars': series.length,
    // 数据来历与质量：模型引用结论前必须能看到这些，不能只给干净的数字
    'data': {
      'source': series.source,
      'adjust': series.adjust,
      if (series.fallbackReason != null) 'degraded_reason': series.fallbackReason,
      ...series.clock.toJson(),
      'from_cache': series.fromCache,
      'cache_age': series.cacheAge == null ? null : humanAge(series.cacheAge!),
      'quality': series.quality.toJson(),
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
    // 中枢、背驰、买卖点都带日期：只给索引，模型只能自己换算，还会猜错 ±1 个交易日。
    'boxes': [
      for (final b in chan.boxes)
        {
          'tag': b.tag,
          'start': b.s,
          'end': b.e,
          'start_date': StockAnalyzer._dateAt(series, b.s),
          'end_date': StockAnalyzer._dateAt(series, b.e),
          'zg': r2(b.zg),
          'zd': r2(b.zd),
        },
    ],
    'signals': [
      for (final s in chan.signals)
        {
          'idx': s.idx,
          'date': StockAnalyzer._dateAt(series, s.idx),
          'type': s.type,
          'label': s.label,
          'price': r2(s.price),
          'strength': s.strength,
          // 原始面积一起给：模型才能自己核「哪一段 vs 哪一段」，
          // 而不是只能说「面积是公式内部算的，无法复算」。
          if (s.fromIdx != null) 'from_idx': s.fromIdx,
          if (s.areaPrev != null) 'macd_area_prev': r2(s.areaPrev),
          if (s.areaCur != null) 'macd_area_cur': r2(s.areaCur),
        },
    ],
    'points': [
      for (final p in chan.points)
        {
          'idx': p.idx,
          'date': StockAnalyzer._dateAt(series, p.idx),
          'label': p.label,
          'price': r2(p.price),
          'reason': p.reason,
        },
    ],
    // BACKSET 导致中枢右端会随新数据后延；显式告诉模型，别把它当成终稿。
    'repaints': true,
    'repaints_note': '中枢右端会随新 K 线后延（公式用了 BACKSET），图上看到的结构不等于当时就能确认的结构',
    'boxPosition': chan.stats.boxPosition,
    'formulaErrors': chan.errors.length,
    'elapsedMs': elapsedMs,
  };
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
  Future<StockAnalysis> analyze(
    String symbol, {
    String period = 'day',
    int count = chanBarCount,
    int viewStart = 0,
    bool useCache = false,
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
    sw.stop();
    return StockAnalysis(
      series: series,
      chan: chan,
      summary: renderSummary(series, chan),
      elapsedMs: sw.elapsedMilliseconds,
    );
  }

  /// 渲染成中文摘要。
  ///
  /// ## 与旧版的差别
  ///
  /// 旧版把每个「没有」「拿不到」都写成一行，模型会照抄进回答：
  /// ```
  /// 没有识别到背驰信号。
  /// 没有识别到三类买卖点。
  /// 估值数据拿不到（涨幅/停牌原因，或该标的不适用）
  /// 没有财报数据（ETF、指数、或上市不足一期）
  /// 近期没有上龙虎榜记录
  /// ⚠ 拿不到的数据不要猜，直接告诉用户查不到。
  /// ```
  /// 用户要的是结论，不是这份操作日志。
  ///
  /// 新版口径：
  ///  - **缺失即沉默**：没有信号就整段不出现
  ///  - **故障必须说**：接口失败、降级、单位可疑 —— 影响可信度，必须留
  ///  - **一次说清**：同一类问题合并成一行
  ///  - **给替代**：拿不到估值就说用结构判断，不要只说拿不到
  static String renderSummary(KlineSeries s, ChanResult r) {
    // 空列表直接返回说明，避免 s.last / s.first 抛 RangeError
    if (s.bars.isEmpty) return '【${s.name} ${s.symbol}】本次没有取到 K 线。';

    final b = StringBuffer();
    final last = s.last;
    final q = s.quality;
    final clock = s.clock;

    // ---------- 可信度 ----------
    final conf = _confidenceOf(s, q);
    final intraday = clock.closed == false;

    // ---------- 头部：一句话说清是什么、什么时候、多少钱 ----------
    b.writeln('【${s.name} ${s.symbol} · ${periodName(s.period)}】');
    b.writeln(
      '${intraday ? '现价' : '收盘'} ${fmtNum(last.c)}'
      '（${_pct(last.c, last.o)}，${displayBarTime(s.period, last.t)}${intraday ? ' 盘中' : ''}）'
      ' · 高 ${fmtNum(last.h)} 低 ${fmtNum(last.l)}',
    );

    // ---------- 数据来历：一行，干净时不啰嗦 ----------
    b.writeln('数据：${_shortProvenance(s, conf)}');

    // ---------- 质量问题：合并、限量，只留最严重的两条 ----------
    if (!q.ok) {
      final picked = _pickIssues(q, maxLines: 2);
      if (picked.isNotEmpty) b.writeln('注意：${picked.join('；')}');
    }

    // ---------- 结构 ----------
    b.writeln('笔 ${r.pens.length} 个，中枢 ${r.boxes.length} 个');
    if (r.boxes.isNotEmpty) {
      b.writeln('中枢：');
      for (final box in r.boxes) {
        b.writeln(
          '  ${box.tag} ${_dateAt(s, box.s)}~${_dateAt(s, box.e)} '
          'ZG=${fmtNum(box.zg)} ZD=${fmtNum(box.zd)}',
        );
      }
    }

    final pos = r.stats.boxPosition;
    if (pos != null && pos.isNotEmpty) b.writeln('现价位置：$pos');

    // ---------- 信号：没有就整段消失 ----------
    if (r.signals.isNotEmpty) {
      b.writeln('背驰 ${r.signals.length} 处：');
      for (final sig in r.signals) {
        b.writeln('  ${sig.label} ${_dateAt(s, sig.idx)} @${fmtNum(sig.price)}（衰减 ${sig.strength}）');
      }
    }

    if (r.points.isNotEmpty) {
      b.writeln('买卖点 ${r.points.length} 个：');
      for (final p in r.points) {
        b.writeln('  ${p.label} ${_dateAt(s, p.idx)} @${fmtNum(p.price)} —— ${p.reason}');
      }
    }

    // ---------- 工具限制：只在真的影响结论时才说 ----------
    if (r.unknownFunctions.isNotEmpty) {
      b.writeln('限制：${r.unknownFunctions.length} 个公式函数未实现，依赖它们的判断不可用');
    }

    if (r.errors.isNotEmpty) {
      b.writeln('限制：公式解析有 ${r.errors.length} 条错误，结果可能不完整');
    }

    return b.toString().trimRight();
  }

  /// 一句话来历。干净的时候只有「tencent·前复权·可信度高」这么短。
  static String _shortProvenance(KlineSeries s, String conf) {
    final parts = <String>['${s.source}·${s.adjust}', '可信度$conf'];
    if (s.fromCache && s.cacheAge != null) {
      parts.add('缓存 ${humanAge(s.cacheAge!)}');
    }
    if (s.isFallback) parts.add('主源降级');
    final clock = s.clock;
    if (clock.closed == false) {
      parts.add('最后一根未收完');
    } else if ((clock.age?.inDays ?? 0) >= 4) {
      parts.add('已 ${clock.age!.inDays} 天未更新');
    }
    return parts.join(' · ');
  }

  /// 可信度评级。规则保守：宁可说「中」，不要说「高」。
  static String _confidenceOf(KlineSeries s, KlineQuality q) {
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
    return '低';
  }

  /// 从质量问题里挑最重要的几条。排序依据：影响结论的程度。
  static List<String> _pickIssues(KlineQuality q, {int maxLines = 2}) {
    const priority = ['日期重复', 'OHLC 不自洽', '时间跳空', '日期倒序', '成交量为负', '样本过少', '没有新数据', '停牌'];
    final picked = <String>[];
    for (final key in priority) {
      for (final issue in q.issues) {
        if (issue.contains(key) && !picked.contains(issue)) {
          picked.add(issue);
          if (picked.length >= maxLines) return picked;
        }
      }
    }
    for (final issue in q.issues) {
      if (!picked.contains(issue)) {
        picked.add(issue);
        if (picked.length >= maxLines) break;
      }
    }
    return picked;
  }

  /// 涨跌幅。基准为 0 时给「—」，不要算出 Infinity。
  static String _pct(double now, double base) {
    if (base == 0 || !base.isFinite) return '—';
    final p = (now - base) / base * 100;
    final sign = p >= 0 ? '+' : '';
    return '$sign${p.toStringAsFixed(2)}%';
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

