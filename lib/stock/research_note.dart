/// 个股研究档案：把「每次重新分析」变成「和上次比，什么变了」。
///
/// ## 解决什么问题
///
/// 在此之前，问同一只股票两次，得到的是两份互不相干的报告。用户没法知道：
///  - 上次说「等站上 71.74」，现在站上了没有？
///  - 上次的中枢是 62.24~71.74，现在变了没有？
///  - 上次说「跌破 62.24 就失效」，现在跌破了吗？
///
/// ## 只存事实，不存 AI 结论
///
/// 这是本文件最重要的一条设计决定。
///
/// 档案里记的是：周期、数据截至日、缠论结构（走势类型/位置/中枢/买卖点）、
/// 关键价位、买入机会的触发与失效条件。
///
/// **不记**：模型说了什么、模型的判断、模型的措辞。
///
/// 理由：如果存了 AI 的话，下次「比较」就变成比较两次措辞——同一个事实，
/// 模型换句话说是常事，比出来全是噪音。只有比事实，才能看出真的变化。
///
/// ## 落盘
///
/// 照搬 `life_line.dart` 的模式：JSONL、按标的分文件、只追加不覆盖、写失败静默。
/// 不引入 sqflite——一只股票一年也就几十条，文本文件足够。
///
/// 路径：`support/stock/research/{code}.jsonl`
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/paths.dart';
import '../core/util.dart';
import 'buy_opportunity.dart';
import 'chan_analysis.dart';
import 'chanlun.dart';
import 'data_quality.dart';
import 'stock_source.dart';

/// 一条研究档案：某一时刻这只股票的事实快照。
///
/// **不含任何 AI 判断**，只有可复算的事实。
class ResearchNote {
  ResearchNote({
    required this.symbol,
    required this.name,
    required this.period,
    required this.analyzedAt,
    required this.dataAsOf,
    required this.close,
    required this.structureType,
    required this.position,
    required this.boxes,
    required this.points,
    required this.opportunities,
    this.dataSource,
    this.note,
  });

  final String symbol;
  final String name;

  /// 分析周期（`day` / `week` / …）。
  final String period;

  /// 分析发生的时刻（本地时间，ISO8601）。
  final String analyzedAt;

  /// 数据截至日（`yyyy-MM-dd`）。**不是**分析时刻——盘中分析时数据可能滞后。
  final String dataAsOf;

  /// 当时收盘价（盘中则是现价）。
  final double? close;

  /// 走势类型：`趋势` / `盘整` / `无中枢`。
  final String structureType;

  /// 现价相对最后中枢：`中枢上方` / `中枢内` / `中枢下方` / `无中枢`。
  final String position;

  /// 中枢快照（最多保留最近 3 个，够比较结构演变）。
  final List<NoteBox> boxes;

  /// 买卖点快照（最多保留最近 3 个）。
  final List<NotePoint> points;

  /// 买入机会快照（触发价/失效价/目标/级别/失效条件）。
  final List<NoteOpportunity> opportunities;

  /// 数据来源（`tencent` / `sina` / `eastmoney`）。
  final String? dataSource;

  final String? note;

  Map<String, dynamic> toJson() => {
    'symbol': symbol,
    'name': name,
    'period': period,
    'analyzed_at': analyzedAt,
    'data_as_of': dataAsOf,
    if (close != null) 'close': double.parse(close!.toStringAsFixed(2)),
    'structure': structureType,
    'position': position,
    'boxes': [for (final b in boxes) b.toJson()],
    'points': [for (final p in points) p.toJson()],
    'opportunities': [for (final o in opportunities) o.toJson()],
    if (dataSource != null) 'source': dataSource,
    if (note != null) 'note': note,
  };

  static ResearchNote? fromJson(Object? j) {
    if (j is! Map) return null;
    final m = j.cast<String, dynamic>();
    final sym = asStr(m['symbol']);
    if (sym.isEmpty) return null;
    final date = asStr(m['data_as_of']);
    if (date.isEmpty) return null;
    double? d(Object? v) => v is num ? v.toDouble() : null;
    List<T> listOf<T>(Object? raw, T? Function(Object?) f) {
      final out = <T>[];
      if (raw is List) {
        for (final x in raw) {
          final v = f(x);
          if (v != null) out.add(v);
        }
      }
      return out;
    }

    return ResearchNote(
      symbol: sym,
      name: asStr(m['name']),
      period: asStr(m['period']),
      analyzedAt: asStr(m['analyzed_at']),
      dataAsOf: date,
      close: d(m['close']),
      structureType: asStr(m['structure']),
      position: asStr(m['position']),
      boxes: listOf(m['boxes'], NoteBox.fromJson),
      points: listOf(m['points'], NotePoint.fromJson),
      opportunities: listOf(m['opportunities'], NoteOpportunity.fromJson),
      dataSource: m['source']?.toString(),
      note: m['note']?.toString(),
    );
  }
}

