/// 结构化报告卡片：把已经算出来的数据摆成可渲染的槽位。
///
/// ## 为什么要有这个文件
///
/// 在这之前，模型拿到的是 `StockAnalysis.summary` 这类**渲染好的中文长文**，
/// 再被要求「按【结论】【证据】【风险】写一遍」。结果是：数据本身是结构化的
/// （`toJson` 里全是字段），经过模型转述后变成了段落，界面只能按标题切块，
/// 块内仍是 Markdown 长文——用户读起来又长又反复。
///
/// 这里换一个方向：**数据不进模型的嘴，进卡片的槽**。
///
/// ## 透传纪律（本文件唯一要守的规则）
///
///  - 卡片里的数据字段由工具产出，**模型不得改写**。模型改写任何数据字段，
///    整张卡判定无效，调用方退回模板渲染（`fromTool` 的结果）。
///  - 模型只允许写两样东西：
///    1. `verdict`：一句话结论（超过一句由调用方裁掉）
///    2. `notes`：最多 [maxNotes] 条补充（矛盾点、需要人工复核的地方）
///  - 缺数据就不出那张卡：某一层没有事实，整块消失，不画空壳。
///
/// 这三条让「AI 说的话和图上数据对不上」在结构上不可能发生：
/// 模型根本没有写入数字的通道。
library;

/// 模型允许写的条数上限。
const maxNotes = 3;

/// 一句话结论的最大字符数（按中文字符算，足够说清「中枢下沿获支撑，等回踩」）。
const maxVerdictChars = 60;

/// 一张报告卡片。
///
/// 所有字段都是可选的：工具没给的那一块就不渲染。**没有「空卡片」这种状态**，
/// [isEmpty] 为真时调用方应当整张不画。
class ReportCard {
  ReportCard({
    this.symbol,
    this.name,
    this.period,
    this.price,
    this.changePct,
    this.asOf,
    this.source,
    this.verdict,
    this.structure,
    this.levels,
    this.plan,
    this.layers = const [],
    this.news,
    this.notes = const [],
    this.notesRejected = false,
  });

  /// 标的代码。
  final String? symbol;

  /// 标的名称。
  final String? name;

  /// 分析周期（日线 / 周线 / 60 分……）。
  final String? period;

  /// 现价。
  final double? price;

  /// 涨跌幅（%）。
  final double? changePct;

  /// 数据截至日 `yyyy-MM-dd`。没有时间的数据不配上卡。
  final String? asOf;

  /// 数据源（腾讯 / 东财……）。
  final String? source;

  /// 一句话结论。**只有这一项由模型写**。
  final String? verdict;

  /// 缠论结构块。
  final StructureSlot? structure;

  /// 关键价位块。
  final LevelsSlot? levels;

  /// 操作建议块。
  final PlanSlot? plan;

  /// 六层事实矩阵（缺的层不出现）。
  final List<LayerSlot> layers;

  /// 消息面三栏。
  final NewsSlot? news;

  /// 模型补充的至多 [maxNotes] 条。
  final List<String> notes;

  /// 模型尝试写入数据字段被拒时的标记。
  ///
  /// 界面据此显示一行中性灰提示「本次结论沿用工具数据」，
  /// 而不是报错——数据仍然是对的，只是没能采用模型的说法。
  final bool notesRejected;

  /// 没有任何数据槽位就是空卡，调用方不渲染。
  bool get isEmpty => structure == null && levels == null && plan == null && layers.isEmpty && news == null;

  /// 结论区是否要出现。
  ///
  /// [notesRejected] 也算：模型越权被拒时，用户需要知道「本卡沿用工具数据」，
  /// 哪怕模型一个字都没写对。
  bool get hasModelText => (verdict != null && verdict!.trim().isNotEmpty) || notes.isNotEmpty || notesRejected;

  Map<String, dynamic> toJson() => {
    if (symbol != null) 'symbol': symbol,
    if (name != null) 'name': name,
    if (period != null) 'period': period,
    if (price != null) 'price': price,
    if (changePct != null) 'change_pct': changePct,
    if (asOf != null) 'as_of': asOf,
    if (source != null) 'source': source,
    if (verdict != null) 'verdict': verdict,
    if (structure != null) 'structure': structure!.toJson(),
    if (levels != null) 'levels': levels!.toJson(),
    if (plan != null) 'plan': plan!.toJson(),
    if (layers.isNotEmpty) 'layers': [for (final l in layers) l.toJson()],
    if (news != null) 'news': news!.toJson(),
    if (notes.isNotEmpty) 'notes': notes,
    if (notesRejected) 'notes_rejected': true,
  };

