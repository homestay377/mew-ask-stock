/// 选股类工具：全市场两阶段漏斗 + 公式选股。
///
/// ## 为什么这两个能力要做成工具
///
/// 在此之前，模型能做的只有「分析我给的这几只」——`scan_stocks` 最多 20 只，
/// 而且必须先知道代码。用户问「今天有什么值得看的」，模型只能反问
/// 「你想看哪只」。
///
/// 这两个工具补上了「从 5900 只里找」这一环：
///
/// ```
/// screen_market   全市场粗筛（15 秒，5900 → 几十只）
/// screen_formula  对粗筛结果跑公式（每只 0.3 秒）
/// formula_presets 列出预置公式
/// ```
///
/// ## 一条硬规矩：筛选 ≠ 推荐
///
/// 工具只返回「哪些股票满足这些条件」，不返回「该买哪只」。
/// `promptHint` 里明确要求模型不能说成荐股——这和技术指标类插件的
/// 差别就在这里：它们给 0-10 分暗示优劣，这里只给事实。
library;

import 'dart:convert';

import '../stock/formula_library.dart';
import '../stock/market_card.dart';
import '../stock/market_funnel.dart';
import '../stock/stock_source.dart';
import 'stock_tools_common.dart';
import 'tool.dart';

/// 构造选股工具集。
Map<String, AppTool> screenToolMap() {
  final tools = [
    AppTool(
      name: 'screen_market',
      displayName: '全市场粗筛',
      description: '''从全市场（约 5900 只）按截面条件粗筛出一批股票。

这是**两阶段漏斗的第一阶段**，只用批量快照里有的字段（涨跌幅、换手率、
成交额、市值、PE、板块），所以快——一次约 15 秒，之后 30 秒内走缓存。

筛不出来缠论结构、均线形态这类需要 K 线的条件——那些要用 screen_formula。

返回里带 `funnel`，写明每一级淘汰了多少只（如 6186 → 5708 → 2446 → 1079），
可以据此判断条件是不是设得太严或太松。''',
      parameters: objectSchema({
        'min_change_pct': {'type': 'number', 'description': '最小涨跌幅（%），可为负'},
        'max_change_pct': {'type': 'number', 'description': '最大涨跌幅（%）'},
        'min_turnover': {'type': 'number', 'description': '最小换手率（%）'},
        'max_turnover': {'type': 'number', 'description': '最大换手率（%）'},
        'min_amount_yi': {'type': 'number', 'description': '最小成交额（亿元）'},
        'min_market_cap_yi': {'type': 'number', 'description': '最小流通市值（亿元）'},
        'max_market_cap_yi': {'type': 'number', 'description': '最大流通市值（亿元）'},
        'min_pe': {'type': 'number', 'description': '最小市盈率'},
        'max_pe': {'type': 'number', 'description': '最大市盈率'},
        'exclude_st': boolProp('排除 ST/退市股，默认 true'),
        'exclude_gem': boolProp('排除创业板（300/301），默认 false'),
        'exclude_star': boolProp('排除科创板（688/689），默认 false'),
        'limit': intProp('最多返回多少只，默认 30，上限 100'),
      }),
      promptHint:
          '这是**筛选**不是**推荐**：结果只说明「这些票满足你给的条件」，\n'
          '不说明它们会涨。**绝不能说成「建议关注」「值得买入」**。\n'
          '\n'
          '回答时：\n'
          '· 先报漏斗数字（全市场 X 只 → 通过 Y 只），让用户知道筛了多少。\n'
          '· 再列股票，每只带代码、名称、涨跌幅、成交额这些**事实**。\n'
          '· 如果结果太少（<3 只），说明条件偏严，可以建议放宽哪个条件。\n'
          '· 如果结果太多，建议加条件，不要一次列几十只。\n'
          '· 想看结构（缠论/均线），用 screen_formula 或 analyze_chan，\n'
          '  这一步只做粗筛。',
      execute: (args) async {
        try {
          final filter = ScreenFilter(
            minChangePct: numOf(args['min_change_pct']),
            maxChangePct: numOf(args['max_change_pct']),
            minTurnover: numOf(args['min_turnover']),
            maxTurnover: numOf(args['max_turnover']),
            minAmountYi: numOf(args['min_amount_yi']),
            minMarketCapYi: numOf(args['min_market_cap_yi']),
            maxMarketCapYi: numOf(args['max_market_cap_yi']),
            minPe: numOf(args['min_pe']),
            maxPe: numOf(args['max_pe']),
            excludeSt: args['exclude_st'] != false,
            excludeGem: args['exclude_gem'] == true,
            excludeStar: args['exclude_star'] == true,
          );
          final limit = (args['limit'] is int ? args['limit'] as int : 30)
              .clamp(1, 100)
              .toInt();

          // ★ 快路径：条件只涉及涨停股时，用涨停池接口（0.17 秒）
          //   而不是全市场扫描（15 秒）。失败自动退回全市场。
          ScreenResult? fast;
          var usedFastPath = false;
          if (FastPath.canUseLimitUpPool(filter)) {
            final pool = await FastPath.limitUpPool();
            if (pool != null && pool.isNotEmpty) {
              final filtered = applyScreenFilter(pool, filter);
              fast = ScreenResult(
                rows: filtered,
                totalScanned: pool.length,
                funnel: [
                  FunnelStage('涨停池', pool.length),
                  FunnelStage(
                    '条件过滤',
                    filtered.length,
                    dropped: pool.length - filtered.length,
                  ),
                ],
              );
              usedFastPath = true;
            }
          }

          final r = fast ?? await MarketFunnel.screen(filter: filter);
          final rows = [...r.rows]
            ..sort((a, b) => b.changePct.compareTo(a.changePct));
          final payload = {
            ...r.toJson(),
            'shown': rows.take(limit).length,
            'stocks': [for (final s in rows.take(limit)) s.toJson()],
            if (r.rows.length > limit)
              'note': '还有 ${r.rows.length - limit} 只没列出，可以加条件收窄或提高 limit',
            if (r.totalScanned == 0)
              'hint': '全市场快照没取到，可能是网络问题。稍后重试，或直接用 screen_formula 传具体代码',
          };
          if (usedFastPath) {
            payload['fast_path'] = '涨停池（东财专用接口，比全市场扫描快约 90 倍）';
          }
          final card = screenMarketCard(payload);
          return jsonEncode({if (card != null) 'card': card.toJson(), ...payload});
        } catch (e) {
          return jsonEncode({'error': '全市场扫描失败：$e'});
        }
      },
    ),

    AppTool(
      name: 'screen_formula',
      displayName: '公式选股',
      description: '''对一批股票跑通达信公式，筛出满足条件的。

这是**两阶段漏斗的第二阶段**：先用 screen_market 粗筛到几十只，
再对它跑公式（每只拉 640 根日线算指标）。

也可以直接传 codes 对指定的几只跑公式，不必先粗筛。

公式是通达信语法，支持 MA/EMA/CROSS/REF/HHV/LLV/IF/COUNT 等常用函数。
变量用 `名字:表达式;` 定义，最后用 `XG:条件;` 表示命中。

**返回里带每个公式变量的值**，模型可以直接引用（如 MA5=9.74）。''',
      parameters: objectSchema({
        'formula': strProp('通达信公式原文。留空则用 preset_id 指定的预置公式'),
        'preset_id': strProp(
          '预置公式 id，如 ma_bull / macd_golden / volume_breakout',
        ),
        'codes': strProp('直接指定代码（逗号分隔），不传则用粗筛结果'),
        'min_change_pct': {'type': 'number', 'description': '粗筛条件：最小涨跌幅'},
        'max_change_pct': {'type': 'number', 'description': '粗筛条件：最大涨跌幅'},
        'min_amount_yi': {'type': 'number', 'description': '粗筛条件：最小成交额（亿）'},
        'exclude_st': boolProp('排除 ST，默认 true'),
        'limit': intProp('最多深扫多少只，默认 20，上限 50'),
      }),
      promptHint:
          '公式算出来的指标是**事实**，命中与否也是事实；但「命中」不等于「该买」。\n'
          '\n'
          '回答时：\n'
          '· 说清用的是哪条公式、什么条件。\n'
          '· 命中的票列出来，带关键指标值（如「MA5=9.74 > MA20=9.78 不成立」）。\n'
          '· 公式报错时，**把原始报错原文贴出来**（如 `line 1 [MA5:MA(C,5] 括号不匹配`），\n'
          '  不要翻译成「公式有误」——原文才能定位。\n'
          '· 有未实现函数时明确说明「这个函数本项目没实现，结果不可信」。',
      execute: (args) async {
        try {
          // 解析公式：优先 formula，其次 preset_id
          var formula = '${args['formula'] ?? ''}'.trim();
          if (formula.isEmpty) {
            final pid = '${args['preset_id'] ?? ''}'.trim();
            if (pid.isNotEmpty) {
              final p = FormulaLibrary.byId(pid);
              if (p == null) {
                return jsonEncode({
                  'error': '没有这个预置公式：$pid',
                  'available': [
                    for (final x in FormulaLibrary.presets)
                      {'id': x.id, 'name': x.name},
                  ],
                });
              }
              formula = p.formula;
            } else {
              return jsonEncode({'error': 'formula 和 preset_id 都没传，不知道要跑什么公式'});
            }
          }

          final limit = (args['limit'] is int ? args['limit'] as int : 20)
              .clamp(1, DeepScanner.maxDeep)
              .toInt();

          // 候选池：显式 codes 优先，否则粗筛
          List<SnapshotRow> pool;
          final rawCodes = '${args['codes'] ?? ''}'.trim();
          if (rawCodes.isNotEmpty) {
            final codes = rawCodes
                .split(RegExp(r'[,，\s]+'))
                .map((e) => e.trim())
                .where((e) => RegExp(r'^\d{6}$').hasMatch(e))
                .toSet()
                .take(limit)
                .toList();
            if (codes.isEmpty) {
              return jsonEncode({'error': 'codes 里没有有效的 6 位代码'});
            }
            pool = [
              for (final c in codes)
                SnapshotRow(
                  code: c,
                  name: c,
                  price: 0,
                  changePct: 0,
                  prevClose: 0,
                ),
            ];
          } else {
            final r = await MarketFunnel.screen(
              filter: ScreenFilter(
                minChangePct: numOf(args['min_change_pct']),
                maxChangePct: numOf(args['max_change_pct']),
                minAmountYi: numOf(args['min_amount_yi']),
                excludeSt: args['exclude_st'] != false,
              ),
            );
            pool = r.rows;
            if (pool.isEmpty) {
              return jsonEncode({
                'error': '粗筛结果为空，没有可深扫的股票',
                'funnel': [for (final f in r.funnel) f.toJson()],
                'hint': '放宽粗筛条件，或用 codes 直接指定股票',
              });
            }
          }

          final deep = await DeepScanner.scan(
            rows: pool,
            formula: formula,
            limit: limit,
            loader: (code) async {
              try {
                // ★ 用 screenBarCount（250）而不是缠论的 640：
                //   选股公式最长只到 MA60，多拉的 390 根纯属浪费，实测慢一倍。
                final s = await sharedStockSource.kline(
                  code,
                  period: 'day',
                  count: DeepScanner.screenBarCount,
                );
                return s.bars;
              } catch (_) {
                return null;
              }
            },
          );

          final hits = deep
              .where((d) => d.error == null && d.signals.isNotEmpty)
              .toList();
          final errors = deep.where((d) => d.error != null).toList();
          final misses = deep
              .where((d) => d.error == null && d.signals.isEmpty)
              .toList();

          return jsonEncode({
            'formula': formula,
            'scanned': deep.length,
            'hit_count': hits.length,
            'hits': [for (final d in hits) d.toJson()],
            if (misses.isNotEmpty)
              'misses': [for (final d in misses.take(10)) d.toJson()],
            if (errors.isNotEmpty)
              'errors': [for (final d in errors.take(10)) d.toJson()],
            if (pool.length > limit)
              'note': '候选池有 ${pool.length} 只，只深扫了前 $limit 只',
          });
        } catch (e) {
          return jsonEncode({'error': '公式选股失败：$e'});
        }
      },
    ),

    AppTool(
      name: 'formula_presets',
      displayName: '公式库',
      description: '''列出预置的选股公式，每条带公式原文和口径说明。

不知道写什么公式时先看这个。每条都写了「在筛什么」和「局限是什么」，
比如超跌反抽会明确说明「这是逆势条件，风险很高」。''',
      parameters: objectSchema({
        'tag': strProp('只列出这个标签的公式，如 趋势 / 量能 / 突破 / 超跌'),
      }),
      promptHint:
          '引用预置公式时**连口径说明一起说**，尤其是风险提示。\n'
          '比如推荐用「超跌反抽」时必须说明它是逆势条件。',
      execute: (args) async {
        final tag = '${args['tag'] ?? ''}'.trim();
        final list = tag.isEmpty
            ? FormulaLibrary.presets
            : FormulaLibrary.byTag(tag);
        return jsonEncode({
          'count': list.length,
          'tags': FormulaLibrary.allTags,
          'presets': [for (final p in list) p.toJson()],
        });
      },
    ),
  ];

  return {for (final t in tools) t.name: t};
}