/// 中枢快照。
class NoteBox {
  NoteBox({required this.zg, required this.zd, required this.startDate, required this.endDate, required this.level});

  final double zg;
  final double zd;
  final String startDate;
  final String endDate;
  final String level;

  Map<String, dynamic> toJson() => {
    'zg': double.parse(zg.toStringAsFixed(2)),
    'zd': double.parse(zd.toStringAsFixed(2)),
    'from': startDate,
    'to': endDate,
    'level': level,
  };

  static NoteBox? fromJson(Object? j) {
    if (j is! Map) return null;
    final m = j.cast<String, dynamic>();
    final zg = m['zg'];
    final zd = m['zd'];
    if (zg is! num || zd is! num) return null;
    return NoteBox(
      zg: zg.toDouble(),
      zd: zd.toDouble(),
      startDate: asStr(m['from']),
      endDate: asStr(m['to']),
      level: asStr(m['level']),
    );
  }
}

/// 买卖点快照。
class NotePoint {
  NotePoint({required this.kind, required this.date, required this.price, required this.confirmed});

  final String kind;
  final String date;
  final double price;
  final bool confirmed;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'date': date,
    'price': double.parse(price.toStringAsFixed(2)),
    'confirmed': confirmed,
  };

  static NotePoint? fromJson(Object? j) {
    if (j is! Map) return null;
    final m = j.cast<String, dynamic>();
    final p = m['price'];
    if (p is! num) return null;
    return NotePoint(
      kind: asStr(m['kind']),
      date: asStr(m['date']),
      price: p.toDouble(),
      confirmed: m['confirmed'] == true,
    );
  }
}

/// 买入机会快照。
class NoteOpportunity {
  NoteOpportunity({
    required this.title,
    required this.trigger,
    required this.stop,
    required this.target,
    required this.level,
    required this.invalidation,
  });

  final String title;
  final double trigger;
  final double stop;
  final double target;
  final String level;

  /// 失效条件原文。下次比较时用它判断「是否已触发」。
  final String invalidation;

  Map<String, dynamic> toJson() => {
    'title': title,
    'trigger': double.parse(trigger.toStringAsFixed(2)),
    'stop': double.parse(stop.toStringAsFixed(2)),
    'target': double.parse(target.toStringAsFixed(2)),
    'level': level,
    'invalidation': invalidation,
  };

  static NoteOpportunity? fromJson(Object? j) {
    if (j is! Map) return null;
    final m = j.cast<String, dynamic>();
    final t = m['trigger'];
    final s = m['stop'];
    final g = m['target'];
    if (t is! num || s is! num || g is! num) return null;
    return NoteOpportunity(
      title: asStr(m['title']),
      trigger: t.toDouble(),
      stop: s.toDouble(),
      target: g.toDouble(),
      level: asStr(m['level']),
      invalidation: asStr(m['invalidation']),
    );
  }
}

/// 两次档案之间的差异。
///
/// 分成五类，与手册要求的「强化/削弱/失效/新增不确定性/无实质变化」对应。
class NoteDiff {
  NoteDiff({
    required this.symbol,
    required this.prev,
    required this.cur,
    required this.strengthened,
    required this.weakened,
    required this.triggered,
    required this.newUncertainty,
    required this.unchanged,
  });

  final String symbol;
  final ResearchNote prev;
  final ResearchNote cur;

  /// 原逻辑被强化的证据。
  final List<String> strengthened;

  /// 原逻辑被削弱的证据。
  final List<String> weakened;

  /// 已触发的条件（失效/成立）。
  final List<String> triggered;

  /// 新增的不确定性。
  final List<String> newUncertainty;

  /// 无实质变化的项。
  final List<String> unchanged;