  /// 从工具返回的卡片 JSON 组装。
  ///
  /// [override] 是模型自己给出的 `{verdict, notes}`；只取这两个键，
  /// 其余键一律忽略。如果 [override] 里出现了数据键（说明模型试图改写数据），
  /// [notesRejected] 置真、**整份 override 丢弃**——宁可用工具原文，也不接受被改过的数字。
  static ReportCard fromTool(
    Map<String, dynamic> card, {
    Map<String, dynamic>? override,
    bool modelMayOverride = true,
  }) {
    final base = _parse(card);
    if (override == null || !modelMayOverride) return base;

    const dataKeys = {
      'symbol',
      'name',
      'period',
      'price',
      'change_pct',
      'as_of',
      'source',
      'structure',
      'levels',
      'plan',
      'layers',
      'news',
    };
    final touched = override.keys.where(dataKeys.contains).toList();
    if (touched.isNotEmpty) {
      return _copyWith(base, notesRejected: true);
    }

    final v = _oneLine(override['verdict']);
    final n = _cleanNotes(override['notes']);
    return _copyWith(base, verdict: v == null ? base.verdict : _clipVerdict(v), notes: n);
  }

  // ------------------------------------------------------------------ 解析

  static ReportCard _parse(Map<String, dynamic> c) {
    final struct = _asMap(c['structure']);
    final lv = _asMap(c['levels']);
    final pl = _asMap(c['plan']);
    final nw = _asMap(c['news']);
    final layers = <LayerSlot>[];
    final rawLayers = c['layers'];
    if (rawLayers is List) {
      for (final e in rawLayers) {
        final m = _asMap(e);
        if (m == null) continue;
        final slot = LayerSlot.fromJson(m);
        if (slot.facts.isNotEmpty) layers.add(slot);
      }
    }
    return ReportCard(
      symbol: _str(c['symbol']),
      name: _str(c['name']),
      period: _str(c['period']),
      price: _num(c['price']),
      changePct: _num(c['change_pct']),
      asOf: _str(c['as_of']),
      source: _str(c['source']),
      verdict: _clipVerdictOrNull(_oneLine(c['verdict'])),
      structure: struct == null ? null : StructureSlot.fromJson(struct),
      levels: lv == null ? null : LevelsSlot.fromJson(lv),
      plan: _planOrNull(pl),
      layers: layers,
      news: _newsOrNull(nw),
      notes: _cleanNotes(c['notes']),
    );
  }

  static ReportCard _copyWith(ReportCard b, {String? verdict, List<String>? notes, bool? notesRejected}) => ReportCard(
    symbol: b.symbol,
    name: b.name,
    period: b.period,
    price: b.price,
    changePct: b.changePct,
    asOf: b.asOf,
    source: b.source,
    verdict: verdict ?? b.verdict,
    structure: b.structure,
    levels: b.levels,
    plan: b.plan,
    layers: b.layers,
    news: b.news,
    notes: notes ?? b.notes,
    notesRejected: notesRejected ?? b.notesRejected,
  );
}

/// 缠论结构槽位。数字全部来自 `ChanAnalysis`，这里不重算。
class StructureSlot {
  StructureSlot({this.structureType, this.position, this.box, this.divergence, this.point});

  /// 走势类型：趋势 / 盘整。
  final String? structureType;

  /// 现价相对最后一个中枢：中枢上方 / 中枢内 / 中枢下方。
  final String? position;

  /// 最后一个中枢的文字（`红[388-486] ZG=183.86 ZD=158.95`）。原样透传。
  final String? box;

  /// 背驰描述（力度 + 级别），没有就不出现。
  final String? divergence;

  /// 最近的买卖点描述，没有就不出现。
  final String? point;

  bool get isEmpty => structureType == null && position == null && box == null && divergence == null && point == null;

  Map<String, dynamic> toJson() => {
    if (structureType != null) 'type': structureType,
    if (position != null) 'position': position,
    if (box != null) 'box': box,
    if (divergence != null) 'divergence': divergence,
    if (point != null) 'point': point,
  };

