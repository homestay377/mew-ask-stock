// ignore_for_file: avoid_print, avoid_relative_lib_imports
/// 截断回放一致性：同一根 K 线，不该因为"后面还有没有数据"而改变结论。
///
/// 这是未来数据泄漏的唯一硬判据，也是 `docs/chanlun-limits.md` 里写了几段散文
/// 却一直没人跑的东西。规则很简单：对 T ∈ {300, 400, 500, 600}，
/// `analyze(bars[0..T])` 与 `analyze(bars 全量)` 在 idx < T 范围内的买卖点
/// 必须 `type` / `label` 一致。不一致就是泄漏，不是"误差"。
///
/// 已知例外：中枢右边界 `e` 会随后续 K 线调整（见 chanlun-limits 第 8 节），
/// 所以这里只比信号，不比中枢边界 —— 但信号本身不允许漂移。
///
/// 用法：`dart tool/truncation_replay_check.dart [golden.json] [formula.txt]`
library;

import 'dart:convert';
import 'dart:io';

import '../lib/stock/chanlun.dart';

const List<int> _cuts = <int>[300, 400, 500, 600];

/// 返回泄漏清单；空列表表示一致。
List<String> truncationLeaks(List<Bar> bars, String formula) {
  final List<String> bad = <String>[];
  final List<ChanSignal> full = Chanlun.analyze(bars, formula).signals;

  for (final int cut in _cuts) {
    if (cut >= bars.length) continue;
    final List<ChanSignal> partial = Chanlun.analyze(bars.sublist(0, cut), formula).signals;
    final Map<int, ChanSignal> partialByIdx = <int, ChanSignal>{
      for (final ChanSignal s in partial)
        if (s.idx < cut) s.idx: s,
    };
    for (final ChanSignal s in full) {
      if (s.idx >= cut) continue;
      final ChanSignal? p = partialByIdx[s.idx];
      if (p == null) {
        bad.add('T=$cut idx=${s.idx}：全量有 ${s.type}/${s.label}，截断后消失（依赖了未来的 K 线）');
        continue;
      }
      if (p.type != s.type || p.label != s.label) {
        bad.add('T=$cut idx=${s.idx}：截断为 ${p.type}/${p.label}，全量为 ${s.type}/${s.label}');
      }
    }
    for (final ChanSignal p in partialByIdx.values) {
      if (!full.any((ChanSignal s) => s.idx == p.idx)) {
        bad.add('T=$cut idx=${p.idx}：截断有 ${p.type}/${p.label}，全量没有');
      }
    }
  }
  return bad;
}

void main(List<String> args) {
  final String goldenPath = args.isNotEmpty ? args[0] : 'test/fixtures/chan/golden_300274.json';
  final String formulaPath = args.length > 1 ? args[1] : 'test/fixtures/chan/chan_formula.txt';

  final File goldenFile = File(goldenPath);
  final File formulaFile = File(formulaPath);
  if (!goldenFile.existsSync() || !formulaFile.existsSync()) {
    print('truncation-replay-check: 缺少输入 $goldenPath 或 $formulaPath');
    exitCode = 2;
    return;
  }

  final Map<String, dynamic> golden = jsonDecode(goldenFile.readAsStringSync()) as Map<String, dynamic>;
  final List<Bar> bars = <Bar>[
    for (final dynamic b in golden['bars'] as List)
      Bar(
        ((b as Map<String, dynamic>)['o'] as num).toDouble(),
        (b['h'] as num).toDouble(),
        (b['l'] as num).toDouble(),
        (b['c'] as num).toDouble(),
        v: (b['v'] as num?)?.toDouble() ?? 0.0,
        t: b['dt'] as String? ?? '',
      ),
  ];

  final List<String> leaks = truncationLeaks(bars, formulaFile.readAsStringSync());
  if (leaks.isEmpty) {
    print('truncation-replay-check: ${bars.length} 根 K 线，截断 ${_cuts.join("/")} 处信号一致');
    return;
  }
  for (final String l in leaks.take(20)) {
    print('LEAK  $l');
  }
  print('truncation-replay-check: ${leaks.length} 处信号随窗口变化');
  exitCode = 1;
}
