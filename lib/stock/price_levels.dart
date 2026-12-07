/// 支撑/压力清单：把散在各处的价位组装成一张**可核对**的表。
///
/// ## 为什么需要这个文件
///
/// 在此之前，「支撑在哪、压力在哪」的材料散在四个模块里：
///
/// | 来源 | 提供什么 | 位置 |
/// |---|---|---|
/// | `AnalyzedBox` | 中枢 ZG（压力）/ ZD（支撑） | `chan_analysis.dart` |
/// | `MaPoint` | MA5/10/20/60/120/250 的值 | `ma_analysis.dart` |
/// | `ChartPattern` | 形态颈线、关键低点/高点 | `chart_patterns.dart` |
/// | `Bar` 序列 | 前高、前低、成交密集区 | `chanlun.dart` |
///
/// 这些数字一直存在，但**从来没有被组装成一张清单**。快捷短语 `qa-stock-5` 是
/// 让模型「用中枢 ZG/ZD、60 根高低点、成交密集区」自己拼——模型能拼，
/// 但用户没法核对它拼得对不对。
///
/// 本文件只做一件事：**把已经算出来的价位摆成一张表，每行都写清依据**。
/// 不产生任何新判断，不预测突破方向，不给「该买该卖」。
///
/// ## 三条纪律
///
///  1. **每个价位必须能复算**：`basis` 写清「从哪来、怎么算」，用户能回图核对
///  2. **不强凑价位**：找不到就整行不出现，不用整数关口填数
///  3. **区分强度**：多来源重合 = 强；单一来源 = 弱。强度只表示「有几个独立依据指向这里」，
///     不表示「价格一定会在这里转向」
library;

import 'chan_analysis.dart';
import 'chanlun.dart';
import 'chart_patterns.dart';
import 'data_quality.dart';
import 'ma_analysis.dart';

/// 价位的角色。
enum LevelKind {
  /// 现价上方：涨到这里可能受阻。
  resistance('压力'),

  /// 现价下方：跌到这里可能获支撑。
  support('支撑'),

  /// 现价附近：多空分界。
  pivot('关键位');

  const LevelKind(this.label);
  final String label;
}

/// 一个价位的来源类型。用于判断强度，也用于让用户知道「这是什么」。
enum LevelSource {
  /// 缠论中枢边界。
  chanBox('中枢'),

  /// 均线。
  ma('均线'),

  /// 形态颈线 / 关键高低点。
  pattern('形态'),

  /// 前高前低（最近 N 根）。
  swing('前高前低'),

  /// 成交密集区（放量最多的价位带）。
  volumeNode('成交密集');

  const LevelSource(this.label);
  final String label;
}

/// 一个价位。
class PriceLevel {
  PriceLevel({
    required this.price,
    required this.kind,
    required this.source,
    required this.basis,
    this.weight = 1,
  });

  /// 价位（保留 2 位）。
  final double price;
  final LevelKind kind;
  final LevelSource source;

  /// 依据：一句话说明「从哪来、怎么算」。**必须能回图核对**。
  final String basis;

  /// 该来源自身的分量（1 = 普通，2 = 重要）。
  ///
  /// 中枢边界与前高比单条均线更有分量，但不是「强度分」，
  /// 只是用于多来源重合时的加权。
  final int weight;

  Map<String, dynamic> toJson() => {
    'price': double.parse(price.toStringAsFixed(2)),
    'kind': kind.name,
    'kind_label': kind.label,
    'source': source.name,
    'source_label': source.label,
    'basis': basis,
    'weight': weight,
  };
}

/// 合并后的价位：多个来源指向同一个价格区间时合成一条。
class MergedLevel {
  MergedLevel({required this.price, required this.kind, required this.parts});

  /// 合并后的代表价（各来源的加权平均，保留 2 位）。
  final double price;
  final LevelKind kind;

  /// 组成这条的所有原始价位。
  final List<PriceLevel> parts;