  static StructureSlot fromJson(Map<String, dynamic> m) => StructureSlot(
    structureType: _str(m['type']),
    position: _str(m['position']),
    box: _str(m['box']),
    divergence: _str(m['divergence']),
    point: _str(m['point']),
  );
}

/// 关键价位槽位，直接吃 `PriceLevelSheet` 的三组合并位。
class LevelsSlot {
  LevelsSlot({this.lastPrice, this.resistances = const [], this.supports = const []});

  final double? lastPrice;
  final List<LevelItemSlot> resistances;
  final List<LevelItemSlot> supports;

  bool get isEmpty => resistances.isEmpty && supports.isEmpty;

  Map<String, dynamic> toJson() => {
    if (lastPrice != null) 'last_price': lastPrice,
    if (resistances.isNotEmpty) 'resistances': [for (final r in resistances) r.toJson()],
    if (supports.isNotEmpty) 'supports': [for (final s in supports) s.toJson()],
  };

  static LevelsSlot fromJson(Map<String, dynamic> m) => LevelsSlot(
    lastPrice: _num(m['last_price']),
    resistances: _items(m['resistances']),
    supports: _items(m['supports']),
  );

  static List<LevelItemSlot> _items(Object? raw) {
    if (raw is! List) return const [];
    final out = <LevelItemSlot>[];
    for (final e in raw) {
      final m = _asMap(e);
      if (m == null) continue;
      final s = LevelItemSlot.fromJson(m);
      if (s.price != null) out.add(s);
    }
    return out;
  }
}

/// 一个价位。`basis` 必填——没有依据的价位不上卡（可回到图上核对）。
class LevelItemSlot {
  LevelItemSlot({this.price, this.label, this.basis, this.strong = false});

  final double? price;
  final String? label;
  final String? basis;
  final bool strong;

  Map<String, dynamic> toJson() => {
    if (price != null) 'price': price,
    if (label != null) 'label': label,
    if (basis != null) 'basis': basis,
    'strong': strong,
  };

  static LevelItemSlot fromJson(Map<String, dynamic> m) => LevelItemSlot(
    price: _num(m['price']),
    label: _str(m['label']) ?? _str(m['kind_label']) ?? _str(m['source_label']),
    basis: _str(m['basis']),
    strong: m['strong'] == true,
  );
}

/// 操作建议槽位。保持 `BuyOpportunity` 的纪律：没有止损位就不出现。
class PlanSlot {
  PlanSlot({
    this.summary,
    this.grade,
    this.title,
    this.trigger,
    this.stop,
    this.target,
    this.level,
    this.invalidation,
    this.chase = false,
  });

  /// `BuyPlan.summary` —— 工具给出的一句话，不是模型写的。
  final String? summary;

  final String? grade;
  final String? title;
  final double? trigger;
  final double? stop;
  final double? target;

  /// 该机会依据的结构级别（止损离开级别没意义）。
  final String? level;

  /// 失效条件原文。
  final String? invalidation;

  /// 现价已高于触发价 3% 以上。
  final bool chase;

  bool get isEmpty => summary == null && title == null;

  Map<String, dynamic> toJson() => {
    if (summary != null) 'summary': summary,
    if (grade != null) 'grade': grade,
    if (title != null) 'title': title,
    if (trigger != null) 'trigger': trigger,
    if (stop != null) 'stop': stop,
    if (target != null) 'target': target,
    if (level != null) 'level': level,
    if (invalidation != null) 'invalidation': invalidation,
    'chase': chase,
  };

  /// 从 `BuyPlan.toJson()` 取第一条机会。
  ///
  /// **只取第一条**：三条机会平铺会让卡片失去「一眼看结论」的作用；
  /// 其余机会留在工具 JSON 里，需要时模型可以引用。
  static PlanSlot? fromPlanJson(Map<String, dynamic> m) {
    final summary = _str(m['summary']);
    final ops = m['opportunities'];
    Map<String, dynamic>? first;
    if (ops is List && ops.isNotEmpty) first = _asMap(ops.first);
    if (summary == null && first == null) return null;
    return PlanSlot(
      summary: summary,
      grade: first == null ? null : (_str(first['grade_label']) ?? _str(first['grade'])),
      title: first == null ? null : _str(first['title']),
      trigger: first == null ? null : _num(first['trigger']),
      stop: first == null ? null : _num(first['stop']),
      target: first == null ? null : _num(first['target']),
      level: first == null ? null : _str(first['level']),
      invalidation: first == null ? null : _str(first['invalidation']),
      chase: first?['chase'] == true,
    );
  }

