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
/// **逐行**找第一个结论标记行，取它之后（同行冒号后面的内容也算）的全部文字。
/// 逐行判断而不是用一条正则跨行匹配：`^...$` 在 `multiLine` 下对
/// 行尾空白和 CRLF 的处理很容易出错，而这里只要认「这一行是不是结论标题」。
///
/// 找不到结论标记、又很长 → 原样返回，**不擅自删用户看得见的字**。
library;

/// 结论区最多保留多少字。
///
/// 一句话结论 60 字以内（见 `ReportCard` 的 `maxVerdictChars`），
/// 加上至多三条补充，120 字足够；给到 300 是留出「模型写成两段」的余地，
/// 再多就说明它又在复述卡片里的东西了。
const maxConclusionChars = 300;

/// 收缩结果。
class ReplyTrim {
  const ReplyTrim({required this.text, required this.dropped});

  /// 要显示的正文。
  final String text;

  /// 被折叠掉的原文（为空表示没删任何东西）。
  final String dropped;

  bool get trimmed => dropped.isNotEmpty;
}

/// 判断一行是不是「结论」标题，返回冒号后同行内容的起始下标；不是则返回 null。
///
/// 认这几种写法（前后允许空白与 Markdown 强调符）：
///
///   `## 结论`   `### 结论`   `**结论**`   `【结论】`   `结论：xxx`
int? _conclusionHeadEnd(String line) {
  var t = line.trim();
  if (t.isEmpty) return null;

  // 去掉行首的 Markdown 标题井号
  t = t.replaceFirst(RegExp(r'^#{1,6}\s*'), '');

  // 去掉包裹在「结论」两字上的强调符：**结论**：xxx / __结论__：xxx
  //
  // 必须先剥关键词两侧的强调符，再剥整行包裹——
  // `**结论**：内容` 里结尾的 `**` 夹在中间，按「整行结尾」是剥不到的。
  t = t.replaceFirst(RegExp(r'^(\*\*|__|\*|_)\s*结论\s*(\*\*|__|\*|_)?'), '结论');
  // 整行被强调包住的：**结论**
  t = t.replaceFirst(RegExp(r'^(\*\*|__|\*|_)([^*_]+)(\*\*|__|\*|_)$'), r'$2');
  t = t.trim();

  // 【结论】
  if (t == '【结论】') return line.length;

  // 结论：xxx / 结论:xxx
  final colon = RegExp(r'^结论\s*[:：]\s*');
  final m = colon.firstMatch(t);
  if (m != null) {
    final inline = t.substring(m.end).trim();
    if (inline.isEmpty) return line.length;
    // 同行有内容：从这一行里该内容的位置开始算
    final idx = line.indexOf(inline);
    return idx >= 0 ? idx : line.length;
  }

  // 纯标题「结论」
  if (t == '结论') return line.length;
  return null;
}

/// 这一行是不是一个（非结论的）小标题，用于截断结论区。
///
/// 认 Markdown 井号标题、加粗整行、方括号整行，以及「词：」这种极短的行。
bool _isHeadingLine(String line) {
  final t = line.trim();
  if (t.isEmpty) return false;
  if (RegExp(r'^#{1,6}\s+').hasMatch(t)) return true;
  if (RegExp(r'^\*\*[^*]{1,12}\*\*\s*$').hasMatch(t)) return true;
  if (RegExp(r'^【[^】]{1,12}】\s*$').hasMatch(t)) return true;
  return false;
}

/// 有卡片时收缩正文。
///
/// [hasCard] 为假时**必须**原样返回——没有卡片就没有替代品，
/// 收缩等于把用户唯一的信息来源删掉。
ReplyTrim trimReplyForCard(String text, {required bool hasCard}) {
  final raw = text.trim();
  if (!hasCard || raw.isEmpty) return ReplyTrim(text: text, dropped: '');

  // 短回复**不跳过收缩**：一段 40 字的四段式小报告照样该只留结论。
  // 唯一的安全线是「找不到结论标记」——那时原样返回，一个字不删。

  final lines = raw.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final end = _conclusionHeadEnd(lines[i]);
    if (end == null) continue;

    // 结论区 = 本行冒号后的内容 + 之后的行，直到**下一个标题**为止。
    //
    // 必须在下一个标题处截断：模型常写成「## 结论 / ## 图表证据 / ## 风险」，
    // 若把之后全部保留，等于什么都没删。
    final firstRest = lines[i].length > end ? lines[i].substring(end).trim() : '';
    // 「结论：xxx」这种同行写法：**整行都算结论**。
    //
    // 不截到第一句：模型的结论常常是「……但结构已被打掉一半」这样的两句话，
    // 只留前半句会把真正的判断删掉。长度上限由 maxConclusionChars 兜。
    final tail = <String>[];
    var sawContent = false;
    for (var k = i + 1; k < lines.length; k++) {
      if (_isHeadingLine(lines[k])) break;
      // 标题行之后**先遇到空行**：说明这份回复没写结论，后面是正文，
      // 不能把正文当成结论区（那等于什么都没收缩）。
      if (!sawContent && lines[k].trim().isEmpty) break;
      if (lines[k].trim().isNotEmpty) sawContent = true;
      tail.add(lines[k]);
    }
    final rest = tail.join('\n').trim();
    // 同行写了内容时，后面的段落不再并入结论区——那已经是正文了。
    // 同行没写内容（纯标题）时，结论区 = 标题下方第一个段落。
    final body = firstRest.isNotEmpty ? firstRest : [if (rest.isNotEmpty) rest].join('\n');
    // 标题下面直接是空行/另一个标题 → 这份回复没写结论，不做收缩。
    // 继续找下一个标记会把「## 证据」之类当成结论，那是错的。
    if (body.isEmpty) break;

    final kept = body.length <= maxConclusionChars ? body : '${body.substring(0, maxConclusionChars)}…';

    // `dropped` = 原文里除了 kept 之外的一切。
    //
    // 直接按「保留区之外」拼，而不是逐段推断哪块被删了：
    // 同行结论时 tail 属于正文、纯标题时 tail 属于结论，两种情形各自判断太容易错。
    // 这里的做法只有一条规则——kept 之外的都进 dropped，用户点开一定能看到全部原文。
    // kept 被截断过（带省略号）时，按截断前的前缀定位。
    final probe = kept.endsWith('…') ? kept.substring(0, kept.length - 1) : kept;
    final keptStart = raw.indexOf(probe);
    final droppedParts = <String>[
      if (keptStart > 0) raw.substring(0, keptStart).trim(),
      if (keptStart >= 0) raw.substring(keptStart + probe.length).trim(),
    ].where((e) => e.isNotEmpty);
    final dropped = droppedParts.join('\n\n');

    return ReplyTrim(text: kept, dropped: dropped);
  }

  return ReplyTrim(text: raw, dropped: '');
}
