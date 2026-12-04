/// 发送消息时自动把「用户正在看的图」交给模型。
///
/// ## 为什么要做这件事
///
/// 原来靠模型自愿调 `chart_context`。实际行为是：用户问「这根什么意思」，
/// 模型收到的是四个字，它要么反问「哪只股票」，要么直接猜一个。
/// 猜出来的数字和图对不上——这正是用户明确列的第一条验收红线。
///
/// 现在在 `send()` 之前取一次面板快照，把 [ChartContext.renderText] 的结果
/// 挂进 `toolHints`。模型一开口就看得见图，不需要工具往返。
///
/// ## 规模控制
///
/// 只用 renderText 的**摘要**（约 400~700 字），不带 640 根原始序列，
/// 也不带全部指标历史。选中某根时才追加那根的 OHLCV 与指标值。
/// 这是刻意的：把整段 K 线塞进提示词会让 token 翻十倍，而模型并不需要。
///
/// ## 什么时候不注入
///
/// - 面板没挂载 / 没加载出数据 → `snapshot()` 返回 null，静默跳过
/// - 用户问的是与图无关的事（外汇、全市场涨停）→ 也注入，但只作为
///   「用户此刻在看什么」的背景，不强制它围绕这张图回答
/// - 面板收起时同样注入：收起只是视觉状态，用户看的那只股票没变
library;

import 'chart_context.dart';
import 'stock_bridge.dart';

/// 生成一段「当前图表」提示。返回 null 表示拿不到快照，调用方应跳过。
///
/// [context] 由调用方（通常是 `chat_controller`）从
/// `stockPanelRequest.snapshot()` 取来。之所以不在这里直接调，
/// 是为了让测试能注入假快照，不必启动界面。
String? buildChartContextHint(ChartContext? context) {
  if (context == null) return null;

  final body = context.renderText().trim();
  if (body.isEmpty) return null;

  final b = StringBuffer();
  b.writeln('【用户此刻正在看的图】');
  b.writeln(body);
  b.writeln();
  b.writeln(
    '用法：上面这些是用户界面上真实显示的内容。'
    '用户说「这根」「这个位置」「现在」时，指的就是它——直接据此回答，不要再追问是哪只股票。',
  );
  b.writeln(
    '约束：如果要引用价格、指标值或结构数量，**必须与上面给的数字一致**；'
    '需要更细的数据（多周期对照、历史信号、财报）再调工具去取，不要凭印象补。',
  );
  return b.toString();
}

/// 取当前面板快照。拿不到返回 null。
///
/// 单独抽出来是为了让 `chat_controller` 的调用点保持一行，
/// 也方便测试时替换 `stockPanelRequest`。
Future<ChartContext?> readCurrentChart() async {
  try {
    return await stockPanelRequest.snapshot();
  } catch (_) {
    // 快照失败不该拦住整条消息：没有上下文最多是模型反问一句，
    // 而抛异常会让用户的消息根本发不出去。
    return null;
  }
}
