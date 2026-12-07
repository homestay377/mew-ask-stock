/// 报告卡片的渲染：把 [ReportCard] 的槽位画成能一眼扫完的格子。
///
/// ## 为什么不是「把长文分块」
///
/// 之前的结构化只做到「按标题把长文切成四段」，段内仍是 Markdown——
/// 用户读到的还是一大段话。这里换掉层级：**数字进格子，句子退到最后一格**。
///
/// 版面从上到下变成三段固定结构：
///
///   ┌──────────────────────────────┐
///   │ 标头：代码 / 名称 / 现价 / 涨跌 / 截至日 │
///   ├───────────────┬──────────────┤
///   │ 结构（走势类型、位置、中枢、背驰、买卖点） │
///   ├───────────────┴──────────────┤
///   │ 关键价位（压力↑ / 支撑↓，带依据）        │
///   │ 操作建议（档位 / 触发 / 止损 / 失效）     │
///   ├──────────────────────────────┤
///   │ 六层矩阵（缺的层不出现）                  │
///   │ 消息三栏（支持 / 反对 / 待验）            │
///   ├──────────────────────────────┤
///   │ 一句话结论 + 至多三条补充                │
///   └──────────────────────────────┘
///
/// ## 配色纪律
///
/// 红涨绿跌是**行情语义**，只用在标头的涨跌幅上。
/// 其余槽位用中性色或形状色里非涨跌的那几支（压力橙、支撑蓝、止损紫、目标青），
/// 免得「失效条件」看起来像「跌了」。
library;

import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../../stock/report_card.dart';

/// 形状色（与图表同一套实盘配色）。
const _cResist = Color(0xFFE8A33D);
const _cSupport = Color(0xFF4A8FE7);
const _cStop = Color(0xFFB065D4);
const _cTarget = Color(0xFF2AB7A9);
const _cUp = Color(0xFFE5484D);
const _cDown = Color(0xFF30A46C);
const _cMuted = Color(0xFF8A8F98);

/// 卡片渲染。
class ReportCardView extends StatelessWidget {
  const ReportCardView({super.key, required this.card, this.fontScale = 1.0, this.onOpenRaw});

  final ReportCard card;
  final double fontScale;

