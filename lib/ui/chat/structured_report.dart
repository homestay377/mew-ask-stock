/// 从 AI 回复里识别「四段式」结构，供界面分块渲染。
///
/// ## 为什么不在界面上强制模型
///
/// 强制模型每次输出四段，会让「这股票代码是多少」这种一句话问题也套上
/// 四个空标题，反而更难读。所以做法是：
///
///   1. 提示词里只在**涉及图表/结构分析**时要求四段
///   2. 界面侧只做**识别**：认出来就分段渲染，认不出就按普通 Markdown 显示
///
/// 这样两种情况都不会坏。模型不听话时退回原样，而不是显示四个空块。
///
/// ## 识别规则（刻意宽松）
///
/// 按标题关键词认，不要求严格的 Markdown 层级：
///  - 结论 / 判断 / 看法
///  - 证据 / 图表证据 / 依据
///  - 位置 / 关键位置 / 关键价位
///  - 风险 / 条件 / 失效
///
/// 至少要认出**三段**才认为这是结构化回复。只认出一两段，说明更像是
/// 正文里恰好提到了「风险」两个字，强行分段会把正文切碎。
library;

/// 一个分节。
class ReportSection {
  const ReportSection({required this.kind, required this.title, required this.body, this.items = const []});

  final ReportSectionKind kind;

  /// 原始标题文本（保留模型自己的措辞，比如「关键价位」而不是硬改成「关键位置」）。
  final String title;

  /// 该节正文（Markdown）。
  final String body;

  /// 仅当 [kind] == risks 时有值：拆出的子项。
  ///
  /// 为空表示模型没按子项写，此时按 [body] 原样渲染——
  /// 不强行猜测哪句话是「删除条件」，那是编。
  final List<RiskItem> items;

  bool get hasItems => items.isNotEmpty;
}

/// 「条件与风险」段内的四个子项。
///
/// 这四个不是随便分的，它们回答的是**四个不同的问题**：
///  - 成立条件：什么情况下这个判断是对的
///  - 失效条件：价格到哪，判断被证伪（= 止损）
///  - 删除条件：前提变了，整个计划作废（≠ 止损，可能更早）
///  - 不交易条件：这个位置根本不该动手
///
/// 混在一起会让用户以为「只有止损位才需要重新想」，
/// 实际上「区间中部不交易」这类条件可能更早生效。
enum RiskSubKind {
  setup('成立条件'),
  invalidate('失效条件'),
  delete('删除条件'),
  noTrade('不交易条件');

  const RiskSubKind(this.label);
  final String label;
}

/// 「条件与风险」段内的一个子项。
class RiskItem {
  const RiskItem({required this.kind, required this.text});

  final RiskSubKind kind;

  /// 子项正文（去掉标签后的内容）。
  final String text;
}

/// 四段的语义类型。
enum ReportSectionKind {
  conclusion('结论'),
  evidence('图表证据'),
  levels('关键位置'),
  risks('条件与风险'),

  /// 认不出的分节，原样展示。
  other('');

  const ReportSectionKind(this.defaultTitle);
  final String defaultTitle;
}

/// 标题 → 语义类型。顺序即匹配优先级。
/// 匹配规则：短关键词要求**标题等于它**，长关键词才允许包含。
///
/// 为什么分长短：`数据`、`条件` 这类两字词太泛，「数据来源」「附加条件」
/// 都会被误判成小标题，好好的正文被撕开。所以两字词只认精确相等，
/// 四字以上的词才允许包含（「条件与风险」「失效条件」这类）。
const _titleRules = <(ReportSectionKind, List<String>)>[
  (ReportSectionKind.conclusion, ['结论', '判断', '看法', '回答']),
  (ReportSectionKind.evidence, ['图表证据', '证据', '依据', '数据依据']),
  (ReportSectionKind.levels, ['关键位置', '关键价位', '关键点位', '位置', '价位']),
  (ReportSectionKind.risks, ['条件与风险', '风险', '失效', '失效条件']),
];

/// 短于这个长度的关键词必须与标题完全相等才算命中。
const _exactOnlyLen = 3;

/// 至少认出几段才认为是结构化回复。
const _minSections = 3;

