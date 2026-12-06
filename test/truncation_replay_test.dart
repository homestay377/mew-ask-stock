import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chanlun.dart';

import '../tool/truncation_replay_check.dart';

/// 未来数据泄漏门禁：截断回放后，同一 idx 的买卖点必须完全一致。
///
/// 判据与实现在 `tool/truncation_replay_check.dart`，本地可用
/// `dart tool/truncation_replay_check.dart` 单独跑并看到明细。
void main() {
  test('截断回放不改变历史信号', () {
    final Map<String, dynamic> golden =
        jsonDecode(File('test/fixtures/chan/golden_300274.json').readAsStringSync()) as Map<String, dynamic>;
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
    final String formula = File('test/fixtures/chan/chan_formula.txt').readAsStringSync();

    final List<String> leaks = truncationLeaks(bars, formula);
    expect(leaks, isEmpty, reason: leaks.join('\n'));
  });
}
