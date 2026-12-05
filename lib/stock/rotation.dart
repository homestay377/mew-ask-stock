/// 主线轮动：把「今天哪个板块强」深化成「板块之间的相对位置怎么变」。
///
/// ## 这个文件解决什么问题
///
/// `mainline.dart` 只回答「今天谁强」。用户真正要问的是：
///
///  - 现有主线还在延续吗？支持它的证据是增强还是减弱？
///  - 哪个板块在悄悄变强？是单日异动还是跨日持续？
///  - 旧主线走弱和新方向增强是否同时出现？
///  - 这是全市场普涨，还是真的有钱在换方向？
///
/// 这些问题的共同点是：**必须比较两天以上的数据**。所以本文件只消费
/// `LifeLine` 已经归档的逐日序列，不新增任何行情请求。
///
/// ## 三条纪律
///
///  1. **只算相对位置，不改判定**：不碰 `MainlineScanner._stage()`，
///     不碰 `established`，不碰 `score`。轮动状态是**并列的第二个视角**。
///  2. **数据不足就说不足**：少于 2 天归档直接返回 `数据不足`，
///     不用单日数据假装有趋势。
///  3. **不把「掉出榜单」当成「资金撤离」**：归档只记录每天扫描的前 N 个板块
///     （见 `LifeLine._recordOf`），掉出前 N 名不等于没人买。这条必须写进输出。
///
/// ## 与 `LifeStats` 的分工
///
/// `LifeStats`（life_line.dart）算的是**单板块**的跨日事实：
/// 连续放量几天、涨停家数序列、在榜几天。
///
/// 本文件算的是**板块之间**的相对变化：
/// 排名升降、成交额占比变化、新旧方向的此消彼长。
library;

import 'life_line.dart';

/// 轮动状态。**只有五种，且第五种是「数据不足」**——不给模糊地带。
enum RotationState {
  /// 现有主线仍有多项相互支持的证据。
  continuing('主线延续'),

  /// 新方向在增强，但不足以确认替代旧主线。
  watching('轮动观察'),

  /// 旧方向持续减弱 + 新方向持续增强，多个维度互相印证。
  switching('切换证据增强'),

  /// 板块表现主要受全市场状态影响，不宜归因到单一主线。
  broadMarket('市场整体影响'),

  /// 历史覆盖不足，无法判断。
  insufficient('数据不足');

  const RotationState(this.label);
  final String label;
}

/// 一个板块的跨日位置变化。
class SectorShift {
  SectorShift({
    required this.name,
    required this.sharePctNow,
    required this.sharePctPrev,
    required this.rankNow,
    required this.rankPrev,
    required this.limitUpNow,
    required this.limitUpPrev,
    required this.leaderChgNow,
    required this.leaderChgPrev,
  });

  final String name;

  /// 占全市场成交额比重（%）。null = 该日未记录。
  final double? sharePctNow;
  final double? sharePctPrev;

  /// 排名（1 = 成交额占比最大）。null = 该日不在归档榜单内。
  final int? rankNow;
  final int? rankPrev;

  final int? limitUpNow;
  final int? limitUpPrev;

  final double? leaderChgNow;
  final double? leaderChgPrev;

  /// 占比变化（百分点）。两天都有值才算，否则 null。
  double? get shareDelta {
    final a = sharePctNow;
    final b = sharePctPrev;
    if (a == null || b == null) return null;
    return double.parse((a - b).toStringAsFixed(2));
  }

  /// 排名变化：正数 = 名次后退（变弱），负数 = 名次前进（变强）。
  int? get rankDelta {
    final a = rankNow;
    final b = rankPrev;
    if (a == null || b == null) return null;
    return a - b;
  }

  /// 新进入榜单（昨天没有，今天有）。
  bool get isNewEntry => rankNow != null && rankPrev == null;

  /// 掉出榜单（昨天有，今天没有）。**不等于资金撤离**，只是没进前 N 名。
  bool get isDropped => rankNow == null && rankPrev != null;

