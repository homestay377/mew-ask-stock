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
              MarkdownView(
                data: section.body,
                latex: latex,
                fontScale: fontScale,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