  bool get hasChange =>
      strengthened.isNotEmpty || weakened.isNotEmpty || triggered.isNotEmpty || newUncertainty.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'symbol': symbol,
    'prev_at': prev.analyzedAt,
    'prev_as_of': prev.dataAsOf,
    'cur_at': cur.analyzedAt,
    'cur_as_of': cur.dataAsOf,
    'has_change': hasChange,
    'strengthened': strengthened,
    'weakened': weakened,
    'triggered': triggered,
    'new_uncertainty': newUncertainty,
    'unchanged': unchanged,
  };
}

/// 研究档案的读写。
class ResearchStore {
  ResearchStore._();

  /// 每只股票最多保留多少条。再多会把比较变成考古。
  static const maxNotes = 60;

  /// 每次比较只取最近两条。
  static const compareWindow = 2;

  static Directory get _dir => Directory('${AppPaths.support.path}/stock/research');

  /// 文件名只用代码里的数字/字母，避免中文名带来路径问题。
  static String _safe(String symbol) => symbol.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');

  static File _fileOf(String symbol) => File('${_dir.path}/${_safe(symbol)}.jsonl');

  /// 读某只股票的历史档案（按 analyzedAt 升序）。
  static Future<List<ResearchNote>> history(String symbol, {int limit = maxNotes}) async {
    try {
      final f = _fileOf(symbol);
      if (!await f.exists()) return const [];
      final out = <ResearchNote>[];
      for (final line in (await f.readAsString()).split('\n')) {
        final t = line.trim();
        if (t.isEmpty) continue;
        try {
          final n = ResearchNote.fromJson(jsonDecode(t));
          if (n != null) out.add(n);
        } catch (_) {
          // 单行坏了就跳过：一条脏数据不该污染整份档案。
        }
      }
      out.sort((a, b) => a.analyzedAt.compareTo(b.analyzedAt));
      if (out.length <= limit) return out;
      return out.sublist(out.length - limit);
    } catch (_) {
      return const [];
    }
  }

  /// 取最近一条。没有返回 null。
  static Future<ResearchNote?> latest(String symbol) async {
    final list = await history(symbol, limit: 1);
    return list.isEmpty ? null : list.last;
  }