  Map<String, dynamic> toJson() => {
    'name': name,
    if (rankNow != null) 'rank_now': rankNow,
    if (rankPrev != null) 'rank_prev': rankPrev,
    if (rankDelta != null) 'rank_delta': rankDelta,
    if (sharePctNow != null) 'share_now': sharePctNow,
    if (sharePctPrev != null) 'share_prev': sharePctPrev,
    if (shareDelta != null) 'share_delta': shareDelta,
    if (limitUpNow != null) 'limit_up_now': limitUpNow,
    if (limitUpPrev != null) 'limit_up_prev': limitUpPrev,
    if (isNewEntry) 'new_entry': true,
    if (isDropped) 'dropped': true,
  };
}

/// 轮动分析结果。
class RotationResult {
  RotationResult({
    required this.state,
    required this.today,
    required this.prevDay,
    required this.marketEvidence,
    required this.stronger,
    required this.weaker,
    required this.entered,
    required this.dropped,
    required this.supports,
    required this.against,
    required this.unknown,
    required this.coveredDays,
  });

  final RotationState state;

  /// 参与比较的两天（`yyyy-MM-dd`）。不足两天时为 null。
  final String? today;
  final String? prevDay;

  /// 市场层事实（成交额环比、涨跌家数等）。只有能确认的才写。
  final List<String> marketEvidence;

  /// 相对变强的板块（按排名前进 / 占比上升排序）。
  final List<SectorShift> stronger;

  /// 相对变弱的板块。
  final List<SectorShift> weaker;

  /// 今天新进榜单的板块。
  final List<SectorShift> entered;

  /// 昨天在榜、今天掉出的板块。
  final List<SectorShift> dropped;

  /// 支持当前状态判定的证据。
  final List<String> supports;

  /// 反对当前状态判定的证据（必须写，不能只列支持）。
  final List<String> against;

  /// 无法确认的部分，每条说明缺什么。
  final List<String> unknown;

  /// 实际参与分析的历史天数。
  final int coveredDays;

  bool get isEmpty => state == RotationState.insufficient && supports.isEmpty;

  Map<String, dynamic> toJson() => {
    'state': state.name,
    'state_label': state.label,
    if (today != null) 'today': today,
    if (prevDay != null) 'prev_day': prevDay,
    'covered_days': coveredDays,
    if (marketEvidence.isNotEmpty) 'market': marketEvidence,
    if (stronger.isNotEmpty) 'stronger': [for (final s in stronger) s.toJson()],
    if (weaker.isNotEmpty) 'weaker': [for (final s in weaker) s.toJson()],
    if (entered.isNotEmpty) 'entered': [for (final s in entered) s.toJson()],
    if (dropped.isNotEmpty) 'dropped': [for (final s in dropped) s.toJson()],
    'supports': supports,
    'against': against,
    if (unknown.isNotEmpty) 'unknown': unknown,
    'note': '掉出榜单不等于资金撤离——归档只记录当日扫描的前 N 个板块',
  };
}

/// 轮动分析入口。
class RotationAnalyzer {
  const RotationAnalyzer._();

  /// 判定「持续增强」需要连续几天的证据。
  ///
  /// 2 天：一天是噪音，两天只是方向，三天才算「持续」。
  static const minStreakDays = 2;

  /// 成交额占比变化超过多少个百分点，才算「有意义的变化」。
  ///
  /// 1.0 个百分点：占比从 5% 到 6% 这种量级才值得说，0.2% 的抖动不算。
  static const shareDeltaThreshold = 1.0;

  /// 全市场成交额环比超过这个百分比，视为「整体放量」。
  static const broadAmountPct = 10.0;