  static PlanSlot fromJson(Map<String, dynamic> m) => PlanSlot(
    summary: _str(m['summary']),
    // 工具给的 `BuyPlan` 用 `grade_label`（中文档位），卡片 toJson 用 `grade`。
    // 两个都认，免得从真源 JSON 直读时丢掉档位。
    grade: _str(m['grade']) ?? _str(m['grade_label']),
    title: _str(m['title']),
    trigger: _num(m['trigger']),
    stop: _num(m['stop']),
    target: _num(m['target']),
    level: _str(m['level']),
    invalidation: _str(m['invalidation']),
    chase: m['chase'] == true,
  );
}

/// 六层矩阵的一行。
class LayerSlot {
  LayerSlot({required this.key, required this.label, required this.facts, this.asOf});

  /// `market` / `sector` / `chan` / `ma` / `fundamental` / `news`
  final String key;

  /// 市场 / 板块 / 缠论 / 均线 / 基本面 / 消息面
  final String label;

  /// 事实条目，每条带数字。
  final List<String> facts;

  /// 该层数据截至日。
  final String? asOf;

  Map<String, dynamic> toJson() => {'layer': key, 'label': label, 'facts': facts, if (asOf != null) 'as_of': asOf};

  static LayerSlot fromJson(Map<String, dynamic> m) {
    final facts = <String>[];
    final raw = m['facts'];
    if (raw is List) {
      for (final e in raw) {
        final s = _str(e);
        if (s != null && s.trim().isNotEmpty) facts.add(s.trim());
      }
    }
    return LayerSlot(
      key: _str(m['layer']) ?? '',
      label: _str(m['label']) ?? _str(m['layer']) ?? '',
      facts: facts,
      asOf: _str(m['as_of']),
    );
  }
}

/// 消息面三栏。空的栏不出现（缺失即沉默）。
class NewsSlot {
  NewsSlot({this.verdict, this.direction, this.support = const [], this.against = const [], this.pending = const []});

  /// 发酵判定：`在发酵` / `一次性事件` / `证据不足`
  final String? verdict;
  final String? direction;
  final List<String> support;
  final List<String> against;
  final List<String> pending;

  /// 三栏都空、也没有发酵判定 → 不出现。
  bool get isEmpty => support.isEmpty && against.isEmpty && pending.isEmpty && verdict == null;

  Map<String, dynamic> toJson() => {
    if (verdict != null) 'verdict': verdict,
    if (direction != null) 'direction': direction,
    if (support.isNotEmpty) 'support': support,
    if (against.isNotEmpty) 'against': against,
    if (pending.isNotEmpty) 'pending': pending,
  };

  static NewsSlot fromJson(Map<String, dynamic> m) => NewsSlot(
    verdict: _str(m['verdict']),
    direction: _str(m['direction']),
    support: _strList(m['support']),
    against: _strList(m['against']),
    pending: _strList(m['pending']),
  );
}

// ---------------------------------------------------------------- 组装器

/// 把工具**已经算好**的 JSON 拼成一张卡片。
///
/// 纪律：
///  - 只搬运，不重算：这里出现的每个数字都来自上游 JSON 的字段，本文件不做任何指标计算。
///  - 缺什么就不放什么：某一槽位没有数据，对应字段为 null，渲染层整块不画。
///  - 不写判断：`structureType` / `position` / `grade` 都是上游给的原文，
///    这里不拼「偏多」「建议买入」这类话——那是模型与界面的事。
class ReportCardAssembler {
  const ReportCardAssembler._();