  /// 追加一条。写失败静默——档案只影响下次能不能比较，不该让分析本身失败。
  static Future<bool> append(ResearchNote note) async {
    try {
      await _dir.create(recursive: true);
      final f = _fileOf(note.symbol);
      final prev = await f.exists() ? await f.readAsString() : '';
      final buf = StringBuffer(prev);
      if (buf.isNotEmpty && !buf.toString().endsWith('\n')) buf.write('\n');
      buf.writeln(jsonEncode(note.toJson()));
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(buf.toString(), flush: true);
      await tmp.rename(f.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 从一次分析结果构造档案。
  ///
  /// 只搬事实，不做任何再计算、不写入任何判断。
  static ResearchNote fromAnalysis({
    required KlineSeries series,
    required ChanAnalysis analysis,
    required BuyPlan plan,
    int maxBoxes = 3,
    int maxPoints = 3,
  }) {
    final bars = series.bars;
    final lastDate = bars.isEmpty ? '' : (barDateOf(bars.last.t) ?? bars.last.t);

    // 中枢：取最近 maxBoxes 个
    final boxes = <NoteBox>[];
    final allBoxes = analysis.boxes;
    final boxStart = allBoxes.length > maxBoxes ? allBoxes.length - maxBoxes : 0;
    for (var i = boxStart; i < allBoxes.length; i++) {
      final b = allBoxes[i];
      boxes.add(
        NoteBox(
          zg: b.zg,
          zd: b.zd,
          startDate: bars.isEmpty ? '' : (barDateOf(bars[b.s.clamp(0, bars.length - 1).toInt()].t) ?? ''),
          endDate: bars.isEmpty ? '' : (barDateOf(bars[b.e.clamp(0, bars.length - 1).toInt()].t) ?? ''),
          level: b.level.label,
        ),
      );
    }

    // 买卖点：取最近 maxPoints 个
    final points = <NotePoint>[];
    final allPoints = analysis.points;
    final pStart = allPoints.length > maxPoints ? allPoints.length - maxPoints : 0;
    for (var i = pStart; i < allPoints.length; i++) {
      final p = allPoints[i];
      points.add(
        NotePoint(
          kind: p.kind,
          date: bars.isEmpty ? '' : (barDateOf(bars[p.idx.clamp(0, bars.length - 1).toInt()].t) ?? ''),
          price: p.price,
          confirmed: p.confirmed,
        ),
      );
    }

    // 买入机会：全部保留（通常 0~3 条）
    final opps = <NoteOpportunity>[
      for (final o in plan.opportunities)
        NoteOpportunity(
          title: o.title,
          trigger: o.trigger,
          stop: o.stop,
          target: o.target,
          level: o.level,
          invalidation: o.invalidation,
        ),
    ];

    return ResearchNote(
      symbol: series.symbol,
      name: series.name,
      period: series.period,
      analyzedAt: DateTime.now().toIso8601String(),
      dataAsOf: lastDate,
      close: bars.isEmpty ? null : bars.last.c,
      structureType: analysis.structureType,
      position: analysis.position,
      boxes: boxes,
      points: points,
      opportunities: opps,
      dataSource: series.source,
    );
  }

  /// 比较两次档案。
  ///
  /// [prev] 是上次，[cur] 是本次。只比**事实**，不比 AI 措辞。
  static NoteDiff diff(ResearchNote prev, ResearchNote cur) {
    final strengthened = <String>[];
    final weakened = <String>[];
    final triggered = <String>[];
    final uncertainty = <String>[];
    final unchanged = <String>[];

    // ---- 1. 结构类型 ----
    if (prev.structureType != cur.structureType) {
      final line = '走势类型 ${prev.structureType} → ${cur.structureType}';
      // 盘整→趋势算强化，趋势→盘整算削弱（结构被破坏/收敛）
      if (prev.structureType == '盘整' && cur.structureType == '趋势') {
        strengthened.add(line);
      } else if (prev.structureType == '趋势' && cur.structureType == '盘整') {
        weakened.add(line);
      } else {
        uncertainty.add(line);
      }
    } else {
      unchanged.add('走势类型仍是${cur.structureType}');
    }

    // ---- 2. 位置 ----
    if (prev.position != cur.position) {
      final line = '位置 ${prev.position} → ${cur.position}';
      if (prev.position == '中枢下方' && cur.position == '中枢内') {
        strengthened.add('$line（回到中枢）');
      } else if (prev.position == '中枢内' && cur.position == '中枢上方') {
        strengthened.add('$line（向上突破）');
      } else if (prev.position == '中枢上方' && cur.position == '中枢内') {
        weakened.add('$line（跌回中枢）');
      } else if (cur.position == '中枢下方') {
        weakened.add('$line（跌破中枢）');
      } else {
        uncertainty.add(line);
      }
    } else {
      unchanged.add('位置仍是${cur.position}');
    }

    // ---- 3. 中枢：比较最后一个 ----
    final pb = prev.boxes.isEmpty ? null : prev.boxes.last;
    final cb = cur.boxes.isEmpty ? null : cur.boxes.last;
    if (pb != null && cb != null) {
      final sameZg = (pb.zg - cb.zg).abs() < 0.01;
      final sameZd = (pb.zd - cb.zd).abs() < 0.01;
      if (sameZg && sameZd) {
        unchanged.add('最后中枢 ${cb.zd.toStringAsFixed(2)}~${cb.zg.toStringAsFixed(2)} 未变');
      } else {
        uncertainty.add(
          '最后中枢变了：${pb.zd.toStringAsFixed(2)}~${pb.zg.toStringAsFixed(2)}'
          ' → ${cb.zd.toStringAsFixed(2)}~${cb.zg.toStringAsFixed(2)}',
        );
      }
    } else if (pb == null && cb != null) {
      uncertainty.add('上次没有中枢，本次出现 ${cb.zd.toStringAsFixed(2)}~${cb.zg.toStringAsFixed(2)}');
    } else if (pb != null && cb == null) {
      weakened.add('上次有中枢 ${pb.zd.toStringAsFixed(2)}~${pb.zg.toStringAsFixed(2)}，本次没有中枢');
    }

    // ---- 4. 买卖点：新增 / 消失 ----
    final prevKeys = {for (final p in prev.points) '${p.kind}@${p.date}'};
    final curKeys = {for (final p in cur.points) '${p.kind}@${p.date}'};
    for (final k in curKeys.difference(prevKeys)) {
      strengthened.add('新增买卖点 $k');
    }
    for (final k in prevKeys.difference(curKeys)) {
      weakened.add('上次的买卖点 $k 已不在最近列表中');
    }
    if (prevKeys.isNotEmpty && prevKeys.intersection(curKeys).isNotEmpty) {
      unchanged.add('${prevKeys.intersection(curKeys).length} 个买卖点仍在');
    }

    // ---- 5. 条件触发检查（最关键的一段）----
    final close = cur.close;
    if (close != null) {
      for (final o in prev.opportunities) {
        // 失效条件：现价跌破止损
        if (close <= o.stop) {
          triggered.add('【失效】${o.title}：现价 ${close.toStringAsFixed(2)} 已跌破失效价 ${o.stop.toStringAsFixed(2)}');
        } else if (close >= o.trigger) {
          // 成立条件：站上触发价
          triggered.add('【成立】${o.title}：现价 ${close.toStringAsFixed(2)} 已站上触发价 ${o.trigger.toStringAsFixed(2)}');
        } else {
          unchanged.add('${o.title}：仍在 ${o.stop.toStringAsFixed(2)}~${o.trigger.toStringAsFixed(2)} 区间内，未触发');
        }
        // 目标达成
        if (close >= o.target) {
          triggered.add('【达标】${o.title}：现价 ${close.toStringAsFixed(2)} 已达目标 ${o.target.toStringAsFixed(2)}');
        }
      }
      // 上次没有机会，本次有
      if (prev.opportunities.isEmpty && cur.opportunities.isNotEmpty) {
        strengthened.add('本次出现 ${cur.opportunities.length} 条新的买入机会');
      }
      // 上次有机会，本次没有
      if (prev.opportunities.isNotEmpty && cur.opportunities.isEmpty) {
        weakened.add('上次有 ${prev.opportunities.length} 条买入机会，本次没有');
      }
    } else {
      uncertainty.add('本次没有收盘价，无法检查条件是否触发');
    }

    return NoteDiff(
      symbol: cur.symbol,
      prev: prev,
      cur: cur,
      strengthened: strengthened,
      weakened: weakened,
      triggered: triggered,
      newUncertainty: uncertainty,
      unchanged: unchanged,
    );
  }
}

/// 渲染成给模型读的中文块。
///
/// 没有变化时明确说「无实质变化」，不假装有内容。
String renderNoteDiff(NoteDiff d) {
  final b = StringBuffer();
  b.writeln('【与上次比较】${d.cur.name} ${d.cur.symbol} · ${_periodName(d.cur.period)}');
  b.writeln(
    '上次：${d.prev.analyzedAt.substring(0, 16).replaceAll('T', ' ')}'
    '（数据截至 ${d.prev.dataAsOf}）'
    ' → 本次：${d.cur.analyzedAt.substring(0, 16).replaceAll('T', ' ')}'
    '（数据截至 ${d.cur.dataAsOf}）',
  );

  if (!d.hasChange && d.triggered.isEmpty) {
    b.writeln('结论：无实质变化。结构、位置、条件都未改变。');
    if (d.unchanged.isNotEmpty) {
      b.writeln('未变项：${d.unchanged.take(4).join('；')}');
    }
    return b.toString().trimRight();
  }

  if (d.triggered.isNotEmpty) {
    b.writeln('已触发：');
    for (final s in d.triggered) {
      b.writeln('  · $s');
    }
  }
  if (d.strengthened.isNotEmpty) {
    b.writeln('强化原逻辑：');
    for (final s in d.strengthened) {
      b.writeln('  · $s');
    }
  }
  if (d.weakened.isNotEmpty) {
    b.writeln('削弱原逻辑：');
    for (final s in d.weakened) {
      b.writeln('  · $s');
    }
  }
  if (d.newUncertainty.isNotEmpty) {
    b.writeln('新增不确定性：');
    for (final s in d.newUncertainty) {
      b.writeln('  · $s');
    }
  }
  if (d.unchanged.isNotEmpty) {
    b.writeln('未变项：${d.unchanged.take(3).join('；')}');
  }
  b.writeln('说明：这是两次事实快照的差异，不是买卖建议；条件是否成立以收盘价为准。');
  return b.toString().trimRight();
}

String _periodName(String p) => switch (p) {
  'day' => '日线',
  'week' => '周线',
  'month' => '月线',
  'm60' => '60分',
  'm30' => '30分',
  'm15' => '15分',
  'm5' => '5分',
  'minute' => '分时',
  _ => p,
};
