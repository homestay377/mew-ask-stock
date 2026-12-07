/// 回复正文的收缩：有卡片时，只留下模型真正该说的那一小段。
///
/// ## 为什么需要这个文件
///
/// 卡片（`ReportCardView`）只负责「把数字摆清楚」。但模型并不知道数字已经上屏，
/// 它仍然会照着旧提示词把中枢、均线、六层、消息面逐条复述一遍——
/// 于是用户看到的还是「卡片闪一下 + 一大篇文字」。
///
/// 只改提示词不够：模型可以不听话，而且历史对话里早就存着长文。
/// 所以这里做一道**确定性收缩**——不依赖模型配合：
///
///  - 本条消息里已经渲染了卡片 → 正文只保留「结论区」
///  - 没有卡片 → 原样返回，不做任何改动（一句话问答不该被动手）
///
/// ## 「结论区」的认定
///
/// 按顺序找第一个命中的标记，取它**之后**的全部内容：
///
///  1. `## 结论` / `**结论**` / `结论：` 这类小标题
///  2. `【结论】`
///  3. 兜底：整段不足 [shortReplyChars] 字就直接保留（短回复本来就是结论）
///
/// 找不到结论标记、又很长 → 返回 null，表示「这段收缩不了」，
/// 由调用方决定是折叠还是原样显示（**不擅自删用户看得见的字**）。
library;

/// 正文不超过这个长度时，认为它本身就是结论，不收缩。
const shortReplyChars = 160;

/// 收缩结果。
class ReplyTrim {
  const ReplyTrim({required this.text, required this.dropped});

  /// 要显示的正文。
  final String text;

  /// 被折叠掉的原文（为空表示没删任何东西）。
  final String dropped;

  bool get trimmed => dropped.isNotEmpty;
}

/// 结论标记。顺序即优先级：越靠前的越可能是真正的结论标题。
// RegExp 不是编译期常量，所以这里只能是 final。
final _conclusionMarkers = <RegExp>[
  RegExp(r'^#{1,6}\s*结论\s*$', multiLine: true),
  RegExp(r'^\*\*结论\*\*\s*$', multiLine: true),
  RegExp(r'^【结论】\s*$', multiLine: true),
  RegExp(r'^结论[:：]\s*', multiLine: true),
];

/// 有卡片时收缩正文。
///
/// [hasCard] 为假时**必须**原样返回——没有卡片就没有替代品，
/// 收缩等于把用户唯一的信息来源删掉。
ReplyTrim trimReplyForCard(String text, {required bool hasCard}) {
  final raw = text.trim();
  if (!hasCard || raw.isEmpty) return ReplyTrim(text: text, dropped: '');
  if (raw.length <= shortReplyChars) return ReplyTrim(text: raw, dropped: '');

  for (final re in _conclusionMarkers) {
    final m = re.firstMatch(raw);
    if (m == null) continue;
    final body = raw.substring(m.end).trim();
    if (body.isEmpty) continue;
    // 结论区如果还是很长，说明模型把全部内容都塞进了「结论」标题下面，
    // 那就只留前 [maxConclusionChars] 字，其余折叠。
    final kept = body.length <= maxConclusionChars ? body : '${body.substring(0, maxConclusionChars)}…';
    return ReplyTrim(text: kept, dropped: raw.substring(0, m.end).trim());
  }

  return ReplyTrim(text: raw, dropped: '');
}

/// 结论区最多保留多少字。
///
/// 一句话结论 60 字以内（见 `ReportCard` 的 `maxVerdictChars`），
/// 加上至多三条补充，120 字足够；给到 300 是留出「模型写成两段」的余地，
/// 再多就说明它又在复述卡片里的东西了。
const maxConclusionChars = 300;
