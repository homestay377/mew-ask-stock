/// 买入机会合成：把各路证据合成一张「能不能买、在哪买、错了在哪走」的清单。
///
/// ## 为什么要有这一层
///
/// 缠论买卖点、强势分型、形态突破、蜡烛组合、弱转强——五个模块各自都能出信号，
/// 但单独任何一个都不足以构成买入决策。用户要的是**明确的买入机会**，
/// 不是一个信号列表让他自己拼。
///
/// 这里做的是**共振计数**，不是概率模型：
///
///  - 每类证据命中记 1 分，但同类多命中只记 1 次（避免「5 个看涨蜡烛」刷分）
///  - 分数只映射成三档结论：`可买` / `观察` / `等确认`
///  - **必有一票否决**：情绪退潮 + 结构破位 → 不管几分都降为「等确认」
///
/// ## 输出纪律
///
///  - 每条机会必须有 `trigger`（触发价）、`stop`（失效价）、`target`（第一目标）
///  - 没有 stop 的机会不输出——没有止损位的「机会」是害人的
///  - 现价已经在 trigger 之上超过 3% 的，标 `chase=true`（追高提醒）
library;

import 'candle_patterns.dart';
import 'chan_analysis.dart';
import 'chan_fractal.dart';
import 'chanlun.dart';
import 'chart_patterns.dart';
import 'emotion_cycle.dart';
import 'weak_to_strong.dart';

/// 结论档位。
enum BuyGrade {
  buy('可买'),
  watch('观察'),
  confirm('等确认');

  const BuyGrade(this.label);
  final String label;
}

/// 一条买入机会。
class BuyOpportunity {
  BuyOpportunity({
    required this.grade,
    required this.score,
    required this.title,
    required this.trigger,
    required this.stop,
    required this.target,
    required this.evidence,
    required this.risk,
    required this.position,
    this.chase = false,
    this.phaseBlocked = false,
  });

  final BuyGrade grade;

  /// 共振分（0-100）。只用于同一标的内部排序。
  final int score;

  /// 一句话标题，例如「三买 + 强势底分型 + 双底突破」。
  final String title;

  /// 触发价：站上它才算成立。
  final double trigger;

  /// 失效价：收盘跌破就作废。
  final double stop;

  /// 第一目标。
  final double target;

  /// 证据清单，每条带来源模块与具体数字。
  final List<String> evidence;

  /// 主要风险（一条，直接说最要命的那条）。
  final String risk;

  /// 现价已高于触发价 3% 以上。
  final bool chase;

  /// 被情绪周期否决（降级）。
  final bool phaseBlocked;

  /// 结构位置：这个买点在缠论结构上的方位（如「中枢上方的三买」）。
  final String position;

  Map<String, dynamic> toJson() => {
    'grade': grade.name,
    'grade_label': grade.label,
    'score': score,
    'title': title,
    'trigger': _r(trigger),
    'stop': _r(stop),
    'target': _r(target),
    'rr': _rr(),
    'position': position,
    'chase': chase,
    'phase_blocked': phaseBlocked,
    'evidence': evidence,
    'risk': risk,
  };

  String? _rr() {
    final risk = trigger - stop;
    final reward = target - trigger;
    if (risk <= 0 || reward <= 0) return null;
    return '1:${(reward / risk).toStringAsFixed(2)}';
  }

  static double? _r(double v) => v.isFinite ? double.parse(v.toStringAsFixed(2)) : null;
}

/// 合成结果。
class BuyPlan {
  BuyPlan({required this.opportunities, required this.summary, this.phase});

  final List<BuyOpportunity> opportunities;

  /// 一句话总结：现在该不该动手。
  final String summary;

  final EmotionCycle? phase;

  Map<String, dynamic> toJson() => {
    'summary': summary,
    if (phase != null) 'emotion': phase!.toJson(),
    'opportunities': [for (final o in opportunities) o.toJson()],
  };
}

/// 合成入口。
class BuyPlanner {
  const BuyPlanner._();

