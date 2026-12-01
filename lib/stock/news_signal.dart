/// 消息面「钱投票」判定。
///
/// ## 用户口径（2026-12-01）
/// 「支持上涨的消息」不是我认为是利好的消息，而是**市场已经用钱投票认作利好**的消息，
/// 并且后续在这个方向上还有继续发酵的可能性和语料。
///
/// ## 做法
/// 不问「这条消息是利好还是利空」（那是判断，AI 会编），只问三件可验证的事：
///  1. **事件时间**：这条消息发生在哪一天
///  2. **钱投票**：消息后 1~3 个交易日的涨跌与量能变化——这是客观发生的事实
///  3. **还在发酵**：同一题材方向后续是否还有新语料进来
///
/// 全部基于数据和日期，可复算。利好/利空的定性交给 AI，这里只给证据。
library;

import 'chanlun.dart';
import 'theme_tags.dart';

/// 一条消息与市场反应的配对结果。
class NewsReaction {
  NewsReaction({
    required this.title,
    required this.date,
    required this.tier,
    required this.tierLabel,
    required this.keyword,
    this.nextDayPct,
    this.next3DayPct,
    this.volumeRatio,
    this.votedBull,
    this.note,
  });

  final String title;

  /// 消息日期 `yyyy-MM-dd`。
  final String date;

  /// 题材档位 1~4，0 = 未分类。
  final int tier;
  final String tierLabel;
  final String? keyword;

  /// 消息后首个交易日的涨跌幅（%）。
  final double? nextDayPct;

  /// 消息后 3 个交易日累计涨跌幅（%）。
  final double? next3DayPct;

  /// 消息后首日成交量 / 前 5 日均量。
  final double? volumeRatio;

  /// 钱投票结论：true=资金认作利好，false=不认，null=没数据。
  final bool? votedBull;

  final String? note;

  Map<String, dynamic> toJson() => {
    'title': title,
    'date': date,
    'tier': tier,
    'tier_label': tierLabel,
    if (keyword != null) 'keyword': keyword,
    if (nextDayPct != null) 'next_day_pct': double.parse(nextDayPct!.toStringAsFixed(2)),
    if (next3DayPct != null) 'next_3day_pct': double.parse(next3DayPct!.toStringAsFixed(2)),
    if (volumeRatio != null) 'volume_ratio': double.parse(volumeRatio!.toStringAsFixed(2)),
    if (votedBull != null) 'voted_bull': votedBull,
    if (note != null) 'note': note,
  };
}

/// 发酵判定。
class FermentationResult {
  FermentationResult({
    required this.direction,
    required this.bars,
    required this.tierBreakdown,
    required this.verdict,
    required this.evidence,
  });

  /// 发酵方向（命中的最高档题材名）。
  final String? direction;

  /// 已发酵几个交易日（从首条语料算起）。
  final int bars;

  /// 各档位语料条数。
  final Map<String, int> tierBreakdown;

  /// `在发酵` / `一次性事件` / `证据不足`
  final String verdict;

  final List<String> evidence;

  Map<String, dynamic> toJson() => {
    if (direction != null) 'direction': direction,
    'span_days': bars,
    'tier_breakdown': tierBreakdown,
    'verdict': verdict,
    'evidence': evidence,
  };
}

class NewsSignalAnalyzer {
  NewsSignalAnalyzer._();

  /// 「钱投票认作利好」的阈值：消息后首日涨幅 > 2% 且 量比 > 1.2。
  static const votePctThreshold = 2.0;
  static const voteVolumeThreshold = 1.2;

  /// 判断某条消息之后的市场反应。
  ///
  /// [bars] 是该股日线（时间升序），[msgDate] 是 `yyyy-MM-dd`。
  static NewsReaction react({
    required String title,
    required String msgDate,
    required List<Bar> bars,
  }) {
    final hit = ThemeTagger.tag(title);

    // 找到消息日期之后的第一个交易日
    var idx = -1;
    for (var i = 0; i < bars.length; i++) {
      final d = bars[i].t;
      final date = d.length >= 10 ? d.substring(0, 10) : d;
      if (date.compareTo(msgDate) > 0) {
        idx = i;
        break;
      }
    }

    if (idx < 0) {
      // 消息之后还没有交易日：正常，不是错误
      return NewsReaction(
        title: title,
        date: msgDate,
        tier: hit.tier,
        tierLabel: hit.matched,
        keyword: hit.keyword,
        note: '消息之后还没有新的交易日，无法判断市场反应',
      );
    }

    final bar = bars[idx];
    final prev = bars[idx - 1];
    final nextDayPct = prev.c == 0 ? null : (bar.c - prev.c) / prev.c * 100;

    // 量比：消息日成交量 / 前 5 日均量
    double? volRatio;
    if (idx >= 6) {
      var sum = 0.0;
      for (var k = idx - 5; k < idx; k++) {
        sum += bars[k].v;
      }
      final avg = sum / 5;
      if (avg > 0) volRatio = bar.v / avg;
    }

    // 3 日累计
    double? n3;
    final end = idx + 2 < bars.length ? idx + 2 : bars.length - 1;
    if (end > idx - 1 && prev.c > 0) {
      n3 = (bars[end].c - prev.c) / prev.c * 100;
    }

    bool? voted;
    if (nextDayPct != null && volRatio != null) {
      voted = nextDayPct > votePctThreshold && volRatio > voteVolumeThreshold;
    } else if (nextDayPct != null) {
      voted = nextDayPct > votePctThreshold;
    }

    return NewsReaction(
      title: title,
      date: msgDate,
      tier: hit.tier,
      tierLabel: hit.matched,
      keyword: hit.keyword,
      nextDayPct: nextDayPct,
      next3DayPct: n3,
      volumeRatio: volRatio,
      votedBull: voted,
    );
  }

