/// 主线阶段的双路径对照。
///
/// ## 为什么需要这个文件
///
/// 项目里现在有**两套独立的阶段判断**，它们看的是不同的东西：
///
/// | 路径 | 依据 | 时间跨度 | 位置 |
/// |---|---|---|---|
/// | `MainlineScanner._stage()` | 当日环比 + 涨停家数 + 中军 | **单日快照** | `mainline.dart:281` |
/// | `RotationAnalyzer.analyze()` | 逐日归档的排名/占比变化 | **跨日比较** | `rotation.dart` |
///
/// 两者可能给出矛盾的结论。例如：
///  - `_stage()` 看到今天涨停 15 家 → 判「加速」
///  - `rotation` 看到这个板块连续三天占比下滑 → 判「削弱」
///
/// 以前这两个结论只是并列摆着，AI 不知道以哪个为准，也不知道为什么矛盾。
///
/// ## 本文件做什么
///
/// **不改任何一方的判定**，只做三件事：
///
///  1. 把两者的结论摆在一起，标出各自依据的时间范围
///  2. 判定两者是否一致，不一致时说清「矛盾在哪」
///  3. 给出「什么时候该信哪个」的规则
///
/// 这是一层**解释**，不是第三套判定。它不产生新的阶段结论。
library;

import 'mainline.dart';
import 'rotation.dart';

/// 两条路径的一致性。
enum StageAgreement {
  /// 两条路径指向同一方向。
  consistent('一致'),

  /// 两条路径结论不同，但各有依据——不是谁错了。
  divergent('分歧'),

  /// 只有一条路径有数据。
  partial('单边有效'),

  /// 两条都没有足够数据。
  insufficient('数据不足');

  const StageAgreement(this.label);
  final String label;
}

/// 双路径对照结果。
class StageCrossCheck {
  StageCrossCheck({
    required this.agreement,
    required this.singleDayStages,
    required this.rotationState,
    required this.notes,
    required this.preference,
    required this.coveredDays,
  });

  final StageAgreement agreement;

  /// 当日快照路径：板块名 → 阶段（`启动`/`发酵`/`加速`/`分歧`/`退潮`/`观察`）。
  ///
  /// 来自 `MainlineSector.stage`，即 `_stage()` 的产出。
  final Map<String, String> singleDayStages;

  /// 跨日路径的结论。null = 归档不足 2 天，这条路径无效。
  final RotationState? rotationState;

  /// 每条对照说明（一句话，带依据）。
  final List<String> notes;

  /// 该优先信哪个。
  final StagePreference preference;

  /// 归档覆盖的天数，决定跨日路径的可信度。
  final int coveredDays;

  bool get isEmpty => singleDayStages.isEmpty && rotationState == null;

  Map<String, dynamic> toJson() => {
    'agreement': agreement.name,
    'agreement_label': agreement.label,
    if (singleDayStages.isNotEmpty) 'single_day_stages': singleDayStages,
    if (rotationState != null) 'rotation_state': rotationState!.name,
    if (rotationState != null) 'rotation_label': rotationState!.label,
    'covered_days': coveredDays,
    'notes': notes,
    'preference': preference.name,
    'preference_label': preference.label,
    'disclaimer': '两条路径看的是不同时间跨度，分歧不代表谁错了；判断以你自己引用的数字为准',
  };
}

/// 该优先采信哪条路径。
enum StagePreference {
  /// 当日快照更可靠：归档太少，跨日路径不可信。
  singleDay('优先当日快照', '历史归档不足，跨日比较没有足够样本'),

  /// 跨日路径更可靠：单日快照容易被一天的异动误导。
  rotation('优先跨日比较', '单日快照只看一天，跨日序列能看出是在扩散还是收缩'),

  /// 两者都有道理，需要一起看。
  both('两条一起看', '各自依据不同，都引用出来让用户判断'),

  /// 都没有。
  none('都不足以判断', '数据不足，不下阶段结论');

  const StagePreference(this.label, this.reason);
  final String label;
  final String reason;
}