  /// 现价高于触发价这个比例以上，算追高。
  static const chaseTol = 0.03;

  static BuyPlan plan({
    required List<Bar> bars,
    required ChanAnalysis analysis,
    required List<Fractal> fractals,
    required List<ChartPattern> patterns,
    required List<CandlePattern> candles,
    WeakToStrong? w2s,
    EmotionCycle? emotion,
  }) {
    if (bars.isEmpty) {
      return BuyPlan(opportunities: const [], summary: '没有 K 线数据，无法给出买入机会');
    }

    final last = bars.last;
    final price = last.c;
    final out = <BuyOpportunity>[];

    // 只保留最近 8 根内的形态/蜡烛，太早的已经没有交易价值
    final n = bars.length;
    final freshPatterns = patterns.where((p) => n - 1 - p.endIdx <= 8).toList();
    final freshCandles = candles.where((c) => n - 1 - c.idx <= 3).toList();
    final freshFractals = fractals.where((f) => n - 1 - f.rightIdx <= 6).toList();

    // 1) 缠论买点
    for (final p in analysis.points.where((p) => p.isBuy).toList().reversed) {
      if (n - 1 - p.idx > 30) continue;
      final op = _fromChanPoint(p, analysis, price, freshPatterns, freshCandles, freshFractals, w2s, emotion);
      if (op != null) out.add(op);
      if (out.length >= 3) break;
    }

    // 2) 没有缠论买点时，看形态突破
    if (out.isEmpty) {
      for (final pat in freshPatterns.reversed) {
        if (pat.bias != PatternBias.bull) continue;
        final op = _fromPattern(pat, price, freshCandles, freshFractals, w2s, emotion);
        if (op != null) out.add(op);
        if (out.length >= 2) break;
      }
    }

    // 3) 还没有，就看弱转强
    if (out.isEmpty && w2s != null && w2s.ok && w2s.grade != '弱') {
      final op = _fromW2s(w2s, price, freshCandles, emotion);
      if (op != null) out.add(op);
    }

    // 4) 还没有，看强势底分型
    if (out.isEmpty) {
      for (final f in freshFractals.reversed) {
        if (f.type != FractalType.bottom || !f.isStrong) continue;
        final op = _fromFractal(f, price, freshCandles, emotion);
        if (op != null) out.add(op);
        break;
      }
    }

    // 去重 + 排序
    final seen = <String>{};
    final uniq = out.where((o) => seen.add(o.title)).toList()..sort((a, b) => b.score - a.score);

    return BuyPlan(opportunities: uniq, summary: _summary(uniq, emotion, price), phase: emotion);
  }

  // ------------------------------------------------------------ 缠论买点