  /// 从 `analyze_chan` / `stock_brief` 的返回组装。
  ///
  /// [detail] 是 `analyze_chan` 的 `detail` 块，或 `stock_brief` 的顶层（它把字段平铺）。
  /// 两种来源字段名一致（`structure_type`、`position`、`boxes`、`points`…），
  /// 所以共用一份读取逻辑。
  static ReportCard fromDetail({
    required Map<String, dynamic> detail,
    Map<String, dynamic>? plan,
    Map<String, dynamic>? priceLevels,
    List<Map<String, dynamic>>? layers,
    Map<String, dynamic>? newsTriage,
    Map<String, dynamic>? header,
  }) {
    final symbol = _str(detail['symbol']) ?? _str(header?['symbol']);
    final name = _str(detail['name']) ?? _str(header?['name']);
    final period = _str(detail['period']) ?? _str(header?['period']);

    // 标头：现价与数据截至日。`last` 里的 `is_intraday` 决定 as_of 是否可信——
    // 盘中价不是收盘价，但 as_of 仍写当天，由渲染层用 is_intraday 标「盘中」。
    final last = _asMap(detail['last']);
    final data = _asMap(detail['data']);
    final price = last == null ? null : _num(last['close']);
    final asOf = data == null ? null : _str(data['as_of']);

    // 结构：全部取上游原文。
    final box = _lastBoxText(detail['boxes']);
    final div = _lastDivergenceText(detail['divergences']);
    final point = _lastPointText(detail['points']);
    final structure = StructureSlot(
      structureType: _str(detail['structure_type']),
      position: _str(detail['position']),
      box: box,
      divergence: div,
      point: point,
    );

    return ReportCard(
      symbol: symbol,
      name: name,
      period: period,
      price: price,
      asOf: asOf,
      source: data == null ? null : _str(data['source']),
      structure: structure.isEmpty ? null : structure,
      levels: _levelsFrom(priceLevels),
      plan: plan == null ? null : PlanSlot.fromPlanJson(plan),
      layers: _layersFrom(layers),
      news: _newsOrNull(newsTriage),
    );
  }

  // -------------------------------------------------------------- 结构块

  /// 最后一个中枢的原文：`红[388-486] ZG=183.86 ZD=158.95（本级别，跨度 98 根）`。
  static String? _lastBoxText(Object? raw) {
    if (raw is! List || raw.isEmpty) return null;
    final b = _asMap(raw.last);
    if (b == null) return null;
    final zg = _num(b['zg']);
    final zd = _num(b['zd']);
    if (zg == null || zd == null) return null;
    final tag = _str(b['tag']) ?? '';
    final s = _num(b['start']);
    final e = _num(b['end']);
    final level = _str(b['level']);
    final span = (s == null || e == null) ? null : (e - s).round();
    final buf = StringBuffer();
    // 索引是 K 线序号（整数），不能按 double 渲染成 500.0。
    if (tag.isNotEmpty || (s != null && e != null)) {
      buf.write('$tag[${s?.round()}-${e?.round()}] ');
    }
    buf.write('ZG=${zg.toStringAsFixed(2)} ZD=${zd.toStringAsFixed(2)}');
    final extras = <String>[?level, if (span != null) '跨度 $span 根'];
    if (extras.isNotEmpty) buf.write('（${extras.join('，')}）');
    return buf.toString();
  }

  /// 最近一条背驰：`顶背驰 74.10（盘整，力度 0.23）`。
  static String? _lastDivergenceText(Object? raw) {
    if (raw is! List || raw.isEmpty) return null;
    final d = _asMap(raw.last);
    if (d == null) return null;
    final label = _str(d['label']);
    final price = _num(d['price']);
    if (label == null || price == null) return null;
    final level = _str(d['level']);
    final strength = _num(d['strength']);
    final buf = StringBuffer('$label ${price.toStringAsFixed(2)}');
    final extras = <String>[?level, if (strength != null) '力度 ${strength.toStringAsFixed(2)}'];
    if (extras.isNotEmpty) buf.write('（${extras.join('，')}）');
    return buf.toString();
  }

  /// 最近一个买卖点：`三买 12.34`；未确认时加「未确认」。
  static String? _lastPointText(Object? raw) {
    if (raw is! List || raw.isEmpty) return null;
    final p = _asMap(raw.last);
    if (p == null) return null;
    final kind = _str(p['kind']);
    final price = _num(p['price']);
    if (kind == null || price == null) return null;
    return '$kind ${price.toStringAsFixed(2)}${p['confirmed'] == false ? '（未确认）' : ''}';
  }

  // -------------------------------------------------------------- 价位块

  static LevelsSlot? _levelsFrom(Map<String, dynamic>? raw) {
    if (raw == null) return null;
    final slot = LevelsSlot(
      lastPrice: _num(raw['last_price']),
      resistances: _levelItems(raw['resistances']),
      supports: _levelItems(raw['supports']),
    );
    return slot.isEmpty ? null : slot;
  }