  /// 独立来源数。2 个以上算「强」。
  int get sourceCount => {for (final p in parts) p.source}.length;

  /// 是否强位：≥2 个独立来源指向同一区间。
  bool get isStrong => sourceCount >= 2;

  /// 强度标签。只说「几个来源」，不说「多大概率」。
  String get strengthLabel => isStrong ? '强（$sourceCount 个来源）' : '单来源';

  /// 合并后的依据：把各来源的依据并列。
  String get basis => parts.map((p) => '${p.source.label}：${p.basis}').join('；');

  Map<String, dynamic> toJson() => {
    'price': double.parse(price.toStringAsFixed(2)),
    'kind': kind.name,
    'kind_label': kind.label,
    'strong': isStrong,
    'strength': strengthLabel,
    'source_count': sourceCount,
    'basis': basis,
    'parts': [for (final p in parts) p.toJson()],
  };
}

/// 支撑/压力清单。
class PriceLevelSheet {
  PriceLevelSheet({
    required this.lastPrice,
    required this.resistances,
    required this.supports,
    required this.pivots,
    required this.notes,
    this.lastDate,
  });

  /// 现价（或收盘价）。所有 kind 都是相对它判定的。
  final double lastPrice;

  /// 数据截至日。
  final String? lastDate;

  /// 现价上方的压力（由近到远）。
  final List<MergedLevel> resistances;

  /// 现价下方的支撑（由近到远）。
  final List<MergedLevel> supports;

  /// 现价附近的关键位。
  final List<MergedLevel> pivots;

  /// 无法提供某类价位时说明原因（缺失即沉默，但要说为什么）。
  final List<String> notes;

  bool get isEmpty => resistances.isEmpty && supports.isEmpty && pivots.isEmpty;

  Map<String, dynamic> toJson() => {
    'last_price': double.parse(lastPrice.toStringAsFixed(2)),
    if (lastDate != null) 'as_of': lastDate,
    if (resistances.isNotEmpty) 'resistances': [for (final r in resistances) r.toJson()],
    if (supports.isNotEmpty) 'supports': [for (final s in supports) s.toJson()],
    if (pivots.isNotEmpty) 'pivots': [for (final p in pivots) p.toJson()],
    if (notes.isNotEmpty) 'notes': notes,
    'disclaimer':
        '价位来自已算出的中枢/均线/形态/前高低，每行都写了依据；'
        '强度只表示有几个独立来源，不代表价格一定在此转向',
  };
}

/// 清单生成入口。
class PriceLevelBuilder {
  const PriceLevelBuilder._();

  /// 现价上下多少百分比内算「关键位」（不分支撑压力）。
  static const pivotBandPct = 0.5;

  /// 两个价位相差多少百分比内算「同一个位置」，可以合并。
  ///
  /// 0.6%：太松会把 71.5 和 72.0 合成一条（那是两个位置），
  /// 太紧则永远合并不了，多来源重合就看不出来了。
  static const mergeTolerancePct = 0.6;

  /// 前高前低回看多少根。
  static const swingLookback = 60;

  /// 成交密集区：把价格分成多少个桶。
  static const volumeBuckets = 24;