/// 尝试把 [text] 解析成四段。认不出来返回 null（调用方按普通 Markdown 渲染）。
List<ReportSection>? parseStructuredReport(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;

  final lines = trimmed.split('\n');
  final sections = <ReportSection>[];

  // 当前正在累积的节
  ReportSectionKind? curKind;
  String? curTitle;
  final buf = StringBuffer();
  // 第一个标题之前的内容（通常是开场白），作为结论的一部分保留
  final preamble = StringBuffer();

  void flush() {
    // 先取到局部变量：闭包里对捕获变量的类型提升不生效，
    // 直接用 curKind / curTitle 会被判成可空，去掉 ! 反而编译不过。
    final kind = curKind;
    final title = curTitle;
    if (kind == null || title == null) return;
    final body = buf.toString().trim();
    if (body.isEmpty) return;
    // risks 段额外拆子项；拆不出来就 items 为空，按原样渲染。
    final items = kind == ReportSectionKind.risks ? _parseRiskItems(body) : const <RiskItem>[];
    sections.add(ReportSection(kind: kind, title: title, body: body, items: items));
    buf.clear();
  }

  for (final line in lines) {
    final heading = _matchHeading(line);
    if (heading == null) {
      if (curKind == null) {
        preamble.writeln(line);
      } else {
        buf.writeln(line);
      }
      continue;
    }
    flush();
    curKind = heading.$1;
    curTitle = heading.$2;
    // 标题行本身不进正文：界面会用 [title] 单独渲染
  }
  flush();

  if (sections.length < _minSections) return null;

  // 开场白并入第一个「结论」节；没有结论节就单独放一段 other 在最前
  final pre = preamble.toString().trim();
  if (pre.isNotEmpty) {
    final idx = sections.indexWhere((s) => s.kind == ReportSectionKind.conclusion);
    if (idx >= 0) {
      final s = sections[idx];
      sections[idx] = ReportSection(kind: s.kind, title: s.title, body: '$pre\n\n${s.body}'.trim());
    } else {
      sections.insert(0, ReportSection(kind: ReportSectionKind.other, title: '', body: pre));
    }
  }

  return sections;
}

/// 从「条件与风险」段正文里拆出四个子项。
///
/// 认这几种写法（模型实际会输出的）：
///  - `成立条件：xxx`
///  - `- 失效条件：xxx`
///  - `**删除条件**：xxx`
///  - `不交易条件：xxx`
///
/// 一个都认不出就返回空列表，调用方按原正文渲染。
/// **不猜**：不把「跌破 62.24」自动归成失效条件，因为那需要语义理解，猜错比不拆更糟。
List<RiskItem> _parseRiskItems(String body) {
  final out = <RiskItem>[];
  for (final rawLine in body.split('\n')) {
    var line = rawLine.trim();
    if (line.isEmpty) continue;
    // 去掉列表前缀
    line = line.replaceFirst(RegExp(r'^[-*+]\s+'), '');
    // 去掉包裹的星号：**失效条件**：xxx → 失效条件：xxx
    //
    // ★ Dart 的 replaceFirst 替换串不支持 $1 反向引用（那是 JS 语法），
    //   必须用 replaceFirstMapped 手动拼。
    final starred = RegExp(r'^\*{1,3}(.+?)\*{1,3}([:：].*)$').firstMatch(line);
    if (starred != null) {
      line = '${starred.group(1)}${starred.group(2)}';
    }
    for (final kind in RiskSubKind.values) {
      final label = kind.label;
      // 匹配「标签：内容」或「标签:内容」
      if (line.startsWith('$label：') || line.startsWith('$label:')) {
        final text = line.substring(label.length + 1).trim();
        if (text.isNotEmpty) out.add(RiskItem(kind: kind, text: text));
        break;
      }
    }
  }
  return out;
}

/// 判断一行是否是四段之一的小标题。
///
/// 接受这几种写法（都是模型实际会输出的）：
///  - `## 结论`
///  - `**结论**`
///  - `结论：`
///  - `### 1. 结论`
///
/// 返回 `(类型, 原样标题)`；不是标题返回 null。
(ReportSectionKind, String)? _matchHeading(String raw) {
  var line = raw.trim();
  if (line.isEmpty) return null;

  // 去掉 Markdown 前缀
  line = line.replaceFirst(RegExp(r'^#{1,6}\s*'), '');
  line = line.replaceFirst(RegExp(r'^\d+[.、)]\s*'), '');
  line = line.replaceFirst(RegExp(r'^[-*+]\s+'), '');

  // 去掉包裹的星号/下划线（**结论**、__结论__）
  final starred = RegExp(r'^\*{1,3}(.+?)\*{1,3}$').firstMatch(line) ?? RegExp(r'^_{1,3}(.+?)_{1,3}$').firstMatch(line);
  if (starred != null) line = starred.group(1)!.trim();

  // 去掉末尾冒号与句号
  line = line.replaceFirst(RegExp(r'[:：。]+$'), '').trim();
  if (line.isEmpty) return null;

  // 标题不能太长，否则多半是正文正好以「风险」开头
  if (line.length > 12) return null;

  for (final (kind, keys) in _titleRules) {
    for (final k in keys) {
      // 短词只认精确相等，长词允许包含
      if (line == k || (k.length > _exactOnlyLen && line.contains(k))) {
        return (kind, line);
      }
    }
  }
  return null;
}
