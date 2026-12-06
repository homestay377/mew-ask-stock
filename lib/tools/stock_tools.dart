/// 股票分析工具：把 `lib/stock/` 的能力暴露给模型。
///
/// 挂载点：`ChatController._collectTools()` 里 `...buildStockTools(...)`。
/// 与 MewHub 原有工具同构（`AppTool`），不需要碰工具循环本身。
///
/// ## 为什么拆成五个文件
///
/// 原来 15 个工具全在这一个文件里（1,798 行 / 74KB）。改一个工具的提示词时
/// 很容易误伤另一个，可读性也差。现在按「市场 / 图表 / 个股 / 复盘」分组：
///
/// ```
/// stock_tools_common.dart   公共辅助：公式、周期、标的解析、路由、面板联动、共享实例
/// stock_tools_market.dart   市场类：指数/板块/涨停/两融/龙虎榜/主线/情绪
/// stock_tools_chart.dart    图表类：面板上下文/K线/切标的/图上标注
/// stock_tools_stock.dart    个股类：缠论/快照/多级别/基本面/扫描/回测/六层全景
/// stock_tools_review.dart   复盘类：判断留痕 + 用真实K线回验
/// ```
///
/// **工具定义逐字未改**：名称、描述、参数、提示词、执行逻辑全部原样搬移，
/// 模型看到的工具协议完全不变。
library;

import 'tool.dart';
import 'stock_tools_chart.dart';
import 'stock_tools_market.dart';
import 'stock_tools_review.dart';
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
/// 市场4 → 图表2 → 个股3 → 图表1 → 个股2 → 图表1 → 个股2 → 复盘2
///
/// 分组函数各自返回一个 Map（工具名 → AppTool），这样既拆了文件，
/// 又不改变模型看到的顺序。复盘工具**刻意排在最后**：它们是「事后账」，
/// 不该和「当下分析」抢同一轮的选择倾向。
List<AppTool> buildStockTools({bool enabled = true}) {
  if (!enabled) return const [];
  final m = marketToolMap();
  final c = chartToolMap();
  final s = stockToolMap();
  final r = reviewToolMap();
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
    'review_write',
    'review_check',
  ];
  final out = <AppTool>[];
  for (final name in order) {
    final t = m[name] ?? c[name] ?? s[name] ?? r[name];
    if (t != null) out.add(t);
  }
  return out;
}