  /// 生成清单。
  ///
  /// 所有输入都是**已经算出来的**，这里不重新计算任何指标。
  static PriceLevelSheet build({
    required List<Bar> bars,
    ChanAnalysis? analysis,
    MaAnalysis? ma,
    List<ChartPattern>? patterns,
  }) {
    if (bars.isEmpty) {
      return PriceLevelSheet(
        lastPrice: 0,
        resistances: const [],
        supports: const [],
        pivots: const [],
        notes: const ['没有 K 线数据，无法计算价位'],
      );
    }

    final last = bars.last;
    final price = last.c;
    final lastDate = barDateOf(last.t) ?? last.t;
    final notes = <String>[];
    final raw = <PriceLevel>[];

    // ---------------------------------------------------------------- 1. 中枢边界
    if (analysis != null && analysis.boxes.isNotEmpty) {
      // 只取最近 3 个中枢：更早的已经离现价太远
      final recent = analysis.boxes.length > 3
          ? analysis.boxes.sublist(analysis.boxes.length - 3)
          : analysis.boxes;
      for (final b in recent) {
        final from = _dateAt(bars, b.s);
        final to = _dateAt(bars, b.e);
        final span = b.e - b.s;
        raw.add(
          PriceLevel(
            price: b.zg,
            kind: price >= b.zg ? LevelKind.support : LevelKind.resistance,
            source: LevelSource.chanBox,
            basis: '${b.level.label}中枢上沿 ZG（$from~$to，跨度 $span 根）',
            weight: 2,
          ),
        );
        raw.add(
          PriceLevel(
            price: b.zd,
            kind: price <= b.zd ? LevelKind.resistance : LevelKind.support,
            source: LevelSource.chanBox,
            basis: '${b.level.label}中枢下沿 ZD（$from~$to，跨度 $span 根）',
            weight: 2,
          ),
        );
      }
    } else {
      notes.add('没有中枢，缺一类重要依据');
    }

    // ---------------------------------------------------------------- 2. 均线
    if (ma != null && ma.points.isNotEmpty) {
      for (final p in ma.points) {
        final v = p.value;
        if (v == null || v <= 0) continue;
        // 只取离现价 8% 以内的均线：太远的没有参考意义
        final distPct = (v - price).abs() / price * 100;
        if (distPct > 8) continue;
        raw.add(
          PriceLevel(
            price: v,
            kind: v >= price ? LevelKind.resistance : LevelKind.support,
            source: LevelSource.ma,
            basis: 'MA${p.period}（距现价 ${distPct.toStringAsFixed(1)}%）',
            weight: 1,
          ),
        );
      }
    }

    // ---------------------------------------------------------------- 3. 形态颈线与关键点
    if (patterns != null && patterns.isNotEmpty) {
      for (final pat in patterns) {
        if (pat.state == '已失效') continue;
        raw.add(
          PriceLevel(
            price: pat.neckline,
            kind: pat.neckline >= price ? LevelKind.resistance : LevelKind.support,
            source: LevelSource.pattern,
            basis: '${pat.name}颈线（${pat.state}，${pat.startDate}~${pat.endDate}）',
            weight: 2,
          ),
        );
        // keyLow / keyHigh 只有在不等于颈线时才单独列
        if ((pat.keyLow - pat.neckline).abs() / price * 100 > mergeTolerancePct) {
          raw.add(
            PriceLevel(
              price: pat.keyLow,
              kind: pat.keyLow >= price ? LevelKind.resistance : LevelKind.support,
              source: LevelSource.pattern,
              basis: '${pat.name}关键低点',
              weight: 1,
            ),
          );
        }
        if ((pat.keyHigh - pat.neckline).abs() / price * 100 > mergeTolerancePct) {
          raw.add(
            PriceLevel(
              price: pat.keyHigh,
              kind: pat.keyHigh >= price ? LevelKind.resistance : LevelKind.support,
              source: LevelSource.pattern,
              basis: '${pat.name}关键高点',
              weight: 1,
            ),
          );
        }
      }
    }

    // ---------------------------------------------------------------- 4. 前高前低
    final from = bars.length - swingLookback < 0 ? 0 : bars.length - swingLookback;
    if (bars.length - from >= 10) {
      var hi = bars[from].h;
      var lo = bars[from].l;
      var hiIdx = from;
      var loIdx = from;
      for (var i = from; i < bars.length; i++) {
        if (bars[i].h > hi) {
          hi = bars[i].h;
          hiIdx = i;
        }
        if (bars[i].l < lo) {
          lo = bars[i].l;
          loIdx = i;
        }
      }
      raw.add(
        PriceLevel(
          price: hi,
          kind: hi >= price ? LevelKind.resistance : LevelKind.support,
          source: LevelSource.swing,
          basis: '近 ${bars.length - from} 根最高价（${_dateAt(bars, hiIdx)}）',
          weight: 2,
        ),
      );
      raw.add(
        PriceLevel(
          price: lo,
          kind: lo >= price ? LevelKind.resistance : LevelKind.support,
          source: LevelSource.swing,
          basis: '近 ${bars.length - from} 根最低价（${_dateAt(bars, loIdx)}）',
          weight: 2,
        ),
      );
    }

    // ---------------------------------------------------------------- 5. 成交密集区
    final node = _volumeNode(bars, price);
    if (node != null) {
      raw.add(node);
    }

    // ---------------------------------------------------------------- 6. 分档 + 合并
    final pivots = <MergedLevel>[];
    final resistances = <MergedLevel>[];
    final supports = <MergedLevel>[];

    for (final lv in raw) {
      // 重新按现价判定 kind（前面已判过，这里兜底）
      final kind = _kindOf(lv.price, price);
      final fixed = PriceLevel(
        price: lv.price,
        kind: kind,
        source: lv.source,
        basis: lv.basis,
        weight: lv.weight,
      );
      switch (kind) {
        case LevelKind.pivot:
          pivots.add(MergedLevel(price: fixed.price, kind: kind, parts: [fixed]));
        case LevelKind.resistance:
          resistances.add(MergedLevel(price: fixed.price, kind: kind, parts: [fixed]));
        case LevelKind.support:
          supports.add(MergedLevel(price: fixed.price, kind: kind, parts: [fixed]));
      }
    }

    // 合并相近价位
    final mergedRes = _merge(resistances);
    final mergedSup = _merge(supports);
    final mergedPivot = _merge(pivots);

    // 排序：压力由近到远（升序），支撑由近到远（降序）
    mergedRes.sort((a, b) => a.price.compareTo(b.price));
    mergedSup.sort((a, b) => b.price.compareTo(a.price));

    if (mergedRes.isEmpty) notes.add('现价上方没有可计算的价位');
    if (mergedSup.isEmpty) notes.add('现价下方没有可计算的价位');

    return PriceLevelSheet(
      lastPrice: price,
      lastDate: lastDate,
      resistances: mergedRes,
      supports: mergedSup,
      pivots: mergedPivot,
      notes: notes,
    );
  }

