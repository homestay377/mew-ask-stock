/// 情绪周期判定。
///
/// ## 为什么要单独一层
///
/// 缠论管「结构」，不管「今天这个市场能不能做」。
/// 同一只票的三买，在冰点期是陷阱，在发酵期是加速点。
/// 这一层只回答一个问题：**当下处在情绪周期的哪个阶段，仓位该给多少**。
///
/// ## 六阶段（按 A 股短线通行口径）
///
/// ```
/// 冰点 → 修复 → 发酵 → 高潮 → 分歧 → 退潮 → 冰点
/// ```
///
/// | 阶段 | 特征 | 仓位 |
/// |---|---|---|
/// | 冰点 | 涨停少、跌停多、连板断、缩量 | 0-1 成，只做超跌反抽 |
/// | 修复 | 跌停收敛、首板增多、高度回升 | 2-3 成，试错首板/二板 |
/// | 发酵 | 涨停扩散、高度抬升、成交额放大 | 5-7 成，做主升与接力 |
/// | 高潮 | 涨停极多、高度见顶、一致性过强 | 减到 3 成，只做兑现不做追高 |
/// | 分歧 | 高位股炸板、封板率下降、量能顶背离 | 1-2 成，只做低吸不接力 |
/// | 退潮 | 跌停增多、连板断板、赚钱效应消失 | 空仓或 1 成以下 |
///
/// ## 打分的边界
///
/// 每个维度给 -2..+2，加权求和后映射阶段。**分数不对外**，
/// 只输出阶段、仓位区间和逐条依据——分数会让下游误以为能跨日比较。
library;

/// 市场宽度快照。取不到的字段传 null，该维度直接跳过（不按 0 计）。
class EmotionInput {
  const EmotionInput({
    this.limitUp,
    this.limitDown,
    this.maxBoards,
    this.boardCount2Plus,
    this.advance,
    this.decline,
    this.amountYi,
    this.prevAmountYi,
    this.amountMa5Yi,
    this.indexChangePct,
    this.asOf,
  });

  /// 涨停家数。
  final int? limitUp;

  /// 跌停家数。
  final int? limitDown;

  /// 最高连板数（几连板）。
  final int? maxBoards;

  /// 二板及以上家数（连板梯队厚度）。
  final int? boardCount2Plus;

  /// 上涨家数。
  final int? advance;

  /// 下跌家数。
  final int? decline;

  /// 两市成交额（亿）。
  final double? amountYi;

  /// 上一交易日成交额（亿）。
  final double? prevAmountYi;

  /// 近 5 日平均成交额（亿）。
  final double? amountMa5Yi;

  /// 主要指数涨跌幅（取创业板或深成指，代表小盘弹性）。
  final double? indexChangePct;

  final String? asOf;
}

/// 情绪周期阶段。
enum EmotionPhase {
  ice('冰点', 0, 1),
  repair('修复', 2, 3),
  ferment('发酵', 5, 7),
  climax('高潮', 3, 3),
  diverge('分歧', 1, 2),
  ebb('退潮', 0, 1);

  const EmotionPhase(this.label, this.minPosition, this.maxPosition);
  final String label;

  /// 建议仓位下限（成）。
  final int minPosition;

  /// 建议仓位上限（成）。
  final int maxPosition;

  String get positionHint => minPosition == maxPosition ? '$minPosition 成' : '$minPosition-$maxPosition 成';
}

/// 判定结果。
class EmotionCycle {
  EmotionCycle({
    required this.phase,
    required this.reasons,
    required this.warnings,
    required this.dimensions,
    this.asOf,
  });

  final EmotionPhase phase;

  /// 支撑这个阶段的依据，每条带数字。
  final List<String> reasons;

  /// 反向信号（与主结论冲突的项）。不隐藏——冲突本身就是信息。
  final List<String> warnings;

  /// 逐维度明细，便于复核。
  final Map<String, String> dimensions;

  final String? asOf;

  /// 是否适合开新仓。
  bool get canOpenNew => phase == EmotionPhase.repair || phase == EmotionPhase.ferment;

  /// 是否只减不加。
  ///
  /// 冰点也算：冰点期没有赚钱效应，新开仓等于接刀，只能等修复信号。
  bool get reduceOnly =>
      phase == EmotionPhase.climax ||
      phase == EmotionPhase.diverge ||
      phase == EmotionPhase.ebb ||
      phase == EmotionPhase.ice;

  Map<String, dynamic> toJson() => {
    'phase': phase.name,
    'phase_label': phase.label,
    'position': phase.positionHint,
    'can_open_new': canOpenNew,
    'reduce_only': reduceOnly,
    'reasons': reasons,
    'warnings': warnings,
    'dimensions': dimensions,
    'as_of': asOf,
  };

