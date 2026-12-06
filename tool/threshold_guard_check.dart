// ignore_for_file: avoid_print
/// 阈值契约：缠论与复盘用到的口径常量，改了必须是有意识的改动。
///
/// 这些数字不是"配置"，是结论的前提：改一个，历史判断的可复算性就断了。
/// 散文写「别乱改」没人拦得住，所以在这里钉死具体值 —— 想改就改这里，
/// 改的同时必须重新跑 golden 并更新本文件，逼出一次明确的决定。
///
/// 用法：`dart tool/threshold_guard_check.dart`
library;

import 'dart:io';

import 'package:mewhub/stock/backtest.dart';
import 'package:mewhub/stock/chan_analysis.dart';
import 'package:mewhub/stock/key_level_rejection.dart';
import 'package:mewhub/stock/ma_analysis.dart';
import 'package:mewhub/stock/review_verify.dart';

/// 返回所有被改动的口径；空列表表示全部符合。
List<String> thresholdViolations() {
  final List<String> bad = <String>[];
  void eq(String name, Object actual, Object want) {
    if (actual != want) bad.add('$name = $actual，契约为 $want');
  }

  // 缠论背驰与贴近判定
  eq('ChanAnalyzer.divRatio', ChanAnalyzer.divRatio, 0.85);
  eq('ChanAnalyzer.epsArea', ChanAnalyzer.epsArea, 1e-6);
  eq('ChanAnalyzer.nearRatio', ChanAnalyzer.nearRatio, 1.5);

  // 中枢级别分档：9 段成段、21 段、60 段
  eq('BoxLevel.fromSpan(8)', BoxLevel.fromSpan(8), BoxLevel.bi);
  eq('BoxLevel.fromSpan(9)', BoxLevel.fromSpan(9), BoxLevel.segment);
  eq('BoxLevel.fromSpan(20)', BoxLevel.fromSpan(20), BoxLevel.segment);
  eq('BoxLevel.fromSpan(21)', BoxLevel.fromSpan(21), BoxLevel.daily);
  eq('BoxLevel.fromSpan(59)', BoxLevel.fromSpan(59), BoxLevel.daily);
  eq('BoxLevel.fromSpan(60)', BoxLevel.fromSpan(60), BoxLevel.higher);

  // 回测口径
  eq('Backtester.minSamples', Backtester.minSamples, 30);
  eq('Backtester.stopBuffer', Backtester.stopBuffer, 0.01);
  eq('Backtester.targetR', Backtester.targetR, 2.0);
  eq('Backtester.confirmBars', Backtester.confirmBars, 3);

  // 关键位拒绝
  eq('KeyLevelRejection.minShadowRatio', KeyLevelRejection.minShadowRatio, 0.45);
  eq('KeyLevelRejection.levelTolerance', KeyLevelRejection.levelTolerance, 0.25);

  // 均线聚簇
  eq('MaAnalyzer.clusterTolerance', MaAnalyzer.clusterTolerance, 2.0);

  // 复盘判定死区与取数窗口
  eq('kFlatPct', kFlatPct, 1.0);

  // 取数窗口：stock_source 依赖 http/flutter，本地与纯 Dart 门禁都加载不了，
  // 因此按源码文本校验；改了这里就该有人问一句为什么。
  final File source = File('lib/stock/stock_source.dart');
  if (!source.existsSync()) {
    bad.add('找不到 lib/stock/stock_source.dart，无法校验 chanBarCount');
  } else if (!source.readAsStringSync().contains('const int chanBarCount = 640;')) {
    bad.add('chanBarCount 不再是 640：面板、analyze_chan、图表取数共用这一份缓存口径');
  }

  return bad;
}

void main() {
  final List<String> bad = thresholdViolations();
  if (bad.isEmpty) {
    print('threshold-guard-check: 全部符合契约');
    return;
  }
  for (final String b in bad) {
    print('VIOLATION  $b');
  }
  print('threshold-guard-check: ${bad.length} 项口径被改动');
  exitCode = 1;
}