  /// 按现价判定这个价位是压力、支撑还是关键位。
  static LevelKind _kindOf(double level, double price) {
    if (price <= 0) return LevelKind.pivot;
    final diffPct = (level - price) / price * 100;
    if (diffPct.abs() <= pivotBandPct) return LevelKind.pivot;
    return diffPct > 0 ? LevelKind.resistance : LevelKind.support;
  }

  /// 把相差 [mergeTolerancePct] 以内的价位合并。
  ///
  /// 合并后的价格用加权平均（weight 大的来源更影响代表价）。
  static List<MergedLevel> _merge(List<MergedLevel> levels) {
    if (levels.isEmpty) return const [];
    final sorted = [...levels]..sort((a, b) => a.price.compareTo(b.price));
    final out = <MergedLevel>[];

    var group = <MergedLevel>[sorted.first];
    for (var i = 1; i < sorted.length; i++) {
      final cur = sorted[i];
      final anchor = group.first.price;
      final diffPct = anchor == 0 ? 0 : (cur.price - anchor).abs() / anchor * 100;
      if (diffPct <= mergeTolerancePct) {
        group.add(cur);
      } else {
        out.add(_combine(group));
        group = [cur];
      }
    }
    out.add(_combine(group));
    return out;
  }

  static MergedLevel _combine(List<MergedLevel> group) {
    final parts = [for (final g in group) ...g.parts];
    var wsum = 0.0;
    var psum = 0.0;
    for (final p in parts) {
      wsum += p.weight;
      psum += p.price * p.weight;
    }
    final price = wsum <= 0 ? parts.first.price : psum / wsum;
    return MergedLevel(price: price, kind: parts.first.kind, parts: parts);
  }