/// 分析入口。
class StageCrossChecker {
  const StageCrossChecker._();

  /// 跨日路径至少要有几天归档才值得采信。
  ///
  /// 2 天只能看出「变了」，看不出「在扩散还是在收缩」。
  /// 3 天是「连续」的最低下限——与 `LifeStats.expandStreak` 的口径一致。
  static const minDaysForRotation = 3;

  /// 从主线扫描结果与轮动结果生成对照。
  static StageCrossCheck check(MainlineResult mainline, RotationResult rotation) {
    // ---- 1. 收集当日快照阶段 ----
    final singleDay = <String, String>{};
    for (final s in mainline.sectors) {
      final st = s.stage;
      if (st != null && st.isNotEmpty) singleDay[s.name] = st;
    }

    // ---- 2. 跨日路径是否有效 ----
    final covered = rotation.coveredDays;
    final rotState = rotation.state == RotationState.insufficient ? null : rotation.state;

    // ---- 3. 都没有数据 ----
    if (singleDay.isEmpty && rotState == null) {
      return StageCrossCheck(
        agreement: StageAgreement.insufficient,
        singleDayStages: const {},
        rotationState: null,
        notes: ['当日快照没有可用的阶段判定', '跨日归档不足 $minDaysForRotation 天，无法比较'],
        preference: StagePreference.none,
        coveredDays: covered,
      );
    }

    // ---- 4. 只有一条路径有效 ----
    if (rotState == null) {
      return StageCrossCheck(
        agreement: StageAgreement.partial,
        singleDayStages: singleDay,
        rotationState: null,
        notes: [
          '当日快照：${singleDay.entries.map((e) => '${e.key} ${e.value}').take(3).join('、')}',
          '跨日归档只有 $covered 天（需 ≥$minDaysForRotation 天），这次不采信跨日路径',
        ],
        preference: StagePreference.singleDay,
        coveredDays: covered,
      );
    }
    if (singleDay.isEmpty) {
      return StageCrossCheck(
        agreement: StageAgreement.partial,
        singleDayStages: const {},
        rotationState: rotState,
        notes: ['当日快照没有阶段判定（可能扫描失败）', '跨日比较：${rotState.label}'],
        preference: StagePreference.rotation,
        coveredDays: covered,
      );
    }

    // ---- 5. 两条都有，判断一致性 ----
    final notes = <String>[];
    final head = _headSector(mainline);
    final headStage = head == null ? null : singleDay[head];
    // 供下面的字符串插值用：headStage 在这些分支里已确认为非空，
    // 直接写 $headStage 会让 Dart 判成「可空插值」，所以先取一个非空副本。
    final stageText = headStage ?? '—';

    notes.add('当日快照（单日）：${singleDay.entries.map((e) => '${e.key} ${e.value}').take(3).join('、')}');
    notes.add('跨日比较（$covered 天）：${rotState.label}');

    // 一致性判定：当日「加速/发酵」+ 跨日「延续」= 一致
    //              当日「退潮/分歧」+ 跨日「削弱/切换」= 一致
    //              其余组合 = 分歧
    final bullish = {'启动', '发酵', '加速'};
    final bearish = {'分歧', '退潮'};
    final rotBullish = {RotationState.continuing, RotationState.watching};
    final rotBearish = {RotationState.switching};

    // ★ `broadMarket`（全市场普涨）**不属于任何一侧**。
    //
    //   它说的是「所有板块都在涨，不宜归因单一主线」，本身不含方向。
    //   把它塞进「看跌」会导致两个结论都反了：
    //     · 当日「加速」+ 普涨 → 被判成分歧（实际一致：都在涨）
    //     · 当日「退潮」+ 普涨 → 被判成一致（实际分歧：这个板块跑输大盘）
    //   所以它单独处理：普涨时，板块当日走强算一致，走弱算分歧（跑输大盘）。
    final isBroadMarket = rotState == RotationState.broadMarket;

    final dayBull = headStage != null && bullish.contains(headStage);
    final dayBear = headStage != null && bearish.contains(headStage);
    final rotBull = rotBullish.contains(rotState);
    final rotBear = rotBearish.contains(rotState);

    StageAgreement agreement;
    if (isBroadMarket) {
      // 全市场普涨：方向来自市场，不是这个板块自己。
      // 板块当日也走强 → 一致；板块当日走弱 → 它跑输了大盘，是真分歧。
      if (dayBull) {
        agreement = StageAgreement.consistent;
        notes.add(
          '两条路径方向一致：全市场在放量（不是某条主线独占资金），'
          '这个板块当日也在走强（$stageText），是普涨里的顺势板块',
        );
      } else if (dayBear) {
        agreement = StageAgreement.divergent;
        notes.add(
          '**分歧**：全市场在放量，但这个板块当日是「$stageText」——'
          '它跑输了大盘，不是普涨的受益方。这种板块要单独看，别当成主线',
        );
      } else {
        agreement = StageAgreement.divergent;
        notes.add(
          '全市场在放量，但这个板块当日阶段是「$stageText」，'
          '不属于明确的强弱两侧，需要看它自己的成交额占比变化',
        );
      }
    } else if ((dayBull && rotBull) || (dayBear && rotBear)) {
      agreement = StageAgreement.consistent;
      notes.add('两条路径方向一致，可以互相印证');
    } else if (dayBull && rotBear) {
      agreement = StageAgreement.divergent;
      notes.add(
        '**分歧**：当日快照说「$stageText」（今天在走强），'
        '但跨日比较说「${rotState.label}」（多日看在走弱或换方向）。'
        '这种情况常见于「一日反弹但趋势还在退」，不要只看今天。',
      );
    } else if (dayBear && rotBull) {
      agreement = StageAgreement.divergent;
      notes.add(
        '**分歧**：当日快照说「$stageText」（今天在退），'
        '但跨日比较说「${rotState.label}」（多日看在延续）。'
        '常见于「主升途中的一次分歧」，要看是不是能重新转一致。',
      );
    } else {
      agreement = StageAgreement.divergent;
      notes.add('两条路径的结论不属于同一方向组，无法互相印证，两条都引用出来');
    }

    // ---- 6. 采信建议 ----
    StagePreference pref;
    if (covered < minDaysForRotation) {
      pref = StagePreference.singleDay;
      notes.add('归档只有 $covered 天（<$minDaysForRotation），跨日路径的样本太少，建议以当日快照为主');
    } else if (agreement == StageAgreement.consistent) {
      pref = StagePreference.both;
      notes.add('样本足够且方向一致，两条都可以引用');
    } else {
      pref = StagePreference.both;
      notes.add('样本足够但结论分歧，两条都写出来，说明分歧在哪，不要替用户选一个');
    }

    return StageCrossCheck(
      agreement: agreement,
      singleDayStages: singleDay,
      rotationState: rotState,
      notes: notes,
      preference: pref,
      coveredDays: covered,
    );
  }

  /// 当日成交额占比最高的板块。
  static String? _headSector(MainlineResult r) {
    String? best;
    double bestShare = -1;
    for (final s in r.sectors) {
      final sh = s.amountSharePct;
      if (sh == null) continue;
      if (sh > bestShare) {
        bestShare = sh;
        best = s.name;
      }
    }
    return best;
  }
}

/// 渲染成给模型读的中文块。
///
/// 两条路径都无效时返回空串（缺失即沉默）。
String renderStageCrossCheck(StageCrossCheck c) {
  if (c.isEmpty) return '';
  final b = StringBuffer();
  b.writeln('【主线阶段 · 双路径对照】${c.agreement.label}');

  for (final n in c.notes) {
    b.writeln('  · $n');
  }

  b.writeln('采信建议：${c.preference.label} —— ${c.preference.reason}');
  b.writeln('说明：当日快照看的是「今天一天」，跨日比较看的是「这几天怎么变」。');
  b.writeln('     两者矛盾时不是谁错了，是时间跨度不同；请把两个结论和各自依据都写出来。');
  return b.toString().trimRight();
}
