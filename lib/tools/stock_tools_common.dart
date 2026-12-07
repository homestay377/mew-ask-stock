/// 股票工具的公共辅助：公式加载、周期常量、标的解析、路由分诊、面板联动。
///
/// ## 为什么单独抽一个文件
///
/// 原来 15 个工具全在 `stock_tools.dart` 一个文件里（1,798 行 / 74KB）。
/// 拆成 market / chart / stock 三组之后，`_num`、`_dateOf` 这类私有辅助
/// 会变成「跨文件不可见」——Dart 的 `_` 前缀是库级私有。
///
/// 所以把这些辅助集中到这里，并把名字去掉下划线前缀，让三个分组都能用。
/// **只改可见性，不改任何逻辑**。
library;

import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../stock/company_profile.dart';
import '../stock/market_source.dart';
import '../stock/news_source.dart';
import '../stock/route_table.dart';
import '../stock/stock_analyzer.dart';
import '../stock/stock_bridge.dart';
import '../stock/stock_source.dart';

/// 公式原文从 assets 读一次然后缓存。
String? _formulaCache;

Future<String> stockFormula() async {
  final cached = _formulaCache;
  if (cached != null) return cached;
  final text = await rootBundle.loadString('assets/stock/chan_formula.txt');
  _formulaCache = text;
  return text;
}

/// 宽容的数字解析：接受数字、数字字符串，拒绝 NaN / 无穷。
double? numOf(Object? v) {
  if (v == null) return null;
  final d = v is num ? v.toDouble() : double.tryParse(v.toString());
  if (d == null || !d.isFinite) return null;
  return d;
}

/// 各工具支持的周期。顺序里 day 放第一位，作为最终兜底。
const kChartPeriods = ['day', 'week', 'month', 'm60', 'm30', 'm15', 'm5', 'minute'];
const kAnalysisPeriods = ['day', 'week', 'month', 'm60', 'm30', 'm15'];

/// 解析工具要分析哪只股票。
///
/// **不传就用面板当前的标的**——用户说「分析一下」时，指的就是他正在看的那只。
/// 这比让模型追问一句「你说哪只」自然得多。
String? resolveSymbol(Object? raw) {
  final s = '${raw ?? ''}'.trim();
  if (s.isNotEmpty) return s;
  final cur = stockPanelRequest.currentSymbol;
  return (cur == null || cur.isEmpty) ? null : cur;
}

/// 面板当前的周期，作为不传 period 时的默认值。
String? panelPeriod() {
  final p = stockPanelRequest.currentPeriod;
  return (p == null || p.isEmpty) ? null : p;
}

/// 面板画不出来、接口也取不到的标的，别硬取。
///
/// 以前是三级降级跑满 72 秒（3 源 × 2 次 × 12 秒）再报「行情源都失败了」：
/// 用户看到的是转圈，模型看到的是「取不到」。这里先分诊，
/// 该走 App 的直接把路指出来，省一轮工具调用和一分钟等待。
/// 返回 null 表示这是接口能覆盖的标的，继续正常取数。
///
/// ★ 判定统一走 [RouteTable]，不再用 `MarketRouter.decide`。
///   两套判定并存就会出现「路由说走接口、这里说走 App」的自相矛盾。
String? routeAway(String symbol) {
  final plan = RouteTable.plan(null, symbol);
  if (plan.route != DataRoute.app) return null;
  return jsonEncode({
    'error': '${plan.kind}「$symbol」不在本地行情接口的覆盖范围，K 线面板也画不出来。',
    'route': 'app',
    'app': plan.app,
    'reason': plan.reason,
    'next':
        '用 vd_open 打开「${plan.app}」，搜「$symbol」，再用 vd_observe 读界面文字；'
        '这类品种不做缠论与多周期计算，也不要把界面上读到的数字说成接口取的。',
  });
}

