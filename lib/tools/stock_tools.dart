/// 股票分析工具：把 `lib/stock/` 的能力暴露给模型。
///
/// 挂载点：`ChatController._collectTools()` 里 `...buildStockTools(...)`。
/// 与 MewHub 原有工具同构（`AppTool`），不需要碰工具循环本身。
///
/// ## 为什么拆成四个文件
///
/// 原来 15 个工具全在这一个文件里（1,798 行 / 74KB）。改一个工具的提示词时
/// 很容易误伤另一个，可读性也差。现在按「市场 / 图表 / 个股」分三组：
///
/// ```
/// stock_tools_common.dart   公共辅助：公式、周期、标的解析、路由、面板联动、共享实例
/// stock_tools_market.dart   市场类：指数/板块/涨停/两融/龙虎榜/主线/情绪
/// stock_tools_chart.dart    图表类：面板上下文/K线/切标的/图上标注
/// stock_tools_stock.dart    个股类：缠论/快照/多级别/基本面/扫描/回测/六层全景
/// stock_tools_position.dart 持仓类：台账读写/复盘/交易时段/预警管理
/// stock_tools_screen.dart   选股类：全市场粗筛/公式选股/公式库
/// ```
///
/// **工具定义逐字未改**：名称、描述、参数、提示词、执行逻辑全部原样搬移，
/// 模型看到的工具协议完全不变。
library;

import 'tool.dart';
import 'stock_tools_chart.dart';
import 'stock_tools_market.dart';
import 'stock_tools_position.dart';
import 'stock_tools_screen.dart';
import 'stock_tools_stock.dart';

/// 构造股票工具集。
///
/// [enabled] 为 false 时返回空列表，方便在设置里一键关掉。
///
/// ## 顺序刻意保持原样
///
/// 工具在列表里的先后会影响模型的选择倾向，所以这里**不按分组拼接**，
/// 而是按拆分前 `stock_tools.dart` 的原始顺序逐个插入：
///
/// 市场4 → 图表2 → 个股3 → 图表1 → 个股2 → 图表1 → 个股2
///
/// 分组函数各自返回一个 Map（工具名 → AppTool），这样既拆了文件，
/// 又不改变模型看到的顺序。
List<AppTool> buildStockTools({bool enabled = true}) {
  if (!enabled) return const [];
  final m = marketToolMap();
  final c = chartToolMap();
  final s = stockToolMap();
  final p = positionToolMap();
  final sc = screenToolMap();
  const order = [
    'market_overview',
    'stock_news',
    'market_mainline',
    'market_emotion',
    'chart_context',
    'stock_kline',
    'analyze_chan',
    'stock_quote',
    'stock_levels',
    'stock_panel_show',
    'get_fundamental',
    'scan_stocks',
    'chart_annotate',
    'backtest',
    'stock_brief',
    // 持仓与预警放在最后：它们是「分析完之后要做的动作」，
    // 排在一堆分析工具后面更符合使用顺序，也不会挤掉原有工具的选择倾向。
    'session_status',
    'ledger_view',
    'ledger_open',
    'ledger_reduce',
    'ledger_close',
    'ledger_review',
    'alert_manage',
    // 选股工具：从「分析我给的」扩到「从全市场找」。
    // 放在最后是因为它们最慢（一次十几秒），不适合排在前面抢模型的注意力。
    'screen_market',
    'screen_formula',
    'formula_presets',
  ];
  final out = <AppTool>[];
  for (final name in order) {
    final t = m[name] ?? c[name] ?? s[name] ?? p[name] ?? sc[name];
    if (t != null) out.add(t);
  }
  return out;
}
