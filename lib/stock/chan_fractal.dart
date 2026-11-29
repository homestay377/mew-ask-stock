/// 分型层：包含处理 + 顶底分型 + 强势/普通判定 + 分型停顿 + 验证分型。
///
/// ## 为什么单独一个文件
///
/// 这一层只做**形态识别**，不参与任何买卖点判定。
/// 现有 `chan_analysis.dart` 里的二买/三买/背驰逻辑完全不动，
/// 这里算出来的东西只是**附加信息**，通过 `toJson` 的 `fractals` 字段给模型参考。
///
/// 分型判错只会多一条错信息，不会让原有结论变错。
///
/// ## 强势分型的判定（唯一口径）
///
/// **包含处理之后**，取左/中/右三根合并 K：
///
///  底分型：中.low < 左.low 且 中.low < 右.low，中.high < 左.high 且 中.high < 右.high
///  顶分型：中.high > 左.high 且 中.high > 右.high，中.low > 左.low 且 中.low > 右.low
///
/// **强势底分型**：右 K 的收盘价 > 左 K 的最高价
/// **强势顶分型**：右 K 的收盘价 < 左 K 的最低价
///
/// 不满足就是普通分型。就这一条，不做别的打分。
///
/// 注意：比较用的是**合并后**的左右 K，不是原始 K。
/// 合并 K 的 high/low 可能被压扁，但收盘价用的是合并段最后一根原始 K 的收盘价。
library;

import 'chanlun.dart';

/// 分型方向。
enum FractalType {
  top('顶分型'),
  bottom('底分型');

  const FractalType(this.label);
  final String label;
}

/// 包含处理后的 K 线。
///
/// 一根合并 K 可能对应原始序列的多根，用 [startIdx] / [endIdx] 记录范围。
class MergedBar {
  const MergedBar({
    required this.startIdx,
    required this.endIdx,
    required this.high,
    required this.low,
    required this.close,
    required this.volume,
    required this.time,
    required this.count,
  });

  /// 合并的原始 K 线起始索引（含）。
  final int startIdx;

  /// 合并的原始 K 线结束索引（含）。
  final int endIdx;

  /// 合并后的最高价。
  ///
  /// 向上合并取 max，向下合并取 min。**可能低于段内某根原始 K 的 open**，
  /// 所以不要用它和 open 算实体，实体要用原始 K。
  final double high;

  /// 合并后的最低价。向上取 max，向下取 min。
  final double low;

  /// 合并段**最后一根原始 K** 的收盘价。
  ///
  /// 强势判定比较的就是这个值——它才是肉眼看到的「右 K 收盘」。
  final double close;

  /// 合并段成交量之和。
  final double volume;

  /// 合并段最后一根的时间。
  final String time;

  /// 这一段合并了几根原始 K 线。1 = 没有发生包含。
  final int count;
}

/// 一个分型。
class Fractal {
  const Fractal({
    required this.type,
    required this.isStrong,
    required this.midIdx,
    required this.leftIdx,
    required this.rightIdx,
    required this.leftHigh,
    required this.leftLow,
    required this.rightClose,
    required this.high,
    required this.low,
    required this.time,
  });

  final FractalType type;

  /// 强势分型。
  ///
  /// 底分型：右 K 收盘 > 左 K 最高
  /// 顶分型：右 K 收盘 < 左 K 最低
  final bool isStrong;

  /// 中间那根（分型顶点）在**原始 K 线序列**中的索引。
  final int midIdx;

  /// 左 K 的原始索引。
  final int leftIdx;

  /// 右 K 的原始索引。
  final int rightIdx;

  /// 左 K（合并后）的最高价。强势判定的比较基准。
  final double leftHigh;

  /// 左 K（合并后）的最低价。
  final double leftLow;

  /// 右 K 的收盘价（合并段最后一根原始 K 的收盘）。
  final double rightClose;

  /// 分型区间的最高价。
  final double high;

  /// 分型区间的最低价。
  final double low;

  /// 右 K 的时间。
  final String time;

  /// 底分型的失效价位 = 分型最低点；顶分型 = 分型最高点。
  double get invalidation => type == FractalType.bottom ? low : high;

  /// 一句话说明为什么是强势/普通。
  String get strengthBasis => type == FractalType.bottom
      ? '右K收${rightClose.toStringAsFixed(2)} ${isStrong ? '>' : '≤'} 左K高${leftHigh.toStringAsFixed(2)}'
      : '右K收${rightClose.toStringAsFixed(2)} ${isStrong ? '<' : '≥'} 左K低${leftLow.toStringAsFixed(2)}';

  Map<String, dynamic> toJson() => {
    'type': type.name,
    'type_label': type.label,
    'strong': isStrong,
    'strength_label': isStrong ? '强势' : '普通',
    'mid_idx': midIdx,
    'left_idx': leftIdx,
    'right_idx': rightIdx,
    'date': time,
    'left_high': leftHigh,
    'left_low': leftLow,
    'right_close': rightClose,
    'high': high,
    'low': low,
    'invalidation': invalidation,
    'basis': strengthBasis,
  };
}

/// 分型层入口。
class ChanFractal {
  const ChanFractal._();

  /// 验证分型「明显抬高」的最小幅度。
  static const validateGap = 0.003;