  /// 「查看原始数据」回调；为 null 时不显示入口。
  final VoidCallback? onOpenRaw;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = fontScale;
    return Container(
      padding: EdgeInsets.fromLTRB(10 * s, 9 * s, 10 * s, 10 * s),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12 * s),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(scheme, s),
          if (card.structure != null) ...[
            SizedBox(height: 8 * s),
            _structure(card.structure!, scheme, s),
          ],
          if (card.levels != null && !card.levels!.isEmpty) ...[
            SizedBox(height: 8 * s),
            _levels(card.levels!, scheme, s),
          ],
          if (card.plan != null && !card.plan!.isEmpty) ...[
            SizedBox(height: 8 * s),
            _plan(card.plan!, scheme, s),
          ],
          if (card.layers.isNotEmpty) ...[
            SizedBox(height: 8 * s),
            _layers(scheme, s),
          ],
          if (card.news != null) ...[
            SizedBox(height: 8 * s),
            _news(card.news!, scheme, s),
          ],
          // 模型可写部分放在最后：结论是「读完格子之后的一句话」，
          // 放最上面会让用户先读结论再找依据，和扫读顺序相反。
          if (card.hasModelText) ...[
            SizedBox(height: 9 * s),
            Container(height: 0.5, color: scheme.outlineVariant.withValues(alpha: 0.6)),
            SizedBox(height: 8 * s),
            _conclusion(scheme, s),
          ],
          if (onOpenRaw != null) ...[
            SizedBox(height: 6 * s),
            Align(
              alignment: Alignment.centerRight,
              child: InkWell(
                onTap: onOpenRaw,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 2 * s, vertical: 3 * s),
                  child: Text(
                    '原始数据',
                    style: TextStyle(fontSize: 10 * s, color: scheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ 标头

  Widget _header(ColorScheme scheme, double s) {
    final up = (card.changePct ?? 0) >= 0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (card.name != null)
                    Flexible(
                      child: Text(
                        card.name!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5 * s, fontWeight: FontWeight.w700, color: scheme.onSurface),
                      ),
                    ),
                  if (card.name != null && card.symbol != null) SizedBox(width: 5 * s),
                  if (card.symbol != null)
                    Text(
                      card.symbol!,
                      style: TextStyle(fontSize: 11 * s, color: scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  if (card.period != null) ...[
                    SizedBox(width: 5 * s),
                    _pill(card.period!, scheme, s),
                  ],
                ],
              ),
              if (card.asOf != null || card.source != null)
                Padding(
                  padding: EdgeInsets.only(top: 2 * s),
                  child: Text(
                    [
                      if (card.asOf != null) '截至 ${card.asOf}',
                      if (card.source != null) card.source!,
                    ].join(' · '),
                    style: TextStyle(fontSize: 9.5 * s, color: scheme.onSurfaceVariant),
                  ),
                ),
            ],
          ),
        ),
        if (card.price != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                card.price!.toStringAsFixed(2),
                style: TextStyle(
                  fontSize: 17 * s,
                  fontWeight: FontWeight.w700,
                  color: card.changePct == null ? scheme.onSurface : (up ? _cUp : _cDown),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (card.changePct != null)
                Text(
                  '${up ? '+' : ''}${card.changePct!.toStringAsFixed(2)}%',
                  style: TextStyle(fontSize: 10.5 * s, color: up ? _cUp : _cDown, fontWeight: FontWeight.w600),
                ),
            ],
          ),
      ],
    );
  }

  Widget _pill(String text, ColorScheme scheme, double s) => Container(
    padding: EdgeInsets.symmetric(horizontal: 4 * s, vertical: 0.5 * s),
    decoration: BoxDecoration(
      color: scheme.secondaryContainer.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(3 * s),
    ),
    child: Text(text, style: TextStyle(fontSize: 9 * s, color: scheme.onSecondaryContainer, fontWeight: FontWeight.w600)),
  );

  // ------------------------------------------------------------------ 结构

  Widget _structure(StructureSlot st, ColorScheme scheme, double s) {
    final rows = <(String, String, Color?)>[
      if (st.structureType != null || st.position != null)
        (
          '走势',
          [if (st.structureType != null) st.structureType!, if (st.position != null) '现价在${st.position!}'].join(' · '),
          null,
        ),
      if (st.box != null) ('中枢', st.box!, null),
      if (st.divergence != null) ('背驰', st.divergence!, _cResist),
      if (st.point != null) ('买卖点', st.point!, null),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return _block(
      '结构',
      scheme,
      s,
      [
        for (final r in rows)
          _kv(r.$1, r.$2, scheme, s, valueColor: r.$3),
      ],
    );
  }

  // ------------------------------------------------------------------ 价位

  Widget _levels(LevelsSlot lv, ColorScheme scheme, double s) {
    return _block('关键价位', scheme, s, [
      if (lv.resistances.isNotEmpty)
        _levelRow('压力', lv.resistances, _cResist, scheme, s),
      if (lv.supports.isNotEmpty) _levelRow('支撑', lv.supports, _cSupport, scheme, s),
    ]);
  }

  Widget _levelRow(String label, List<LevelItemSlot> items, Color color, ColorScheme scheme, double s) {
    return Padding(
      padding: EdgeInsets.only(bottom: 3 * s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 26 * s,
            child: Text(label, style: TextStyle(fontSize: 9.5 * s, color: color, fontWeight: FontWeight.w600)),
          ),
          Expanded(
            child: Wrap(
              spacing: 8 * s,
              runSpacing: 2 * s,
              children: [
                for (final it in items)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        it.price!.toStringAsFixed(2),
                        style: TextStyle(
                          fontSize: 11.5 * s,
                          fontWeight: it.strong ? FontWeight.w700 : FontWeight.w500,
                          color: scheme.onSurface,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (it.strong)
                        Padding(
                          padding: EdgeInsets.only(left: 2 * s),
                          child: Icon(Icons.circle, size: 4 * s, color: color),
                        ),
                      if (it.basis != null)
                        Padding(
                          padding: EdgeInsets.only(left: 3 * s),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: 150 * s),
                            child: Text(
                              it.basis!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 9 * s, color: scheme.onSurfaceVariant),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ 计划

  Widget _plan(PlanSlot p, ColorScheme scheme, double s) {
    final rows = <Widget>[];
    if (p.summary != null) {
      rows.add(
        Text(p.summary!, style: TextStyle(fontSize: 11.5 * s, color: scheme.onSurface, height: 1.35)),
      );
    }
    if (p.title != null) {
      rows.add(
        Padding(
          padding: EdgeInsets.only(top: 4 * s),
          child: Row(
            children: [
              if (p.grade != null) ...[_gradeChip(p.grade!, scheme, s), SizedBox(width: 5 * s)],
              Expanded(
                child: Text(p.title!, style: TextStyle(fontSize: 11 * s, color: scheme.onSurfaceVariant)),
              ),
            ],
          ),
        ),
      );
    }
    final nums = <Widget>[
      if (p.trigger != null) _num('触发', p.trigger!, _cSupport, scheme, s),
      if (p.stop != null) _num('失效', p.stop!, _cStop, scheme, s),
      if (p.target != null) _num('目标', p.target!, _cTarget, scheme, s),
    ];
    if (nums.isNotEmpty) {
      rows.add(
        Padding(
          padding: EdgeInsets.only(top: 5 * s),
          child: Wrap(spacing: 12 * s, runSpacing: 3 * s, children: nums),
        ),
      );
    }
    if (p.level != null || p.invalidation != null) {
      rows.add(
        Padding(
          padding: EdgeInsets.only(top: 4 * s),
          child: Text(
            [
              if (p.level != null) '级别 ${p.level}',
              if (p.invalidation != null) p.invalidation!,
            ].join(' · '),
            style: TextStyle(fontSize: 9.5 * s, color: scheme.onSurfaceVariant, height: 1.3),
          ),
        ),
      );
    }
    if (p.chase) {
      rows.add(
        Padding(
          padding: EdgeInsets.only(top: 4 * s),
          child: Row(
            children: [
              Icon(Icons.trending_up_rounded, size: 10 * s, color: _cUp),
              SizedBox(width: 3 * s),
              Text(
                '现价已高于触发价，别追，等回踩',
                style: TextStyle(fontSize: 9.5 * s, color: _cUp, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      );
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return _block('操作建议', scheme, s, rows);
  }

  Widget _gradeChip(String grade, ColorScheme scheme, double s) {
    final color = switch (grade) {
      '可买' => _cUp,
      '观察' => _cResist,
      _ => _cMuted,
    };
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 4 * s, vertical: 1 * s),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(3 * s),
      ),
      child: Text(grade, style: TextStyle(fontSize: 9.5 * s, color: color, fontWeight: FontWeight.w700)),
    );
  }

  Widget _num(String label, double v, Color color, ColorScheme scheme, double s) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(label, style: TextStyle(fontSize: 9 * s, color: color, fontWeight: FontWeight.w600)),
      SizedBox(width: 3 * s),
      Text(
        v.toStringAsFixed(2),
        style: TextStyle(
          fontSize: 12 * s,
          color: scheme.onSurface,
          fontWeight: FontWeight.w700,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    ],
  );

  // ------------------------------------------------------------------ 六层

  Widget _layers(ColorScheme scheme, double s) {
    return _block('六层', scheme, s, [
      for (final l in card.layers)
        Padding(
          padding: EdgeInsets.only(bottom: 3 * s),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 30 * s,
                child: Text(
                  l.label,
                  style: TextStyle(fontSize: 9.5 * s, color: scheme.primary, fontWeight: FontWeight.w600),
                ),
              ),
              Expanded(
                child: Text(
                  l.facts.join('；'),
                  style: TextStyle(fontSize: 10.5 * s, color: scheme.onSurface, height: 1.35),
                ),
              ),
            ],
          ),
        ),
    ]);
  }

  // ------------------------------------------------------------------ 消息

  Widget _news(NewsSlot n, ColorScheme scheme, double s) {
    Widget group(String label, List<String> items, Color color) {
      if (items.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(bottom: 3 * s),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 26 * s,
              child: Text(label, style: TextStyle(fontSize: 9.5 * s, color: color, fontWeight: FontWeight.w600)),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final t in items)
                    Padding(
                      padding: EdgeInsets.only(bottom: 1 * s),
                      child: Text(
                        '· $t',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10 * s, color: scheme.onSurface, height: 1.3),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return _block('消息面', scheme, s, [
      if (n.verdict != null)
        Padding(
          padding: EdgeInsets.only(bottom: 3 * s),
          child: Text(
            '发酵 ${n.verdict}${n.direction == null ? '' : '（${n.direction}）'}',
            style: TextStyle(fontSize: 10 * s, color: scheme.onSurfaceVariant),
          ),
        ),
      group('支持', n.support, _cUp),
      group('反对', n.against, _cDown),
      group('待验', n.pending, _cMuted),
    ]);
  }

  // ------------------------------------------------------------------ 结论

  Widget _conclusion(ColorScheme scheme, double s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (card.verdict != null)
          Text(
            card.verdict!,
            style: TextStyle(fontSize: 12.5 * s, color: scheme.onSurface, fontWeight: FontWeight.w600, height: 1.35),
          ),
        for (final note in card.notes)
          Padding(
            padding: EdgeInsets.only(top: 3 * s),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: 5 * s, right: 4 * s),
                  child: Icon(Icons.remove_rounded, size: 8 * s, color: scheme.onSurfaceVariant),
                ),
                Expanded(
                  child: Text(
                    note,
                    style: TextStyle(fontSize: 10.5 * s, color: scheme.onSurfaceVariant, height: 1.35),
                  ),
                ),
              ],
            ),
          ),
        // 模型试图改写数据被拒时的提示：中性灰，不报警——数据仍然是对的。
        if (card.notesRejected)
          Padding(
            padding: EdgeInsets.only(top: 4 * s),
            child: Text(
              '模型改动了数据字段，本卡沿用工具原始数据',
              style: TextStyle(fontSize: 9 * s, color: scheme.onSurfaceVariant, fontStyle: FontStyle.italic),
            ),
          ),
      ],
    );
  }

  // ------------------------------------------------------------------ 通用

  /// 一个带标题的块：小标题 + 内容，不画边框（外层已有一层）。
  Widget _block(String title, ColorScheme scheme, double s, List<Widget> children) {
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(bottom: 3 * s),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 9 * s,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant,
              letterSpacing: 0.4 * s,
            ),
          ),
        ),
        ...children,
      ],
    );
  }

  Widget _kv(String k, String v, ColorScheme scheme, double s, {Color? valueColor}) => Padding(
    padding: EdgeInsets.only(bottom: 2.5 * s),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 32 * s,
          child: Text(k, style: TextStyle(fontSize: 9.5 * s, color: scheme.onSurfaceVariant)),
        ),
        Expanded(
          child: Text(
            v,
            style: TextStyle(fontSize: 10.5 * s, color: valueColor ?? scheme.onSurface, height: 1.35),
          ),
        ),
      ],
    ),
  );
}