  /// 主入口。
  static EmotionCycle judge(EmotionInput i) {
    final reasons = <String>[];
    final warns = <String>[];
    final dims = <String, String>{};
    var score = 0;
    var weight = 0;

    void add(String key, int s, String note, {int w = 1}) {
      score += s * w;
      weight += w;
      dims[key] = note;
    }

    // ---------- 1. 涨跌停对比（权重最高）----------
    final lu = i.limitUp;
    final ld = i.limitDown;
    if (lu != null && ld != null) {
      final ratio = ld == 0 ? 99.0 : lu / ld;
      final s = lu >= 80 && ratio >= 4
          ? 2
          : lu >= 50 && ratio >= 2.5
          ? 1
          : lu >= 30 && ratio >= 1.5
          ? 0
          : lu < 25 || ratio < 0.8
          ? -2
          : -1;
      add('涨跌停', s, '涨停 $lu / 跌停 $ld，比值 ${ratio >= 99 ? '∞' : ratio.toStringAsFixed(1)}', w: 2);
      if (s >= 1) {
        reasons.add('涨停 $lu 家、跌停 $ld 家，赚钱效应占优');
      } else if (s <= -1) {
        reasons.add('涨停 $lu 家、跌停 $ld 家，亏钱效应主导');
      }
      if (lu >= 70 && ld >= 15) {
        warns.add('涨停 $lu 家但同时跌停 $ld 家，分化严重，不是全面做多环境');
      }
    }

    // ---------- 2. 连板高度 ----------
    final mb = i.maxBoards;
    if (mb != null) {
      final s = mb >= 6
          ? 2
          : mb >= 4
          ? 1
          : mb >= 3
          ? 0
          : -1;
      add('连板高度', s, '最高 $mb 连板', w: 2);
      reasons.add('连板高度 $mb 板');
      if (mb >= 6) warns.add('高度已达 $mb 板，接力风险大，只做首板不做高位');
    }

    // ---------- 3. 连板梯队厚度 ----------
    final b2 = i.boardCount2Plus;
    if (b2 != null) {
      final s = b2 >= 25
          ? 2
          : b2 >= 12
          ? 1
          : b2 >= 6
          ? 0
          : -1;
      add('连板梯队', s, '二板及以上 $b2 家', w: 1);
    }

    // ---------- 4. 涨跌家数 ----------
    final adv = i.advance;
    final dec = i.decline;
    if (adv != null && dec != null && adv + dec > 0) {
      final pct = adv / (adv + dec);
      final s = pct >= 0.65
          ? 2
          : pct >= 0.55
          ? 1
          : pct >= 0.45
          ? 0
          : pct >= 0.35
          ? -1
          : -2;
      add('涨跌家数', s, '涨 $adv / 跌 $dec，上涨占比 ${(pct * 100).toStringAsFixed(1)}%', w: 2);
      reasons.add('上涨家数占比 ${(pct * 100).toStringAsFixed(1)}%');
    }

    // ---------- 5. 成交额 ----------
    final amt = i.amountYi;
    final prev = i.prevAmountYi;
    final ma5 = i.amountMa5Yi;
    if (amt != null) {
      if (prev != null && prev > 0) {
        final chg = (amt - prev) / prev;
        final s = chg >= 0.1
            ? 2
            : chg >= 0.03
            ? 1
            : chg > -0.03
            ? 0
            : chg > -0.1
            ? -1
            : -2;
        add('成交额环比', s, '${amt.toStringAsFixed(0)} 亿，较上日 ${(chg * 100).toStringAsFixed(1)}%', w: 2);
        reasons.add('成交额 ${amt.toStringAsFixed(0)} 亿，环比 ${(chg * 100).toStringAsFixed(1)}%');
      } else if (ma5 != null && ma5 > 0) {
        final chg = (amt - ma5) / ma5;
        final s = chg >= 0.08
            ? 1
            : chg > -0.08
            ? 0
            : -1;
        add('成交额', s, '${amt.toStringAsFixed(0)} 亿，5 日均 ${ma5.toStringAsFixed(0)} 亿', w: 1);
      }
    }

    // ---------- 6. 指数 ----------
    final ic = i.indexChangePct;
    if (ic != null) {
      final s = ic >= 1.5
          ? 2
          : ic >= 0.5
          ? 1
          : ic > -0.5
          ? 0
          : ic > -1.5
          ? -1
          : -2;
      add('指数', s, '${ic >= 0 ? '+' : ''}${ic.toStringAsFixed(2)}%', w: 1);
    }

    if (weight == 0) {
      return EmotionCycle(
        phase: EmotionPhase.ferment,
        reasons: const ['没有取到任何市场宽度数据，无法判定情绪周期'],
        warnings: const [],
        dimensions: const {},
        asOf: i.asOf,
      );
    }

    // 归一化到 -2..+2 再映射
    final avg = score / weight;
    final phase = _map(avg, i);
    if (warns.isEmpty) {
      // 无冲突时补一条方向一致的确认
      dims['_avg'] = '加权均值 ${avg.toStringAsFixed(2)}';
    } else {
      dims['_avg'] = '加权均值 ${avg.toStringAsFixed(2)}（存在冲突信号）';
    }

    return EmotionCycle(
      phase: phase,
      reasons: reasons,
      warnings: warns,
      dimensions: dims,
      asOf: i.asOf,
    );
  }

  /// 均值 → 阶段。
  ///
  /// 阈值不对称是有意的：**高潮和退潮的外形很像**（都是极端），
  /// 区分靠的是连板高度与成交额是否还在放大。
  static EmotionPhase _map(double avg, EmotionInput i) {
    if (avg >= 1.4) {
      // 极强：高度是否还在升、量是否还在放，决定是发酵还是高潮
      final mb = i.maxBoards ?? 0;
      final amt = i.amountYi;
      final prev = i.prevAmountYi;
      final shrinking = (amt != null && prev != null && prev > 0) ? (amt - prev) / prev < 0.02 : false;
      if (mb >= 6 || shrinking) return EmotionPhase.climax;
      return EmotionPhase.ferment;
    }
    if (avg >= 0.6) return EmotionPhase.ferment;
    if (avg >= 0.05) return EmotionPhase.repair;
    if (avg > -0.6) return EmotionPhase.diverge;
    if (avg > -1.2) return EmotionPhase.ebb;
    return EmotionPhase.ice;
  }
}
