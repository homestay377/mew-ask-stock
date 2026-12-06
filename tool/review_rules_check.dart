// ignore_for_file: avoid_print
/// 复盘判定纪律的可执行版本（散文在 docs/review-loop.md 里，改规则这里会红）。
///
/// 本地直接跑：`dart tool/review_rules_check.dart`
/// CI 由 `test/review_rules_test.dart` 调用 [reviewRuleViolations]，同一套断言两处生效。
library;

import 'dart:io';

import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/review_journal.dart';
import 'package:mewhub/stock/review_verify.dart';

Bar _bar(String t, double o, double h, double l, double c) => Bar(o, h, l, c, t: t);

ReviewEntry _entry({
  required ReviewDirection direction,
  double close = 100,
  double? invalidation,
  double? target,
  List<double> support = const <double>[],
  List<double> resistance = const <double>[],
  int horizon = 5,
  String observDate = '2026-01-02',
  String period = 'day',
}) => ReviewEntry(
  symbol: 'TEST',
  direction: direction,
  observDate: observDate,
  observClose: close,
  basis: 'rule-check',
  invalidation: invalidation,
  target: target,
  support: support,
  resistance: resistance,
  horizon: horizon,
  period: period,
);

/// 返回所有被违反的判定纪律；空列表表示全部通过。
List<String> reviewRuleViolations() {
  final List<String> bad = <String>[];
  void expectOutcome(String name, VerifyResult r, ReviewOutcome want) {
    if (r.outcome != want) bad.add('$name: 期望 ${want.code}，实际 ${r.outcome.code}（${r.note}）');
  }

  // 1. 同一根内目标与失效位都被触及 → 按失效记（不给账本刷胜率）。
  final both = verifyEntry(_entry(direction: ReviewDirection.bull, invalidation: 95, target: 110), <Bar>[
    _bar('2026-01-02', 100, 100, 100, 100),
    _bar('2026-01-05', 100, 111, 94, 108),
  ]);
  expectOutcome('同根双触按失效', both, ReviewOutcome.miss);

  // 2. 不同根先触失效 → 失效；即便后面触了目标，也不能翻成成立。
  final invFirst = verifyEntry(_entry(direction: ReviewDirection.bull, invalidation: 95, target: 110), <Bar>[
    _bar('2026-01-02', 100, 100, 100, 100),
    _bar('2026-01-05', 100, 101, 94, 96),
    _bar('2026-01-06', 96, 112, 96, 111),
  ]);
  expectOutcome('先失效后目标仍记失效', invFirst, ReviewOutcome.miss);

  // 3. 窗口没走完且未触任何关键位 → 待验，不进命中率分母。
  final incomplete = verifyEntry(
    _entry(direction: ReviewDirection.bull, invalidation: 95, target: 110, horizon: 5),
    <Bar>[
      _bar('2026-01-02', 100, 100, 100, 100),
      _bar('2026-01-05', 100, 102, 99, 101),
      _bar('2026-01-06', 101, 103, 100, 102),
    ],
  );
  expectOutcome('窗口未满记待验', incomplete, ReviewOutcome.pending);

  // 4. 无目标位到期：涨 >= kFlatPct 成立，跌 <= -kFlatPct 失效，死区内记到期未达。
  VerifyResult flatEnd(double lastClose) => verifyEntry(_entry(direction: ReviewDirection.bull, horizon: 2), <Bar>[
    _bar('2026-01-02', 100, 100, 100, 100),
    _bar('2026-01-05', 100, 101, 99, 100.5),
    _bar('2026-01-06', 100, 102, 100, lastClose),
  ]);
  expectOutcome('无目标位到期兑现', flatEnd(102), ReviewOutcome.hit);
  expectOutcome('无目标位到期反向', flatEnd(98), ReviewOutcome.miss);
  expectOutcome('无目标位到期落在死区', flatEnd(100.5), ReviewOutcome.expired);

  // 5. 看空方向对称：跌到目标才算成立。
  final bear = verifyEntry(_entry(direction: ReviewDirection.bear, invalidation: 105, target: 90), <Bar>[
    _bar('2026-01-02', 100, 100, 100, 100),
    _bar('2026-01-05', 100, 101, 89, 90),
  ]);
  expectOutcome('看空触及目标成立', bear, ReviewOutcome.hit);

  // 6. 观望只验区间：缺区间不结论，收盘越界记失效，全程在区间内且窗口走完才算成立。
  expectOutcome(
    '观望缺区间不判成立',
    verifyEntry(_entry(direction: ReviewDirection.neutral), <Bar>[_bar('2026-01-05', 100, 101, 99, 100)]),
    ReviewOutcome.expired,
  );
  expectOutcome(
    '观望收盘越界记失效',
    verifyEntry(_entry(direction: ReviewDirection.neutral, support: <double>[95], resistance: <double>[105]), <Bar>[
      _bar('2026-01-05', 100, 100, 100, 106),
    ]),
    ReviewOutcome.miss,
  );
  expectOutcome(
    '观望在区间内成立',
    verifyEntry(
      _entry(direction: ReviewDirection.neutral, support: <double>[95], resistance: <double>[105], horizon: 2),
      <Bar>[_bar('2026-01-05', 100, 101, 99, 100), _bar('2026-01-06', 100, 102, 98, 101)],
    ),
    ReviewOutcome.hit,
  );

  // 7. 命中率分母只含已定论（hits + misses），待验与到期未达不进分母。
  final stats = ReviewStats.of(<VerifyResult>[
    verifyEntry(_entry(direction: ReviewDirection.bull, invalidation: 95, target: 110), <Bar>[
      _bar('2026-01-02', 100, 100, 100, 100),
      _bar('2026-01-05', 100, 111, 100, 110),
    ]),
    verifyEntry(_entry(direction: ReviewDirection.bull, invalidation: 95, target: 110), <Bar>[
      _bar('2026-01-02', 100, 100, 100, 100),
      _bar('2026-01-05', 100, 101, 94, 96),
    ]),
    incomplete,
  ]);
  if (stats.hitRate != 50) {
    bad.add('命中率分母错误: 期望 50，实际 ${stats.hitRate}（hits=${stats.hits}, misses=${stats.misses}, pending=${stats.pending}）');
  }

  // 8. 校准话术档位：>=60 / >=40 / <40 三档必须互不相同且非空。
  String tierOf(int rate) {
    final s = ReviewStats(
      total: 10,
      hits: rate ~/ 10,
      misses: 10 - rate ~/ 10,
      expired: 0,
      pending: 0,
      avgMfe: 0,
      avgMae: 0,
      avgBarsToHit: 0,
    );
    return calibrate(s);
  }

  for (final int r in <int>[60, 40, 39]) {
    if (tierOf(r).isEmpty) bad.add('校准话术在命中率 $r 时为空');
  }
  if (tierOf(60) == tierOf(40)) bad.add('校准话术在 60 与 40 之间没有区分');
  if (tierOf(40) == tierOf(39)) bad.add('校准话术在 40 与 39 之间没有区分');

  return bad;
}

void main() {
  final List<String> bad = reviewRuleViolations();
  if (bad.isEmpty) {
    print('review-rules-check: 全部通过');
    return;
  }
  for (final String b in bad) {
    print('VIOLATION  $b');
  }
  print('review-rules-check: ${bad.length} 条纪律被违反');
  exitCode = 1;
}
