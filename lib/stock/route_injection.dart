/// 把路由规则注入到模型视野。
///
/// ## 为什么单独一个文件
///
/// `MarketRouter.ruleSummary` 写在 `market_router.dart` 里，定义了却零引用。
/// 规则再对，模型看不到就等于没有。
///
/// 这里只做一件事：把决策表压成一段模型能直接执行的指令，
/// 挂到 `chat_controller` 的 `toolHints` 里。
///
/// ## 写法原则
///
///  - **表格优先**：模型对表格的遵循度远高于长句
///  - **给判定入口**：告诉它「先看代码段，再看关键词」
///  - **给反例**：明确禁止「拿接口数据冒充界面数据」
///  - **控制在 400 字内**：太长的规则会被忽略，也挤占上下文
library;

import 'route_table.dart';

/// 全局路由总纲。挂在 system 的 toolHints 末尾。
///
/// 这段文字是整个取数体系的宪法：所有工具的具体说明都要服从它。
const String routeDoctrine = '''
【取数路由】先判路线，再动手，顺序不要跳：
1. 说「这根/这个图/我选中/屏幕上」→ chart_context 读面板，不重取。
2. 有标的 → 按代码段判（别按首位数字猜）：
   920/4xxxxx/8xxxxx→北交所｜110/111/113/118/132→沪转债｜123/127/128→深转债
   5xxxxx→沪ETF｜15x/16x/18x→深ETF｜6xxxxx→沪A股｜0/2/3xxxxx→深A股
   000300/000688/000905/000852/399xxx→指数
   这些全走接口：analyze_chan → stock_kline → get_fundamental
3. 无单一标的但问全市场（涨停/板块/两融/龙虎榜/涨跌家数）→ market_overview。
4. 外汇/伦敦金/白银/港股/美股/期货 → vd_open「同花顺」→ 搜索 → vd_observe。
   这类不做缠论、不做多周期，界面数字不要说成接口取的。
【硬约束】同一份数据只取一次；不要跨源拼数据（三源量能口径差100倍）；
必须转述 data.source / adjust / quality；取不到要分清「接口失败」和「确实没有」；
没有结果就整段不写，不要罗列「没有识别到X」。
【情绪与仓位】问「今天能不能做/重不重仓/情绪如何」→ market_emotion，先定阶段再谈个股：
冰点/退潮只谈减仓与观望｜修复/发酵才谈开新仓｜高潮只兑现不追高。
个股买点必须服从情绪阶段：`reduce_only=true` 时任何买点都只能「等确认」，不能写成「可以买」。
【一次调用原则】能用一次工具调用拿到答案的，不要派子智能体、不要反复重取。
分型（顶/底/强势）直接读 analyze_chan 返回的 fractals，服务端已在全量历史上算好；
stock_kline 只给最近 60 根，用它数分型一定错。派出去只会更慢、还会转圈。
【报告格式】只有**个股走势 / 结构 / 买卖点 / 位置**类问题用四段，标题按下面写死：
结论｜图表证据｜关键位置｜条件与风险
- 结论：先给判断，并写明适用周期（周线还是日线）。
- 图表证据：带周期与日期，引用实际数值（如「日线 2026-11-18 收 74.1，该中枢 ZG 71.74」）。
- 关键位置：只写能算出来的价位；算不出就写「无可靠依据」，不要给整数占位。
- 条件与风险：写成立条件、失效条件、数据限制。缺失要说「缺失」，不要用 0 或「正常」。
问代码/财报/名字/规则这类事实问题**不要**套四段，直接答即可。
''';

/// 根据当前问题生成一条针对性的路由提示。
///
/// 比全局总纲更具体：直接告诉模型这一题该怎么走。
/// 返回 null 表示判不出，让模型按总纲自己判断。
String? routeHintFor({String? question, String? symbol}) {
  final plan = RouteTable.plan(question, symbol);
  if (plan.kind == '未识别') return null;
  return '【本题路由】${plan.instruction}';
}

/// 把总纲和本题提示拼成最终注入文本。
String buildRouteHints({String? question, String? symbol}) {
  final specific = routeHintFor(question: question, symbol: symbol);
  if (specific == null) return routeDoctrine;
  return '$routeDoctrine\n\n$specific';
}