  /// 判断一组消息是否在「发酵」。
  ///
  /// 发酵 = 同一方向上语料不止一条，且跨越多个交易日。
  static FermentationResult judge(List<NewsReaction> reactions) {
    final classified = reactions.where((r) => r.tier > 0 && r.tier <= 4).toList();
    final breakdown = <String, int>{};
    for (final r in classified) {
      breakdown[r.tierLabel] = (breakdown[r.tierLabel] ?? 0) + 1;
    }

    if (classified.isEmpty) {
      return FermentationResult(
        direction: null,
        bars: 0,
        tierBreakdown: breakdown,
        verdict: '证据不足',
        evidence: ['没有可归类的消息，无法判断方向'],
      );
    }

    // 方向 = 条数最多的档位里的最高档
    final topTier = classified.map((r) => r.tier).reduce((a, b) => a < b ? a : b);
    final dir = classified.firstWhere((r) => r.tier == topTier).tierLabel;

    final dates = classified.map((r) => r.date).toList()..sort();

    final voted = classified.where((r) => r.votedBull == true).length;
    final rejected = classified.where((r) => r.votedBull == false).length;

    final ev = <String>[
      '同方向语料 ${classified.length} 条，跨 ${dates.first}~${dates.last}',
      if (voted > 0) '$voted 条消息后资金认作利好（首日涨>${votePctThreshold.toStringAsFixed(0)}% 且放量）',
      if (rejected > 0) '$rejected 条消息后资金不认（未达涨幅或未放量）',
    ];

    String verdict;
    if (classified.length >= 3 && dates.first != dates.last && voted > rejected) {
      verdict = '在发酵';
    } else if (classified.length == 1) {
      verdict = '一次性事件';
    } else if (voted > rejected) {
      verdict = '在发酵';
    } else {
      verdict = '证据不足';
    }

    return FermentationResult(
      direction: dir,
      bars: classified.length,
      tierBreakdown: breakdown,
      verdict: verdict,
      evidence: ev,
    );
  }
}

/// 渲染成给模型读的中文块。
String renderNewsSignal({
  required List<NewsReaction> reactions,
  required FermentationResult fermentation,
}) {
  final b = StringBuffer();
  b.writeln('【消息面 · 钱投票与发酵】');

  if (reactions.isEmpty) {
    b.writeln('没有可分析的消息。');
    return b.toString().trimRight();
  }

  b.writeln('发酵判断：${fermentation.verdict}'
      '${fermentation.direction != null ? '（方向 ${fermentation.direction}）' : ''}');
  for (final e in fermentation.evidence) {
    b.writeln('  · $e');
  }

  if (fermentation.tierBreakdown.isNotEmpty) {
    final parts = fermentation.tierBreakdown.entries.map((e) => '${e.key} ${e.value} 条').join(' · ');
    b.writeln('档位分布：$parts');
  }

  final shown = reactions.where((r) => r.tier > 0).take(8).toList();
  if (shown.isNotEmpty) {
    b.writeln('逐条钱投票：');
    for (final r in shown) {
      final day = r.nextDayPct == null ? '无数据' : '${r.nextDayPct! >= 0 ? '+' : ''}${r.nextDayPct!.toStringAsFixed(2)}%';
      final vol = r.volumeRatio == null ? '' : ' · 量比 ${r.volumeRatio!.toStringAsFixed(2)}';
      final vote = switch (r.votedBull) {
        true => '资金认',
        false => '资金不认',
        null => '无法判断',
      };
      b.writeln('  [${r.tierLabel}] ${r.date} ${r.title}');
      b.writeln('      次日 $day$vol → $vote');
    }
  }

  final unclassified = reactions.where((r) => r.tier == 0).length;
  if (unclassified > 0) {
    b.writeln('另有 $unclassified 条未归入任何题材档位（词库未覆盖，不做推测）');
  }
  return b.toString().trimRight();
}