  /// 包含处理。
  ///
  /// 规则（标准缠论）：
  ///  - 前一根与当前根存在包含关系时合并
  ///  - 方向向上：高点取高者，低点取高者
  ///  - 方向向下：高点取低者，低点取低者
  ///  - 无包含时直接追加，并用新高/新低更新方向
  static List<MergedBar> merge(List<Bar> bars) {
    if (bars.isEmpty) return const [];

    final out = <MergedBar>[
      MergedBar(
        startIdx: 0,
        endIdx: 0,
        high: bars[0].h,
        low: bars[0].l,
        close: bars[0].c,
        volume: bars[0].v,
        time: bars[0].t,
        count: 1,
      ),
    ];

    var up = true;

    for (var i = 1; i < bars.length; i++) {
      final b = bars[i];
      final prev = out.last;

      final contains = (prev.high >= b.h && prev.low <= b.l) || (b.h >= prev.high && b.l <= prev.low);
      if (!contains) {
        if (b.h > prev.high) {
          up = true;
        } else if (b.l < prev.low) {
          up = false;
        }
        out.add(
          MergedBar(
            startIdx: i,
            endIdx: i,
            high: b.h,
            low: b.l,
            close: b.c,
            volume: b.v,
            time: b.t,
            count: 1,
          ),
        );
        continue;
      }

      final high = up ? (prev.high > b.h ? prev.high : b.h) : (prev.high < b.h ? prev.high : b.h);
      final low = up ? (prev.low > b.l ? prev.low : b.l) : (prev.low < b.l ? prev.low : b.l);
      out[out.length - 1] = MergedBar(
        startIdx: prev.startIdx,
        endIdx: i,
        high: high,
        low: low,
        close: b.c,
        volume: prev.volume + b.v,
        time: b.t,
        count: prev.count + 1,
      );
    }
    return out;
  }

  /// 在合并序列上找分型。
  static List<Fractal> find(List<MergedBar> merged) {
    final out = <Fractal>[];
    for (var i = 1; i < merged.length - 1; i++) {
      final l = merged[i - 1];
      final m = merged[i];
      final r = merged[i + 1];

      final isTop = m.high > l.high && m.high > r.high && m.low > l.low && m.low > r.low;
      final isBottom = m.low < l.low && m.low < r.low && m.high < l.high && m.high < r.high;
      if (!isTop && !isBottom) continue;

      final type = isTop ? FractalType.top : FractalType.bottom;

      // ★ 强势判定的唯一条件
      final strong = isTop ? r.close < l.low : r.close > l.high;

      out.add(
        Fractal(
          type: type,
          isStrong: strong,
          midIdx: m.endIdx,
          leftIdx: l.endIdx,
          rightIdx: r.endIdx,
          leftHigh: l.high,
          leftLow: l.low,
          rightClose: r.close,
          high: isTop ? m.high : (l.high > r.high ? l.high : r.high),
          low: isBottom ? m.low : (l.low < r.low ? l.low : r.low),
          time: r.time,
        ),
      );
    }
    return out;
  }

  /// 分型停顿：分型之后紧接一根同向 K，且没有跌破/突破分型极值。
  ///
  /// 底分型停顿 = 右 K 之后那根是阳线，且最低价 >= 分型最低点。
  /// 顶分型对称。
  ///
  /// 返回停顿确认的那根 K 线在原始序列中的索引；没有停顿返回 null。
  static int? pauseIndex(List<Bar> bars, Fractal f) {
    final next = f.rightIdx + 1;
    if (next >= bars.length) return null;
    final b = bars[next];
    if (f.type == FractalType.bottom) {
      if (b.c <= b.o) return null;
      if (b.l < f.low) return null;
      return next;
    }
    if (b.c >= b.o) return null;
    if (b.h > f.high) return null;
    return next;
  }

  /// 验证分型：相邻两个同类型分型，后者比前者更极端（底更高 / 顶更低）。
  ///
  /// 返回被验证的那个分型（即**后一个**），没有则返回 null。
  static Fractal? validate(List<Fractal> all, Fractal f) {
    final same = all.where((x) => x.type == f.type).toList();
    final pos = same.indexWhere((x) => x.midIdx == f.midIdx);
    if (pos < 0 || pos + 1 >= same.length) return null;
    final next = same[pos + 1];
    if (f.type == FractalType.bottom) {
      if (next.low > f.low * (1 + validateGap)) return next;
    } else {
      if (next.high < f.high * (1 - validateGap)) return next;
    }
    return null;
  }

  /// 一次性算出全部分型，并附加停顿/验证标记。
  static List<Map<String, dynamic>> describe(List<Bar> bars, {int maxCount = 12}) {
    if (bars.isEmpty) return const [];
    final merged = merge(bars);
    final all = find(merged);
    if (all.isEmpty) return const [];

    final out = <Map<String, dynamic>>[];
    for (final f in all) {
      final j = f.toJson();
      final p = pauseIndex(bars, f);
      if (p != null) {
        j['pause_idx'] = p;
        j['pause_date'] = bars[p].t;
      }
      final v = validate(all, f);
      if (v != null) {
        j['validated_by_idx'] = v.midIdx;
        j['validated_by_date'] = v.time;
      }
      out.add(j);
    }

    if (out.length > maxCount) {
      return out.sublist(out.length - maxCount);
    }
    return out;
  }
}