  static BuyOpportunity? _fromChanPoint(
    TradePoint p,
    ChanAnalysis an,
    double price,
    List<ChartPattern> patterns,
    List<CandlePattern> candles,
    List<Fractal> fractals,
    WeakToStrong? w2s,
    EmotionCycle? emotion,
  ) {
    final ev = <String>[];
    final tags = <String>[p.kind];
    var score = 0;

    // 基础分：买点类型
    final base = switch (p.kind) {
      '一买' => 30,
      '二买' => 34,
      '三买' => 36,
      _ => 20,
    };
    score += base;
    ev.add('${p.kind} @${_p(p.price)}（${p.note ?? '结构买点'}）');
    if (!p.confirmed) {
      score -= 10;
      ev.add('该买点尚未确认（回调笔未结束）');
    }

    // 中枢级别加成
    final box = _firstOrNull(an.boxes.where((b) => b.s == p.box.s && b.e == p.box.e));
    if (box != null && box.level.rank >= 2) {
      score += 8;
      ev.add('中枢级别 ${box.level.label}（跨度 ${box.e - box.s} 根），信号质量更高');
    }

    // 背驰配合
    final nearDiv = _firstOrNull(an.divergences.where((d) => !d.isTop && (d.idx - p.idx).abs() <= 5));
    if (nearDiv != null) {
      score += 12;
      ev.add(
        '同时存在底背驰，力度衰减 ${(nearDiv.strength * 100).toStringAsFixed(0)}%（面积 ${nearDiv.areaPrev.toStringAsFixed(1)} → ${nearDiv.areaCur.toStringAsFixed(1)}）',
      );
      tags.add('底背驰');
    }

    // 强势分型配合
    final f = _firstOrNull(
      fractals.where((x) => x.type == FractalType.bottom && x.isStrong && (x.midIdx - p.idx).abs() <= 6),
    );
    if (f != null) {
      score += 14;
      ev.add('强势底分型 ${f.time}（${f.strengthBasis}），失效价 ${_p(f.invalidation)}');
      tags.add('强势底分型');
    }

    // 形态配合
    final pat = _lastOrNull(patterns.where((x) => x.bias == PatternBias.bull));
    if (pat != null) {
      score += 10;
      ev.add('${pat.name}（${pat.state}），颈线 ${_p(pat.neckline)}，量度目标 ${_p(pat.target)}');
      tags.add(pat.name);
    }

    // 蜡烛配合
    final cd = _lastOrNull(candles.where((x) => x.bias == CandleBias.bull));
    if (cd != null) {
      score += 8;
      ev.add('${cd.name}（${cd.strength}）：${cd.basis}');
      tags.add(cd.name);
    }

    // 弱转强配合
    if (w2s != null && w2s.ok) {
      score += w2s.grade == '强' ? 12 : 6;
      ev.add('弱转强 ${w2s.grade}（${w2s.score} 分）：${w2s.evidence.take(2).join('；')}');
      tags.add('弱转强');
    }

    // 触发价与止损
    double trigger;
    double stop;
    double target;
    switch (p.kind) {
      case '一买':
        trigger = p.price * 1.015;
        stop = p.price * 0.985;
        target = box != null ? box.zg : p.price * 1.1;
        break;
      case '二买':
        trigger = p.price * 1.015;
        stop = (p.refPoint?.price ?? p.price) * 0.99;
        target = box != null ? box.zg : p.price * 1.12;
        break;
      case '三买':
        trigger = p.price * 1.01;
        stop = p.box.zg;
        target = p.box.zg + (p.box.zg - p.box.zd) * 1.5;
        break;
      default:
        trigger = p.price * 1.01;
        stop = p.price * 0.98;
        target = p.price * 1.1;
    }
    if (target <= trigger) target = trigger * 1.05;

    // 情绪周期否决
    var blocked = false;
    if (emotion != null) {
      if (emotion.phase == EmotionPhase.ebb) {
        score -= 25;
        blocked = true;
        ev.add('情绪周期：${emotion.phase.label}，${emotion.phase.positionHint} 仓位');
      } else if (emotion.phase == EmotionPhase.ice) {
        score -= 15;
        blocked = true;
        ev.add('情绪周期：${emotion.phase.label}，只做超跌反抽');
      } else if (emotion.canOpenNew) {
        score += 8;
        ev.add('情绪周期：${emotion.phase.label}（${emotion.phase.positionHint} 仓位），允许开新仓');
      }
    }

    score = score.clamp(0, 100);
    final position = _chanPosition(p, box);
    final grade = blocked
        ? BuyGrade.confirm
        : score >= 65
        ? BuyGrade.buy
        : score >= 45
        ? BuyGrade.watch
        : BuyGrade.confirm;

    return BuyOpportunity(
      grade: grade,
      score: score,
      title: tags.join(' + '),
      trigger: trigger,
      stop: stop,
      target: target,
      evidence: ev,
      risk: _risk(p, price, stop),
      position: position,
      chase: price > trigger * (1 + chaseTol),
      phaseBlocked: blocked,
    );
  }

  // ------------------------------------------------------------ 形态