/// 问个股时先把面板切过去。
///
/// 用户明确要求过：问他某只股票时，第一件事是把 K 线面板打开并切到那只。
/// 这件事不该靠模型想起来——它一忙就别过去了，或者干脆用虚拟屏去开同花顺。
/// 所以放在工具里做：取数之前顺手切一下，面板和图同时准备好。
///
/// 只切「单标的」的调用：批量对比时来回切会把面板停在最后一只上，
/// 反而看不到他最关心的那只。切不动（代码不规范、面板没挂载）就静默放过，
/// 不能因为切面板失败而让取数也失败。
Future<void> focusPanel(String symbol, {Object? period}) async {
  try {
    final code = sharedStockSource.normalize(symbol);
    final want = '${period ?? ''}'.trim().toLowerCase();
    const known = {'minute', 'day', 'week', 'month', 'm60', 'm30', 'm15', 'm5'};
    final p = known.contains(want) ? want : null;
    if (stockPanelRequest.currentSymbol == code && (p == null || stockPanelRequest.currentPeriod == p)) return;
    await stockPanelRequest.show(code, period: p);
  } catch (_) {
    // 中文名、外汇之类交给工具自己报错；这里只负责把面板对上。
  }
}

/// 从 `2026-11-30 08:37:11` 这类时间串里取日期部分。
String dateOf(String t) => t.length >= 10 ? t.substring(0, 10) : t;

/// 今天的日期 `yyyy-MM-dd`。作为「数据截至」的兜底口径。
String todayStr() {
  final d = DateTime.now();
  String p2(int v) => v < 10 ? '0$v' : '$v';
  return '${d.year}-${p2(d.month)}-${p2(d.day)}';
}

/// 宽容取 double：数字 / 数字字符串都收，NaN 与无穷返回 null。
double? asD(Object? v) {
  if (v == null) return null;
  final d = v is num ? v.toDouble() : double.tryParse('$v');
  if (d == null || !d.isFinite) return null;
  return d;
}

/// 腾讯快照时间戳 `20261120161454` → `2026-11-20 16:14:54`。格式不符原样返回。
String? fmtStamp14(String? t) {
  if (t == null || t.length < 14 || int.tryParse(t) == null) return t;
  return '${t.substring(0, 4)}-${t.substring(4, 6)}-${t.substring(6, 8)} '
      '${t.substring(8, 10)}:${t.substring(10, 12)}:${t.substring(12, 14)}';
}

// ---------------------------------------------------------------- 共享实例
//
// 原来这些是 `buildStockTools()` 里的局部变量。拆文件后局部变量跨文件不可见，
// 所以提到这里做顶层实例。
//
// **语义保持不变**：仍然是「整个会话共用一个数据源，复用 TCP 连接」，
// 与面板共用同一实例（`sharedStockSource`），切周期和 AI 取数都命中同一份缓存。

/// 行情源：与面板共用，复用 TCP 连接与缓存。
StockSource get stockSource => sharedStockSource;

/// 市场数据源（指数/板块/涨停/两融/龙虎榜）。
final MarketSource marketSource = MarketSource();

/// 消息面数据源（公告/研报/快讯/异动/席位）。
final NewsSource newsSource = NewsSource();

/// 公司资料源（F10）。
final CompanyProfileSource companyProfileSource = CompanyProfileSource();

/// 分析器。公式只读一次（[stockFormula] 内有缓存），这里每次新建实例，
/// 与原实现 `Future<StockAnalyzer> analyzer() async => StockAnalyzer(...)` 一致。
Future<StockAnalyzer> stockAnalyzer() async =>
    StockAnalyzer(source: sharedStockSource, formula: await stockFormula());

/// 周期代码 → 中文名。工具层与档案比较都用它，避免两处各写一份。
String periodLabel(String p) => switch (p) {
  'day' => '日线',
  'week' => '周线',
  'month' => '月线',
  'm60' => '60分',
  'm30' => '30分',
  'm15' => '15分',
  'm5' => '5分',
  'minute' => '分时',
  _ => p,
};
