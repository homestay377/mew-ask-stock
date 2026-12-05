/// 结构化报告的分块渲染。
///
/// 只在**回复已经完成**、且 [parseStructuredReport] 认出三段以上时才用。
/// 流式过程中仍走原来的逐字显示——否则每来一个字都要重新切分一次四段，
/// 既慢又会让标题在渲染中途跳变。
library;

import 'package:flutter/material.dart';

import 'structured_report.dart';
import '../widgets/markdown_view.dart';

/// 四段报告的卡片式渲染。
///
/// 视觉上刻意保持克制：只有左侧一条细色条和一行小标题，
/// 不画卡片边框、不加背景色——用户的偏好是「只要结论，不要满屏提示」。
class StructuredReportView extends StatelessWidget {
  const StructuredReportView({
    super.key,
    required this.sections,
    this.latex = true,
    this.codeWrap = false,
    this.lineNumbers = false,
    this.fontScale = 1.0,
    this.fontFamily,
  });

  final List<ReportSection> sections;
  final bool latex;
  final bool codeWrap;
  final bool lineNumbers;
  final double fontScale;
  final String? fontFamily;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final gaps = checkReportGaps(sections);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < sections.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          _SectionBlock(
            section: sections[i],
            scheme: scheme,
            latex: latex,
            codeWrap: codeWrap,
            lineNumbers: lineNumbers,
            fontScale: fontScale,
            fontFamily: fontFamily,
          ),
        ],
        // 完整性提示：只如实说缺什么，不替模型补内容。
        if (!gaps.isEmpty) ...[
          const SizedBox(height: 8),
          _GapHint(text: gaps.hint, scheme: scheme, fontScale: fontScale),
        ],
      ],
    );
  }
}

/// 报告缺块的提示行。
///
/// 用中性灰而不是警告色：这不是错误，是「这份分析没做完」的说明。
/// 用红色会让用户以为数据出问题了。
class _GapHint extends StatelessWidget {
  const _GapHint({required this.text, required this.scheme, required this.fontScale});

  final String text;
  final ColorScheme scheme;
  final double fontScale;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(Icons.info_outline_rounded, size: 11 * fontScale, color: scheme.onSurfaceVariant),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 10.5 * fontScale, color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

class _SectionBlock extends StatelessWidget {
  const _SectionBlock({
    required this.section,
    required this.scheme,
    required this.latex,
    required this.codeWrap,
    required this.lineNumbers,
    required this.fontScale,
    required this.fontFamily,
  });

  final ReportSection section;
  final ColorScheme scheme;
  final bool latex;
  final bool codeWrap;
  final bool lineNumbers;
  final double fontScale;
  final String? fontFamily;

  /// 每段一个固定的语义色。只用在这里，不扩散到别处——
  /// 行情涨跌的红绿语义不能被它污染，所以这里刻意**不用**红绿。
  Color get _accent => switch (section.kind) {
    ReportSectionKind.conclusion => scheme.primary,
    ReportSectionKind.evidence => const Color(0xFF4A7FD4),
    ReportSectionKind.levels => const Color(0xFFB07A22),
    ReportSectionKind.risks => const Color(0xFF8A6FA8),
    ReportSectionKind.other => scheme.onSurfaceVariant,
  };

  @override
  Widget build(BuildContext context) {
    // 认不出的分节不显示空标题
    final hasTitle = section.title.trim().isNotEmpty;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 左侧细色条：标明这是独立一段，但不用卡片框起来
        Container(
          width: 2,
          margin: EdgeInsets.only(top: hasTitle ? 3 : 2, bottom: 2),
          decoration: BoxDecoration(color: _accent.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(1)),
          constraints: const BoxConstraints(minHeight: 14),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (hasTitle)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    section.title,
                    style: TextStyle(
                      fontSize: 11.5 * fontScale,
                      fontWeight: FontWeight.w700,
                      color: _accent,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
              // 有子项就逐项渲染：四个子项回答的是四个不同的问题，
              // 混成一段会让用户以为「只有止损位才需要重新想」。
              // 没有子项（模型没按格式写）就按原正文渲染，不硬猜。
              if (section.hasItems)
                for (final item in section.items)
                  _RiskRow(item: item, scheme: scheme, fontScale: fontScale, latex: latex)
              else
                MarkdownView(data: section.body, latex: latex, fontScale: fontScale),
            ],
          ),
        ),
      ],
    );
  }
}

/// 「条件与风险」里的一个子项。
///
/// 用极小的左侧标记区分四类，不再画一条色条——
/// 外层段已经有一条了，内层再来一条会显得很吵。
class _RiskRow extends StatelessWidget {
  const _RiskRow({required this.item, required this.scheme, required this.fontScale, required this.latex});

  final RiskItem item;
  final ColorScheme scheme;
  final double fontScale;
  final bool latex;

  /// 四类子项各自的标记色。刻意不用红绿——红绿是行情涨跌的语义，
  /// 用在这里会让「失效条件」看起来像「跌了」。
  Color get _mark => switch (item.kind) {
    RiskSubKind.setup => const Color(0xFF4A7FD4),
    RiskSubKind.invalidate => const Color(0xFFB07A22),
    RiskSubKind.delete => const Color(0xFF8A6FA8),
    RiskSubKind.noTrade => const Color(0xFF7A8FA6),
  };

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4, right: 5),
            child: Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(color: _mark, shape: BoxShape.circle),
            ),
          ),
          Text(
            item.kind.label,
            style: TextStyle(
              fontSize: 10 * fontScale,
              fontWeight: FontWeight.w600,
              color: _mark,
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              item.text,
              style: TextStyle(fontSize: 12.5 * fontScale, color: scheme.onSurface, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}