  static BuyOpportunity? _fromPattern(
    ChartPattern pat,
    double price,
    List<CandlePattern> candles,
    List<Fractal> fractals,
    WeakToStrong? w2s,
    EmotionCycle? emotion,
  ) {
    final ev = <String>[];
    final tags = <String>[pat.name];
    var score = pat.state == '已突破' ? 42 : 30;

    ev.add('${pat.name}（${pat.state}）：${pat.basis}');
    ev.add('颈线 ${_p(pat.neckline)}，量度目标 ${_p(pat.target)}');

    final cd = _lastOrNull(candles.where((x) => x.bias == CandleBias.bull));
    if (cd != null) {
      score += 8;
      ev.add('${cd.name}（${cd.strength}）：${cd.basis}');
      tags.add(cd.name);
    }

    final f = fractals.where((x) => x.type == FractalType.bottom && x.isStrong).lastOrNull;
    if (f != null) {
      score += 12;
      ev.add('强势底分型 ${f.time}（${f.strengthBasis}）');
      tags.add('强势底分型');
    }

    if (w2s != null && w2s.ok) {
      score += w2s.grade == '强' ? 12 : 6;
      ev.add('弱转强 ${w2s.grade}（${w2s.score} 分）');
      tags.add('弱转强');
    }

    var blocked = false;
    if (emotion != null) {
      if (emotion.phase == EmotionPhase.ebb) {
        score -= 25;
        blocked = true;
      } else if (emotion.phase == EmotionPhase.ice) {
        score -= 15;
        blocked = true;
      } else if (emotion.canOpenNew) {
        score += 8;
      }
      ev.add('情绪周期：${emotion.phase.label}（${emotion.phase.positionHint} 仓位）');
    }

    score = score.clamp(0, 100);
    final grade = blocked
        ? BuyGrade.confirm
        : score >= 60
        ? BuyGrade.buy
        : score >= 42
        ? BuyGrade.watch
        : BuyGrade.confirm;

    final trigger = pat.neckline;
    final stop = pat.keyLow;
    return BuyOpportunity(
      grade: grade,
      score: score,
      title: tags.join(' + '),
      trigger: trigger,
      stop: stop,
      target: pat.target,
      evidence: ev,
      risk: price < trigger
          ? '尚未突破颈线 ${_p(trigger)}，突破前不动手；跌破 ${_p(stop)} 形态作废'
          : '已突破但需回抽不破 ${_p(trigger)} 才算站稳，跌破 ${_p(stop)} 形态作废',
      position: '形态突破',
      chase: price > trigger * (1 + chaseTol),
    );
  }

  // ------------------------------------------------------------ 弱转强

  static BuyOpportunity? _fromW2s(WeakToStrong w2s, double price, List<CandlePattern> candles, EmotionCycle? emotion) {
    final ev = <String>['弱转强 ${w2s.grade}（${w2s.score} 分）', ...w2s.evidence, '必要条件：${w2s.gatePassed.join('；')}'];
    var score = w2s.score;
    final cd = _lastOrNull(candles.where((x) => x.bias == CandleBias.bull));
    if (cd != null) {
      score += 8;
      ev.add('${cd.name}（${cd.strength}）');
    }

    var blocked = false;
    if (emotion != null) {
      if (emotion.phase == EmotionPhase.ebb || emotion.phase == EmotionPhase.ice) {
        score -= 25;
        blocked = true;
      }
      ev.add('情绪周期：${emotion.phase.label}');
    }

    score = score.clamp(0, 100);
    final grade = blocked
        ? BuyGrade.confirm
        : score >= 60
        ? BuyGrade.buy
        : score >= 40
        ? BuyGrade.watch
        : BuyGrade.confirm;

    return BuyOpportunity(
      grade: grade,
      score: score,
      title: '弱转强${cd == null ? '' : ' + ${cd.name}'}',
      trigger: w2s.entry,
      stop: w2s.stop,
      target: w2s.target,
      evidence: ev,
      risk: '弱转强是短线信号，次日不涨或跌破 ${_p(w2s.stop)} 立刻走，不扛',
      position: w2s.position,
      chase: price > w2s.entry * (1 + chaseTol),
    );
  }

  // ------------------------------------------------------------ 强势分型

