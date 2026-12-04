/// 摘要渲染：把「公式给的几何」+「分析层的判断」拼成模型能直接读的结论。
///
/// ## 分工
///
///  - 笔、中枢区间、延伸线 → **公式算的**，这里只转述，不改
///  - 级别、演化、背驰、买卖点、走势类型 → **分析层算的**
///  - 蜡烛图、形态、弱转强、买入机会 → **附加层算的**
///
/// ## 写法
///
/// 用户熟悉缠论，所以术语可以直接用，但要给足依据：
///  - 中枢必须带 ZG/ZD/级别/演化
///  - 背驰必须带两段面积和衰减比（能自己复算）
///  - 买卖点必须带中枢引用和失效条件
///
/// 不写的东西：数据质量、缓存状态、取了几根——这些用户不看。
library;

import 'buy_opportunity.dart';
import 'candle_patterns.dart';
import 'weak_to_strong.dart';
import 'chan_fractal.dart';
import 'chan_analysis.dart';
import 'chanlun.dart';
import 'chart_patterns.dart';
import 'data_quality.dart';
import 'stock_fundamental.dart';
import 'stock_source.dart';
import 'volume_divergence.dart';

/// 渲染完整摘要。
///
/// [plan] 为 null 时退化为旧版行为（只输出缠论部分），保证旧调用点不炸。
String renderChanSummary(
  KlineSeries s,
  ChanResult chan,
  ChanAnalysis an, {
  int maxBoxes = 6,
  BuyPlan? plan,
  List<CandlePattern> candles = const [],
  List<ChartPattern> patterns = const [],
  List<Fractal> fractals = const [],
  int maxFractals = 4,
  WeakToStrong? weakToStrong,
  List<VolumeDivergence> volumeDivergence = const [],
}) {
  if (s.bars.isEmpty) return '【${s.name} ${s.symbol}】本次没有取到 K 线。';

  final b = StringBuffer();
  final last = s.last;
  final intraday = s.clock.closed == false;

  // ---------- 头部 ----------
  b.writeln('【${s.name} ${s.symbol} · ${_periodName(s.period)}】');
  b.writeln(
    '${intraday ? '现价' : '收盘'} ${fmtNum(last.c)}'
    '（${_pct(last.c, last.o)}）'
    ' · 高 ${fmtNum(last.h)} 低 ${fmtNum(last.l)}',
  );

  // ---------- 结构总览：一句话 ----------
  b.writeln(
    '结构：${an.structureType} · ${an.position}'
    ' · 笔 ${chan.pens.length} 中枢 ${chan.boxes.length}',
  );

  // ---------- 中枢：带级别和演化 ----------
  if (an.boxes.isNotEmpty) {
    b.writeln('中枢：');
    final shown = an.boxes.length > maxBoxes ? an.boxes.sublist(an.boxes.length - maxBoxes) : an.boxes;
    if (an.boxes.length > maxBoxes) {
      b.writeln('  （只列最近 $maxBoxes 个，共 ${an.boxes.length} 个）');
    }
    for (final ab in shown) {
      final flags = <String>[ab.level.label, if (ab.evolution != BoxEvolution.fresh) ab.evolution.label];
      b.writeln(
        '  ${ab.tag} ${_dateAt(s, ab.s)}~${_dateAt(s, ab.e)} '
        'ZG=${fmtNum(ab.zg)} ZD=${fmtNum(ab.zd)} '
        '高 ${fmtNum(ab.height)} [${flags.join('·')}]',
      );
    }
  }

  // ---------- 背驰：带两段面积，能复算 ----------
  if (an.divergences.isNotEmpty) {
    b.writeln('背驰 ${an.divergences.length} 处：');
    for (final d in an.divergences) {
      b.writeln(
        '  ${d.isTop ? '顶' : '底'}背驰 ${_dateAt(s, d.idx)} @${fmtNum(d.price)} '
        '· ${d.level} · 衰减 ${(d.strength * 100).toStringAsFixed(0)}% '
        '（前段面积 ${fmtNum(d.areaPrev)} → 后段 ${fmtNum(d.areaCur)}）',
      );
      b.writeln(
        '    围绕中枢 ${_dateAt(s, d.box.s)}~${_dateAt(s, d.box.e)} '
        'ZG=${fmtNum(d.box.zg)} ZD=${fmtNum(d.box.zd)}',
      );
    }
  }

  // ---------- 买卖点：带中枢引用和失效条件 ----------
  if (an.points.isNotEmpty) {
    b.writeln('买卖点 ${an.points.length} 个：');
    for (final p in an.points) {
      final ref = p.refPoint == null ? '' : '（基于 ${p.refPoint!.kind} @${_dateAt(s, p.refPoint!.idx)}）';
      b.writeln('  ${p.kind} ${_dateAt(s, p.idx)} @${fmtNum(p.price)}$ref');
      if (p.note != null) b.writeln('    ${p.note}');
      // 失效条件：直接给价位，模型不用自己推
      b.writeln('    失效：${_invalidation(s, p, an)}');
    }
  }

  // ---------- 分型（只列强势的，普通分型不占篇幅）----------
  //
  // B 档：分型只做参考，不参与二买/三买判定。
  // 但强势底分型是「二买候选」的直接观察对象，必须让用户看到——
  // 所以这里只列强势分型，普通分型不出现（缺失即沉默）。
  final strongFractals = fractals.where((f) => f.isStrong).toList();
  if (strongFractals.isNotEmpty) {
    final shown = strongFractals.length > maxFractals
        ? strongFractals.sublist(strongFractals.length - maxFractals)
        : strongFractals;
    b.writeln('强势分型：');
    for (final f in shown) {
      b.writeln(
        '  ${f.type.label} ${f.time} · ${f.strengthBasis}'
        ' · 失效 ${fmtNum(f.invalidation)}',
      );
      if (f.type == FractalType.bottom) {
        b.writeln('    底分型不破 ${fmtNum(f.low)} 且后续回调不出新低 → 二买候选（参考，未参与判定）');
      }
    }
  }

  // ---------- 典型形态 ----------
  if (patterns.isNotEmpty) {
    b.writeln('形态：');
    for (final p in patterns) {
      b.writeln(
        '  ${p.name}（${p.state}）${p.startDate}~${p.endDate} · 颈线 ${fmtNum(p.neckline)}'
        ' · 目标 ${fmtNum(p.target)}',
      );
      b.writeln('    ${p.basis}');
    }
  }

  // ---------- 蜡烛图 ----------
  if (candles.isNotEmpty) {
    b.writeln('K 线组合：');
    for (final c in candles) {
      b.writeln('  ${c.date} ${c.name}（${c.strength}·${c.bias.label}）${c.basis}');
    }
  }

  // ---------- 弱转强（介入时机证据）----------
  if (weakToStrong != null) {
    final w = weakToStrong;
    b.writeln('弱转强：${w.ok ? w.grade : '不成立'} · ${w.position}');
    if (w.ok) {
      b.writeln('  必要条件：${w.gatePassed.join('；')}');
      b.writeln('  触发 ${fmtNum(w.entry)} 止损 ${fmtNum(w.stop)} 目标 ${fmtNum(w.target)}');
    } else {
      b.writeln('  未过：${w.gateFailed.join('；')}');
    }
    if (w.evidence.isNotEmpty) {
      b.writeln('  证据：${w.evidence.take(3).join('；')}');
    }
  }

  // ---------- 买入机会（最终结论）----------
  //
  // 2026-12-03：不再输出「xx 分」。分数不可复算，放在最显眼处会让用户拿它当依据，
  // 又无法核对。取而代之的是**级别 + 失效条件**：止损位离开级别没有意义，
  // 所以每条机会必须写清「失效的是哪一级别的什么结构」。
  if (plan != null) {
    b.writeln('买入机会：${plan.summary}');
    for (final o in plan.opportunities) {
      b.writeln(
        '  【${o.grade.label}】${o.title}（${o.position} · 级别 ${o.level}）'
        ' 触发 ${fmtNum(o.trigger)} 失效 ${fmtNum(o.stop)} 目标 ${fmtNum(o.target)}'
        '${o.chase ? ' ⚠已高于触发价，追高' : ''}',
      );
      b.writeln('    失效条件：${o.invalidation}');
      for (final e in o.evidence) {
        b.writeln('    · $e');
      }
      b.writeln('    风险：${o.risk}');
    }
  }

  // ---------- 工具限制 ----------
  if (chan.unknownFunctions.isNotEmpty) {
    b.writeln('限制：${chan.unknownFunctions.length} 个公式函数未实现，依赖它们的判断不可用');
  }

    // 量价背离：放在最后，作为独立证据段。
  final vdText = renderVolumeDivergence(volumeDivergence);
  if (vdText.isNotEmpty) {
    b.writeln();
    b.writeln(vdText);
  }

return b.toString().trimRight();
}