  /// 成交密集区：把最近 60 根的 [low, high] 分成若干桶，
  /// 找成交量最大的那个桶，用它的中位价作为价位。
  static PriceLevel? _volumeNode(List<Bar> bars, double price) {
    final from = bars.length - swingLookback < 0 ? 0 : bars.length - swingLookback;
    final seg = bars.sublist(from);
    if (seg.length < 10) return null;

    var hi = seg.first.h;
    var lo = seg.first.l;
    for (final b in seg) {
      if (b.h > hi) hi = b.h;
      if (b.l < lo) lo = b.l;
    }
    if (hi <= lo) return null;

    final step = (hi - lo) / volumeBuckets;
    if (step <= 0) return null;
    final vols = List<double>.filled(volumeBuckets, 0);
    for (final b in seg) {
      // 用 K 线中点归桶
      final mid = (b.h + b.l) / 2;
      final idx = ((mid - lo) / step).floor().clamp(0, volumeBuckets - 1);
      vols[idx] += b.v;
    }
    var bestIdx = 0;
    var bestVol = vols[0];
    for (var i = 1; i < volumeBuckets; i++) {
      if (vols[i] > bestVol) {
        bestVol = vols[i];
        bestIdx = i;
      }
    }
    if (bestVol <= 0) return null;
    final center = lo + step * (bestIdx + 0.5);
    // 离现价太远（>15%）就不列，那不是「密集区」而是历史
    final distPct = (center - price).abs() / price * 100;
    if (distPct > 15) return null;

    return PriceLevel(
      price: center,
      kind: _kindOf(center, price),
      source: LevelSource.volumeNode,
      basis:
          '近 ${seg.length} 根成交最密集的价位带'
          '（${(lo + step * bestIdx).toStringAsFixed(2)}~${(lo + step * (bestIdx + 1)).toStringAsFixed(2)}）',
      weight: 1,
    );
  }

  static String _dateAt(List<Bar> bars, int i) {
    if (i < 0 || i >= bars.length) return '?';
    return barDateOf(bars[i].t) ?? bars[i].t;
  }
}

/// 渲染成给模型读的中文块。
///
/// 缺失时返回空串（缺失即沉默）；有内容时每行都带依据。
String renderPriceLevels(PriceLevelSheet s) {
  if (s.isEmpty) return '';
  final b = StringBuffer();
  b.writeln(
    '【支撑压力清单】现价 ${s.lastPrice.toStringAsFixed(2)}'
    '${s.lastDate == null ? '' : '（数据截至 ${s.lastDate}）'}',
  );

  if (s.pivots.isNotEmpty) {
    b.writeln('关键位（现价附近）：');
    for (final p in s.pivots.take(3)) {
      b.writeln('  ${p.price.toStringAsFixed(2)} · ${p.strengthLabel} · ${p.basis}');
    }
  }

  if (s.resistances.isNotEmpty) {
    b.writeln('压力（由近到远）：');
    for (final r in s.resistances.take(5)) {
      final dist = (r.price - s.lastPrice) / s.lastPrice * 100;
      b.writeln(
        '  ${r.price.toStringAsFixed(2)}（+${dist.toStringAsFixed(1)}%）'
        ' · ${r.strengthLabel} · ${r.basis}',
      );
    }
  }

  if (s.supports.isNotEmpty) {
    b.writeln('支撑（由近到远）：');
    for (final x in s.supports.take(5)) {
      final dist = (s.lastPrice - x.price) / s.lastPrice * 100;
      b.writeln(
        '  ${x.price.toStringAsFixed(2)}（-${dist.toStringAsFixed(1)}%）'
        ' · ${x.strengthLabel} · ${x.basis}',
      );
    }
  }

  for (final n in s.notes) {
    b.writeln('说明：$n');
  }

  b.writeln('注意：强度只表示有几个独立来源指向同一位置，不代表价格一定在此转向。');
  return b.toString().trimRight();
}