  static BuyOpportunity? _fromFractal(Fractal f, double price, List<CandlePattern> candles, EmotionCycle? emotion) {
    final ev = <String>['强势底分型 ${f.time}（${f.strengthBasis}）', '分型低点 ${_p(f.low)}，右K收盘 ${_p(f.rightClose)}'];
    var score = 40;
    final cd = _lastOrNull(candles.where((x) => x.bias == CandleBias.bull));
    if (cd != null) {
      score += 10;
      ev.add('${cd.name}（${cd.strength}）：${cd.basis}');
    }
    if (f.invalidation < price) {
      score += 5;
    }

    var blocked = false;
    if (emotion != null) {
      if (emotion.phase == EmotionPhase.ebb || emotion.phase == EmotionPhase.ice) {
        score -= 25;
        blocked = true;
      }
      ev.add('情绪周期：${emotion.phase.label}');
    }

    score = score.clamp(0, 100);
    final grade = blocked
        ? BuyGrade.confirm
        : score >= 60
        ? BuyGrade.buy
        : score >= 45
        ? BuyGrade.watch
        : BuyGrade.confirm;

    return BuyOpportunity(
      grade: grade,
      score: score,
      title: '强势底分型${cd == null ? '' : ' + ${cd.name}'}',
      trigger: f.rightClose,
      stop: f.low,
      target: f.low + (f.high - f.low) * 3,
      evidence: ev,
      risk: '分型是最小级别信号，跌破 ${_p(f.low)} 即失效；没有后续笔确认时只做小仓试错',
      position: '分型介入',
      chase: price > f.rightClose * (1 + chaseTol),
    );
  }

  // ------------------------------------------------------------ 风险与总结

  /// 买点的结构位置：相对所属中枢的位置 + 买点类型。
  static String _chanPosition(TradePoint p, AnalyzedBox? box) {
    if (box == null) return p.kind;
    final pos = p.price > box.zg
        ? '中枢上方'
        : p.price < box.zd
        ? '中枢下方'
        : '中枢内';
    return '$pos的${p.kind}';
  }

  static String _risk(TradePoint p, double price, double stop) {
    final dist = (price - stop) / (price == 0 ? 1 : price) * 100;
    final parts = <String>['止损位 ${_p(stop)}，距现价 ${dist.toStringAsFixed(2)}%'];
    if (p.kind == '三买') {
      parts.add('三买失败常见于「假突破后跌回中枢」，一旦收盘回到 ZG 以下不再有第二次机会');
    } else if (p.kind == '一买') {
      parts.add('一买是逆势接刀，必须等底背驰确认后分批，不可满仓');
    } else {
      parts.add('二买失败率高于三买，需等回调笔真正结束');
    }
    if (dist > 8) {
      parts.add('止损距离超过 8%，单笔风险偏大，建议减半仓位');
    }
    return parts.join('；');
  }

  static String _summary(List<BuyOpportunity> ops, EmotionCycle? emotion, double price) {
    if (ops.isEmpty) {
      return '当前没有可执行的买入机会（现价 ${_p(price)}）：结构、形态、蜡烛、弱转强均未同时成立';
    }
    final top = ops.first;
    final pos = emotion == null ? '' : '，情绪周期 ${emotion.phase.label}（${emotion.phase.positionHint} 仓位）';
    final action = switch (top.grade) {
      BuyGrade.buy => '可执行',
      BuyGrade.watch => '可小仓试错',
      BuyGrade.confirm => '只观察，等触发',
    };
    return '$action：${top.title}（${top.score} 分，${top.position}），触发 ${_p(top.trigger)}，止损 ${_p(top.stop)}，目标 ${_p(top.target)}$pos';
  }

  static String _p(double v) => v.toStringAsFixed(2);

  static T? _firstOrNull<T>(Iterable<T> it) {
    for (final x in it) {
      return x;
    }
    return null;
  }

  static T? _lastOrNull<T>(Iterable<T> it) {
    T? out;
    for (final x in it) {
      out = x;
    }
    return out;
  }
}