  /// 分析轮动。
  ///
  /// [records] 必须按日期升序（`LifeLine.recent` 的返回顺序）。
  /// 少于 2 条直接返回「数据不足」——不用单日数据假装有趋势。
  static RotationResult analyze(List<LifeRecord> records) {
    if (records.length < 2) {
      return RotationResult(
        state: RotationState.insufficient,
        today: records.isEmpty ? null : records.last.date,
        prevDay: null,
        marketEvidence: const [],
        stronger: const [],
        weaker: const [],
        entered: const [],
        dropped: const [],
        supports: const [],
        against: const [],
        unknown: [
          records.isEmpty
              ? '还没有任何归档记录（打开 App 后每晚才会归档一行）'
              : '只有 1 天归档（${records.first.date}），无法比较前后变化',
          '需要至少 2 个交易日的归档才能判断轮动',
        ],
        coveredDays: records.length,
      );
    }

    final now = records.last;
    final prev = records[records.length - 2];

    // ---- 1. 排名：按占全市场成交额比重降序 ----
    final rankNow = _rankMap(now);
    final rankPrev = _rankMap(prev);

    // ---- 2. 所有出现过的板块名 ----
    final names = <String>{
      for (final s in now.sectors) s.name,
      for (final s in prev.sectors) s.name,
    };

    final shifts = <SectorShift>[];
    for (final n in names) {
      final a = now.sector(n);
      final b = prev.sector(n);
      shifts.add(
        SectorShift(
          name: n,
          sharePctNow: a?.sharePct,
          sharePctPrev: b?.sharePct,
          rankNow: rankNow[n],
          rankPrev: rankPrev[n],
          limitUpNow: a?.limitUp,
          limitUpPrev: b?.limitUp,
          leaderChgNow: a?.leaderChangePct,
          leaderChgPrev: b?.leaderChangePct,
        ),
      );
    }

    // ---- 3. 分组 ----
    final stronger = shifts.where(_isStronger).toList()
      ..sort((a, b) => (b.shareDelta ?? 0).compareTo(a.shareDelta ?? 0));
    final weaker = shifts.where(_isWeaker).toList()
      ..sort((a, b) => (a.shareDelta ?? 0).compareTo(b.shareDelta ?? 0));
    final entered = shifts.where((s) => s.isNewEntry).toList();
    final dropped = shifts.where((s) => s.isDropped).toList();

    // ---- 4. 市场层事实 ----
    final marketEvidence = <String>[];
    final mktNow = now.marketAmountYi;
    final mktPrev = prev.marketAmountYi;
    double? mktDelta;
    if (mktNow != null && mktPrev != null && mktPrev > 0) {
      mktDelta = (mktNow - mktPrev) / mktPrev * 100;
      marketEvidence.add(
        '两市成交额 ${mktNow.toStringAsFixed(0)} 亿'
        '（前一日 ${mktPrev.toStringAsFixed(0)} 亿，环比 '
        '${mktDelta >= 0 ? '+' : ''}${mktDelta.toStringAsFixed(1)}%）',
      );
    } else {
      marketEvidence.add('两市成交额缺失，无法判断整体是否放量');
    }

    // ---- 5. 状态判定 ----
    final (state, supports, against) = _judge(
      stronger: stronger,
      weaker: weaker,
      entered: entered,
      mktDelta: mktDelta,
      records: records,
    );

    // ---- 6. 无法确认的部分 ----
    final unknown = <String>[];
    if (records.length < 5) {
      unknown.add('只有 ${records.length} 天归档，跨日趋势的可信度有限（建议 ≥5 天）');
    }
    final missingShare = shifts.where((s) => s.sharePctNow == null || s.sharePctPrev == null).length;
    if (missingShare > 0) {
      unknown.add('$missingShare 个板块的成交额占比有缺失，未参与比较');
    }
    if (mktDelta == null) {
      unknown.add('市场成交额缺失，无法区分「板块自身走强」与「全市场普涨」');
    }
    if (dropped.isNotEmpty) {
      unknown.add(
        '${dropped.map((s) => s.name).join('、')} 掉出榜单——'
        '归档只记录每日扫描的前 N 个板块，这不等于资金撤离',
      );
    }

    return RotationResult(
      state: state,
      today: now.date,
      prevDay: prev.date,
      marketEvidence: marketEvidence,
      stronger: stronger,
      weaker: weaker,
      entered: entered,
      dropped: dropped,
      supports: supports,
      against: against,
      unknown: unknown,
      coveredDays: records.length,
    );
  }