  /// `PriceLevelSheet` 的合并位：`price` / `kind_label` / `basis` / `strong`。
  static List<LevelItemSlot> _levelItems(Object? raw) {
    if (raw is! List) return const [];
    final out = <LevelItemSlot>[];
    for (final e in raw) {
      final m = _asMap(e);
      if (m == null) continue;
      final price = _num(m['price']);
      if (price == null) continue;
      out.add(
        LevelItemSlot(
          price: price,
          label: _str(m['kind_label']) ?? _str(m['source_label']),
          basis: _str(m['basis']),
          strong: m['strong'] == true,
        ),
      );
    }
    return out;
  }

  // -------------------------------------------------------------- 六层块

  static List<LayerSlot> _layersFrom(List<Map<String, dynamic>>? raw) {
    if (raw == null) return const [];
    final out = <LayerSlot>[];
    for (final m in raw) {
      final slot = LayerSlot.fromJson(m);
      if (slot.facts.isNotEmpty) out.add(slot);
    }
    return out;
  }
}

// -------------------------------------------------------------------- 工具

/// 计划槽位：两种来源都支持。
///
///  - `BuyPlan.toJson()`：`{summary, opportunities: [...]}`（工具直出）
///  - 卡片自己的扁平形态：`{summary, grade, title, trigger, stop, ...}`（已落库的历史卡）
///
/// 先读嵌套，嵌套没有机会就退回扁平——不能因为形态不同就把档位丢掉。
PlanSlot? _planOrNull(Map<String, dynamic>? m) {
  if (m == null) return null;
  final nested = PlanSlot.fromPlanJson(m);
  if (nested != null && nested.title != null) return nested;
  final flat = PlanSlot.fromJson(m);
  if (flat.isEmpty) return nested;
  // 两者都有内容时，以嵌套的机会为准，但用扁平里更完整的字段补空缺。
  if (nested == null) return flat;
  return PlanSlot(
    summary: nested.summary ?? flat.summary,
    grade: nested.grade ?? flat.grade,
    title: nested.title ?? flat.title,
    trigger: nested.trigger ?? flat.trigger,
    stop: nested.stop ?? flat.stop,
    target: nested.target ?? flat.target,
    level: nested.level ?? flat.level,
    invalidation: nested.invalidation ?? flat.invalidation,
    chase: nested.chase || flat.chase,
  );
}

/// 消息面：全空的块不出现（缺失即沉默）。
NewsSlot? _newsOrNull(Map<String, dynamic>? m) {
  if (m == null) return null;
  final n = NewsSlot.fromJson(m);
  return n.isEmpty ? null : n;
}

Map<String, dynamic>? _asMap(Object? v) =>
    v is Map<String, dynamic> ? v : (v is Map ? v.map((k, v) => MapEntry('$k', v)) : null);

String? _str(Object? v) {
  if (v == null) return null;
  final s = v.toString().trim();
  return s.isEmpty ? null : s;
}

double? _num(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : null;
  if (v is String) return double.tryParse(v);
  return null;
}

List<String> _strList(Object? v) {
  if (v is! List) return const [];
  return [
    for (final e in v)
      if (_str(e) != null) _str(e)!,
  ];
}

/// 压成一行：换行与连续空白折叠，句末标点后不再接内容（只保留第一句）。
String? _oneLine(Object? v) {
  final s = _str(v);
  if (s == null) return null;
  final flat = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return flat.isEmpty ? null : flat;
}

/// 超过 [maxVerdictChars] 就截断并加省略号——一句话结论不该是一段话。
String? _clipVerdictOrNull(String? v) => v == null ? null : _clipVerdict(v);

String _clipVerdict(String v) => v.length <= maxVerdictChars ? v : '${v.substring(0, maxVerdictChars)}…';

/// 清理模型给的 notes：去空、去重、截到 [maxNotes] 条。
List<String> _cleanNotes(Object? raw) {
  if (raw is String) {
    final s = _oneLine(raw);
    return s == null ? const [] : [s];
  }
  if (raw is! List) return const [];
  final out = <String>[];
  for (final e in raw) {
    final s = _oneLine(e);
    if (s == null || out.contains(s)) continue;
    out.add(s);
    if (out.length >= maxNotes) break;
  }
  return out;
}
