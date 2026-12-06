/// 缠论重计算的**后台执行器**。
///
/// ## 为什么要有这个文件
///
/// `Chanlun.analyze`（画笔 + 中枢）和 `ChanAnalyzer.analyze`（背驰 + 三类买卖点）
/// 都是纯 CPU 计算，600 多根日线在低端机上要跑几百毫秒。它们此前全部在
/// **主 isolate** 同步执行：面板切股、AI 工具调用、回测滚动窗口，任何一个触发
/// 都会把 UI 卡住——表现是「点一下，界面停半秒」。
///
/// 这里把它们挪进后台 isolate：主线程只负责 await，帧不会掉。
///
/// ## 纪律
///  - **只搬家，不改算法**：跨 isolate 执行的是同一个 `Chanlun.analyze` /
///    `ChanAnalyzer.analyze`，参数原样透传，结果逐位相同。
///  - **不留共享状态**：isolate 是独立堆，缓存仍然留在主 isolate（见 `chan_cache.dart`），
///    所以「面板画的」和「模型说的」还是同一份结果。
///  - 平台：项目只出 Android / iOS（无 web 目标），`Isolate.run` 可用。
library;

import 'dart:isolate';

import 'chan_analysis.dart';
import 'chanlun.dart';

/// 一次完整分析的两段产物：公式结构 + 三类买卖点。
///
/// 两者分开返回会给主 isolate 造成**两次**搬运（bars 进、chan 出、chan 再进），
/// 所以命中「都要算」的场景时用 [ChanRunner.bundle] 一次算完。
class ChanBundle {
  const ChanBundle(this.chan, this.analysis);

  /// 公式结构（笔、中枢、信号）。
  final ChanResult chan;

  /// 三类买卖点与走势类型。
  final ChanAnalysis analysis;
}

/// 把缠论计算放到后台 isolate 执行。
class ChanRunner {
  const ChanRunner._();

  /// 只跑公式层（画笔 / 中枢 / 信号）。
  ///
  /// 给「只需要结构、不需要买卖点」的调用方用（例如缓存未命中时先补结构）。
  static Future<ChanResult> chan(
    List<Bar> bars,
    String formula, {
    int load = 0,
    int viewStart = 0,
    String? symbol,
    String? name,
  }) {
    return Isolate.run(
      () => Chanlun.analyze(bars, formula, load: load, viewStart: viewStart, symbol: symbol, name: name),
    );
  }

  /// 只跑买卖点层（结构已在手上时用，避免重算公式）。
  static Future<ChanAnalysis> analysis({required List<Bar> bars, required ChanResult chan}) {
    return Isolate.run(() => ChanAnalyzer.analyze(bars: bars, chan: chan));
  }

  /// 公式 + 买卖点一次算完，只跨一次 isolate 边界。
  static Future<ChanBundle> bundle(
    List<Bar> bars,
    String formula, {
    int load = 0,
    int viewStart = 0,
    String? symbol,
    String? name,
  }) {
    return Isolate.run(() {
      final chan = Chanlun.analyze(bars, formula, load: load, viewStart: viewStart, symbol: symbol, name: name);
      return ChanBundle(chan, ChanAnalyzer.analyze(bars: bars, chan: chan));
    });
  }
}