  /// 按占全市场成交额比重降序排名。没有 sharePct 的板块不进排名。
  static Map<String, int> _rankMap(LifeRecord r) {
    final withShare = <({String name, double share})>[];
    for (final s in r.sectors) {
      final sh = s.sharePct;
      if (sh == null) continue;
      withShare.add((name: s.name, share: sh));
    }
    withShare.sort((a, b) => b.share.compareTo(a.share));
    final out = <String, int>{};
    for (var i = 0; i < withShare.length; i++) {
      out[withShare[i].name] = i + 1;
    }
    return out;
  }

  /// 变强：排名前进 ≥1 位，或占比上升超过阈值。
  static bool _isStronger(SectorShift s) {
    final rd = s.rankDelta;
    final sd = s.shareDelta;
    if (rd != null && rd <= -1) return true;
    if (sd != null && sd >= shareDeltaThreshold) return true;
    return false;
  }

  /// 变弱：排名后退 ≥1 位，或占比下降超过阈值。
  static bool _isWeaker(SectorShift s) {
    final rd = s.rankDelta;
    final sd = s.shareDelta;
    if (rd != null && rd >= 1) return true;
    if (sd != null && sd <= -shareDeltaThreshold) return true;
    return false;
  }

  /// 状态判定。返回 `(状态, 支持证据, 反对证据)`。
  ///
  /// **注意这里的判定顺序**：先排除「全市场普涨」，因为那是最容易误判的情形——
  /// 所有板块都涨的时候，说「某个板块是主线」是错的。
  static (RotationState, List<String>, List<String>) _judge({
    required List<SectorShift> stronger,
    required List<SectorShift> weaker,
    required List<SectorShift> entered,
    required double? mktDelta,
    required List<LifeRecord> records,
  }) {
    final supports = <String>[];
    final against = <String>[];

    // ---- 情形 A：全市场明显放量，且多数板块同步走强 → 不宜归因单一主线 ----
    final broadUp = mktDelta != null && mktDelta >= broadAmountPct;
    if (broadUp && stronger.length >= 3) {
      supports.add(
        '全市场成交额环比 +${mktDelta.toStringAsFixed(1)}%，'
        '同时 ${stronger.length} 个板块占比上升',
      );
      against.add('这种普涨更像整体风险偏好回升，而不是某条主线独占资金');
      return (RotationState.broadMarket, supports, against);
    }

    // ---- 情形 B：有板块连续多日变强 + 旧方向变弱 → 切换证据增强 ----
    final persistentStrong = <SectorShift>[];
    for (final s in stronger) {
      final streak = LifeStats.expandStreak(records, s.name);
      if (streak >= minStreakDays) {
        persistentStrong.add(s);
        supports.add(
          '${s.name} 排名 ${s.rankPrev}→${s.rankNow}，'
          '占比 ${_pct(s.sharePctPrev)}→${_pct(s.sharePctNow)}，'
          '已连续 $streak 日放量',
        );
      }
    }

    if (persistentStrong.isNotEmpty && weaker.isNotEmpty) {
      for (final w in weaker.take(2)) {
        against.add(
          '${w.name} 排名 ${w.rankPrev}→${w.rankNow}，'
          '占比 ${_pct(w.sharePctPrev)}→${_pct(w.sharePctNow)}，相对走弱',
        );
      }
      return (RotationState.switching, supports, against);
    }

    // ---- 情形 C：新方向持续变强，但没有旧方向明显走弱 → 轮动观察 ----
    if (persistentStrong.isNotEmpty) {
      if (weaker.isEmpty) {
        against.add('还没有旧方向明显走弱的证据，暂不能说是「切换」');
      }
      for (final e in entered.take(2)) {
        supports.add('${e.name} 新进榜单（昨日不在前 N 名）');
      }
      return (RotationState.watching, supports, against);
    }

    // ---- 情形 D：昨天的头部板块今天还在头部 → 主线延续 ----
    final head = _headSectors(records);
    if (head.isNotEmpty) {
      for (final h in head) {
        supports.add('$h 连续 ${LifeStats.presenceDays(records, h)} 天在榜，位置未见明显后退');
      }
      final anyWeaker = weaker.any((w) => head.contains(w.name));
      if (anyWeaker) {
        against.add('头部板块中已有占比下滑，延续性需要继续观察');
      }
      return (RotationState.continuing, supports, against);
    }

    // ---- 情形 E：既没有持续变强也没有明显变弱 ----
    against.add('既没有板块连续放量，也没有板块明显走弱');
    return (RotationState.insufficient, supports, against);
  }