/// 给买卖点算一个具体的失效价位。
///
/// 不同类别的失效条件不一样：
///  - 一买：跌破这个低点
///  - 二买：跌破一买的低点
///  - 三买：跌回中枢 ZG 以下
String _invalidation(KlineSeries s, TradePoint p, ChanAnalysis an) {
  switch (p.kind) {
    case '一买':
      return '跌破 ${fmtNum(p.price)} 则底背驰失效';
    case '二买':
      final ref = p.refPoint;
      return ref == null ? '跌破 ${fmtNum(p.price)}' : '跌破一买低点 ${fmtNum(ref.price)} 则二买不成立';
    case '三买':
      return '跌回 ZG=${fmtNum(p.box.zg)} 以下则三买失效';
    case '一卖':
      return '突破 ${fmtNum(p.price)} 则顶背驰失效';
    case '二卖':
      final ref = p.refPoint;
      return ref == null ? '突破 ${fmtNum(p.price)}' : '突破一卖高点 ${fmtNum(ref.price)} 则二卖不成立';
    case '三卖':
      return '回到 ZD=${fmtNum(p.box.zd)} 以上则三卖失效';
    default:
      return '—';
  }
}

String _pct(double now, double base) {
  if (base == 0 || !base.isFinite) return '—';
  final v = (now - base) / base * 100;
  return '${v >= 0 ? '+' : ''}${v.toStringAsFixed(2)}%';
}

String _dateAt(KlineSeries s, int i) {
  if (i < 0 || i >= s.bars.length) return '?';
  return barDateOf(s.bars[i].t) ?? s.bars[i].t;
}

String _periodName(String p) => switch (p) {
  'day' => '日线',
  'week' => '周线',
  'month' => '月线',
  'm60' => '60分',
  'm30' => '30分',
  'm15' => '15分',
  'm5' => '5分',
  _ => p,
};
