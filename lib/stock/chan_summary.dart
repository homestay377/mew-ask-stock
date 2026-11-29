/// 摘要渲染：把「公式给的几何」+「分析层的判断」拼成模型能直接读的结论。
///
/// ## 分工
///
///  - 笔、中枢区间、延伸线 → **公式算的**，这里只转述，不改
///  - 级别、演化、背驰、买卖点、走势类型 → **分析层算的**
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

import 'chan_analysis.dart';
import 'chanlun.dart';
import 'data_quality.dart';
import 'numbers.dart';
import 'stock_fundamental.dart';
import 'stock_source.dart';

/// 渲染完整摘要。
String renderChanSummary(
  KlineSeries s,
  ChanResult chan,
  ChanAnalysis an, {
  int maxBoxes = 6,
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
      final flags = <String>[
        ab.level.label,
        if (ab.evolution != BoxEvolution.fresh) ab.evolution.label,
      ];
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
      b.writeln('    围绕中枢 ${_dateAt(s, d.box.s)}~${_dateAt(s, d.box.e)} '
          'ZG=${fmtNum(d.box.zg)} ZD=${fmtNum(d.box.zd)}');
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

  // ---------- 工具限制 ----------
  if (chan.unknownFunctions.isNotEmpty) {
    b.writeln('限制：${chan.unknownFunctions.length} 个公式函数未实现，依赖它们的判断不可用');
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
