/// 支撑位 / 压力位的唯一实现。
///
/// 以前这套东西是散的：`key_level_rejection` 里为了判「上影打在什么位置」自己算了一遍
/// 均线值和前高，`review_write` 则干脆让用户手填 support/resistance——同一根「前高」
/// 两处各算一遍，口径还不完全一样。这里收口：
///
/// 输入 K 线 + 中枢，输出「价格 + 来源 + 在现价哪一侧 + 距离现价多少」。
///
/// ## 纪律
///  - 只报价位和来源，不报「必到」「必破」「强支撑」。位是让人拿 K 线自己核对的锚，不是结论。
///  - 中枢只认已经结束的（`box.e <= i`），BACKSET 没确认的不算数。
///  - 均线只取 20/60/120/250 四条，其余周期噪音大于信息。
///  - 每侧最多给 3 条，多了模型只会挑好听的用。
library;

import 'chanlun.dart';
import 'ma_analysis.dart';

/// 关键位在现价的哪一侧。
enum LevelSide { support, resistance }

/// 一个关键位。
class KeyLevel {
  KeyLevel({required this.price, required this.label, required this.side, required this.distancePct});

  /// 价位。
  final double price;

  /// 来源标签：`MA20` / `中枢上沿 ZG` / `中枢下沿 ZD` / `前高（60 根）` / `前低（60 根）`。
  final String label;

  /// 在现价上方（压力）还是下方（支撑）。
  final LevelSide side;

  /// 相对现价的百分比距离，正数=在上方。
  final double distancePct;

  Map<String, dynamic> toJson() => {
    'price': double.parse(price.toStringAsFixed(2)),
    'side': side == LevelSide.resistance ? 'resistance' : 'support',
    'label': label,
    'distance_pct': double.parse(distancePct.toStringAsFixed(2)),
  };
}

/// 关键位计算。纯函数，无状态。
class KeyLevels {
  KeyLevels._();

  /// 参与判定的均线周期。
  static const maPeriods = <int>[20, 60, 120, 250];

  /// 前高 / 前低的回看根数。
  static const prevLookback = 60;

  /// 每侧最多返回几条。
  static const maxPerSide = 3;

  /// 两条位价格差在现价的这个比例内，视为同一位（只留更近的那条）。
  static const sameLevelPct = 0.003;

  /// 关键均线现值；`MA20` 这类短周期不足时不返回。
  static Map<String, double> maValues(List<Bar> bars) {
    final out = <String, double>{};
    if (bars.length < 20) return out;
    final ma = MaAnalyzer.analyze(bars);
    for (final p in ma.points) {
      final v = p.value;
      if (v == null) continue;
      if (maPeriods.contains(p.period)) out['MA${p.period}'] = v;
    }
    return out;
  }

  /// 第 [i] 根**之前** [prevLookback] 根内的最高价与最低价，返回 `[high, low]`。
  ///
  /// 不含第 [i] 根本身——用它判「打到前高」时，本根不能算自己的前高。
  static List<double> prevHighLow(List<Bar> bars, int i, {int lookback = prevLookback}) {
    final from = i - lookback < 0 ? 0 : i - lookback;
    var high = 0.0;
    var low = 0.0;
    for (var k = from; k < i; k++) {
      if (bars[k].h > high) high = bars[k].h;
      if (low == 0 || bars[k].l < low) low = bars[k].l;
    }
    return [high, low];
  }

  /// 第 [at] 根（默认最后一根）收盘时的全部关键位，按侧分组、每侧只留最近的几条。
  static List<KeyLevel> of(List<Bar> bars, {List<ChanBox> boxes = const [], int? at}) {
    if (bars.isEmpty) return const [];
    final i = at == null || at >= bars.length ? bars.length - 1 : (at < 0 ? 0 : at);
    final close = bars[i].c;
    if (close <= 0) return const [];

    final all = <KeyLevel>[];

    void add(double price, String label) {
      if (price <= 0) return;
      all.add(
        KeyLevel(
          price: price,
          label: label,
          side: price > close ? LevelSide.resistance : LevelSide.support,
          distancePct: (price - close) / close * 100,
        ),
      );
    }

    for (final e in maValues(bars).entries) {
      add(e.value, e.key);
    }
    for (final box in boxes) {
      // 只认已经走完的中枢，避免把未确认的 ZG/ZD 当成铁板。
      if (box.e > i) continue;
      add(box.zg, '中枢上沿 ZG');
      add(box.zd, '中枢下沿 ZD');
    }
    final hl = prevHighLow(bars, i);
    add(hl[0], '前高（$prevLookback 根）');
    add(hl[1], '前低（$prevLookback 根）');

    return nearest(all, close);
  }

  /// 每侧按距离升序取 [maxPerSide] 条，并合并价格几乎重合的位。
  static List<KeyLevel> nearest(List<KeyLevel> all, double close) {
    final out = <KeyLevel>[];
    for (final side in LevelSide.values) {
      final list = all.where((e) => e.side == side).toList()
        ..sort((a, b) => a.distancePct.abs().compareTo(b.distancePct.abs()));
      final kept = <KeyLevel>[];
      for (final e in list) {
        if (kept.length >= maxPerSide) break;
        final dup = kept.any((k) => (k.price - e.price).abs() / close < sameLevelPct);
        if (dup) continue;
        kept.add(e);
      }
      out.addAll(kept);
    }
    // 压力由近到远、支撑由近到远，方便直接念。
    out.sort((a, b) => b.distancePct.compareTo(a.distancePct));
    return out;
  }

  /// 渲染成给模型读的一行；没有任何位返回空串（缺失即沉默）。
  static String render(List<KeyLevel> levels) {
    final up = levels.where((e) => e.side == LevelSide.resistance).toList();
    final down = levels.where((e) => e.side == LevelSide.support).toList();
    if (up.isEmpty && down.isEmpty) return '';

    String fmt(List<KeyLevel> list) => list
        .map(
          (e) =>
              '${e.price.toStringAsFixed(2)}（${e.label}，${e.distancePct >= 0 ? '+' : ''}${e.distancePct.toStringAsFixed(1)}%）',
        )
        .join(' / ');

    final b = StringBuffer('【关键位】');
    if (up.isNotEmpty) b.write('压力 ${fmt(up)}');
    if (up.isNotEmpty && down.isNotEmpty) b.write('；');
    if (down.isNotEmpty) b.write('支撑 ${fmt(down)}');
    return b.toString();
  }
}