  /// 最近一天占比最高的前两个板块名。
  static List<String> _headSectors(List<LifeRecord> records) {
    if (records.isEmpty) return const [];
    final last = records.last;
    final withShare = <({String name, double share})>[];
    for (final s in last.sectors) {
      final sh = s.sharePct;
      if (sh == null) continue;
      withShare.add((name: s.name, share: sh));
    }
    if (withShare.isEmpty) return const [];
    withShare.sort((a, b) => b.share.compareTo(a.share));
    return [for (final x in withShare.take(2)) x.name];
  }

  static String _pct(double? v) => v == null ? '—' : '${v.toStringAsFixed(1)}%';
}

/// 渲染成给模型读的中文块。数据不足时也输出，但明确说明缺什么。
String renderRotation(RotationResult r) {
  final b = StringBuffer();
  b.writeln('【主线轮动】${r.state.label}');

  if (r.today != null && r.prevDay != null) {
    b.writeln('比较区间：${r.prevDay} → ${r.today}（共 ${r.coveredDays} 天归档）');
  } else {
    b.writeln('历史覆盖：${r.coveredDays} 天');
  }

  if (r.marketEvidence.isNotEmpty) {
    for (final e in r.marketEvidence) {
      b.writeln('市场：$e');
    }
  }

  if (r.stronger.isNotEmpty) {
    b.writeln('相对变强：');
    for (final s in r.stronger.take(4)) {
      b.writeln(
        '  ${s.name} 排名 ${s.rankPrev ?? '—'}→${s.rankNow ?? '—'}'
        '，占比 ${_pctOf(s.sharePctPrev)}→${_pctOf(s.sharePctNow)}',
      );
    }
  }

  if (r.weaker.isNotEmpty) {
    b.writeln('相对变弱：');
    for (final s in r.weaker.take(4)) {
      b.writeln(
        '  ${s.name} 排名 ${s.rankPrev ?? '—'}→${s.rankNow ?? '—'}'
        '，占比 ${_pctOf(s.sharePctPrev)}→${_pctOf(s.sharePctNow)}',
      );
    }
  }

  if (r.entered.isNotEmpty) {
    b.writeln('新进榜单：${r.entered.map((s) => s.name).join('、')}');
  }
  if (r.dropped.isNotEmpty) {
    b.writeln('掉出榜单：${r.dropped.map((s) => s.name).join('、')}（不等于资金撤离）');
  }

  if (r.supports.isNotEmpty) {
    b.writeln('支持证据：');
    for (final s in r.supports) {
      b.writeln('  · $s');
    }
  }
  if (r.against.isNotEmpty) {
    b.writeln('反对证据：');
    for (final s in r.against) {
      b.writeln('  · $s');
    }
  }
  if (r.unknown.isNotEmpty) {
    b.writeln('无法确认：');
    for (final s in r.unknown) {
      b.writeln('  · $s');
    }
  }

  b.writeln('说明：这是跨日事实的比较，不是预测；掉出榜单不等于资金撤离。');
  return b.toString().trimRight();
}

String _pctOf(double? v) => v == null ? '—' : '${v.toStringAsFixed(1)}%';
