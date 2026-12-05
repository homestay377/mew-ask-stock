/// 股票分析工具：把 `lib/stock/` 的能力暴露给模型。
///
/// 挂载点：`ChatController._collectTools()` 里 `...buildStockTools(...)`。
/// 与 MewHub 原有工具完全同构（`AppTool`），不需要碰工具循环本身。
library;

import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../core/util.dart';
import '../stock/chanlun.dart';
import '../stock/emotion_cycle.dart';
import '../stock/chart_shapes.dart';
import '../stock/data_quality.dart';
import '../stock/market_source.dart';
import '../stock/news_source.dart';
import '../stock/company_profile.dart';
import '../stock/mainline.dart';
import '../stock/ttl_cache.dart';
import '../stock/backtest.dart';
import '../stock/ma_analysis.dart';
import '../stock/price_action.dart';
import '../stock/volume_divergence.dart';
import '../stock/key_level_rejection.dart';
import '../stock/news_signal.dart';
import '../stock/layers_matrix.dart';
import '../stock/signal_review.dart';
import '../stock/watchlist_store.dart';
import '../stock/life_line.dart';
import '../stock/chan_cache.dart';
import '../stock/stock_bridge.dart';
import '../stock/shape_store.dart';
import '../stock/stock_analyzer.dart';
import '../stock/numbers.dart';
import '../stock/period_resolver.dart';
import '../stock/stock_fundamental.dart';
import '../stock/route_table.dart';
import '../stock/rotation.dart';
import '../stock/stock_source.dart';
import 'tool.dart';

/// 公式原文从 assets 读一次然后缓存。
String? _formulaCache;

Future<String> _formula() async {
  final cached = _formulaCache;
  if (cached != null) return cached;
  final text = await rootBundle.loadString('assets/stock/chan_formula.txt');
  _formulaCache = text;
  return text;
}

/// 宽容的数字解析：接受数字、数字字符串，拒绝 NaN / 无穷。
double? _num(Object? v) {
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
///   两套判定并存就会出现「路由说走接口、这里说走 App」的自相矛盾：
///   旧的 `MarketRouter` 把北交所全判成 App，而东财 push2his 上北交所
///   有完整前复权 K 线，现在应该走接口。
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

/// 构造股票工具集。
///
/// [enabled] 为 false 时返回空列表，方便在设置里一键关掉。
List<AppTool> buildStockTools({bool enabled = true}) {
  if (!enabled) return const [];

  // 整个会话共用一个数据源，复用 TCP 连接。
  // 与面板共用同一实例：切周期、AI 取数都能命中缓存。
  final source = sharedStockSource;

  Future<StockAnalyzer> analyzer() async => StockAnalyzer(source: source, formula: await _formula());

  final market = MarketSource();
  final news = NewsSource();
  final companyProfile = CompanyProfileSource();

  return [
    AppTool(
      name: 'market_overview',
      displayName: '大盘与市场',
      description: '''看今天的市场全貌。可选模块（默认全开）：
- indices：上证/深成/创业板/科创50（数据走腾讯，不封 IP）
- sectors：板块涨幅榜或跌幅榜（**按涨跌幅 change_pct 排序**），附带主力净流入 net_inflow_yi（东财）
- limit_up：涨停家数与涨停股列表，含连板数（东财）
- margin：最近几日两市融资融券余额（东财）
- billboard：最近一个交易日龙虎榜（东财）
- hot：热门榜——东财人气榜 + 同花顺热榜（带题材归因）
- fast_news：7×24 财经快讯（东财，带关联股，**默认关，需显式指定**）
- billboard_seats：龙虎榜买卖席位（游资/机构 + 买卖额 + 上榜原因，**默认关**）
- limit_up_reason：涨停行业分布（哪个板块涨停最集中，**默认关**）

只做实测确认可用的接口。每个数字都带 as_of 或 date，盘中数据会变。
取不到的模块会在 errors 里写明原因（多为东财限流），**不要用别的模块的数据反推**。''',
      parameters: objectSchema({
        'modules': {
          'type': 'array',
          'items': {'type': 'string'},
          'description': '要哪些模块，可选 indices/sectors/limit_up/margin/billboard/hot；留空表示全开',
        },
        'sector_direction': strProp('板块榜方向', enumValues: ['up', 'down']),
        'limit': intProp('每类返回条数，默认 8，上限 20'),
      }),
      promptHint:
          '「今天涨得最好的板块」= 按 change_pct 从高到低，取 sectors 数组前几条；'
          '**不要按 net_inflow_yi（主力净流入）排序**，那会给出完全不同的名单。'
          '回答里引用板块时写清涨跌幅数字与该板块的领涨股，不要只写板块名。'
          '市场问题里的指数、板块、涨停数、两融、龙虎榜、热榜数字必须来自这个工具，不要凭印象说「今天普涨」。'
          '每个数字都要注明时间（as_of / date）与来源模块名。'
          'errors 里出现的模块就是取不到，如实说明，不要用板块涨幅去反推涨停家数这类指标。'
          '注意：北向资金的逐日净额接口当前返回全 0（额度披露已停），不要把它当有效数据用。'
          'fast_news 是 7×24 快讯，引用带时间与关联股；billboard_seats 看游资/机构席位，买一席位不代表继续涨；limit_up_reason 是涨停股行业分布，集中在同一板块即当日主线，只看数量不臆测持续性。',
      execute: (args) async {
        final wanted = asList(args['modules'])
            .map((e) => asStr(e).trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toSet();
        const optIn = {'fast_news', 'billboard_seats', 'limit_up_reason'};
        bool on(String name) => wanted.isEmpty ? !optIn.contains(name) : wanted.contains(name);
        final dir = asStr(args['sector_direction']).trim().toLowerCase() == 'down' ? false : true;
        final limit = (args['limit'] is int ? args['limit'] as int : 8).clamp(1, 20).toInt();

        final errors = <String, String>{};
        final payload = <String, dynamic>{
          'source': {'indices': '腾讯 qt.gtimg.cn（不封 IP）', 'others': '东方财富（有风控，已串行限流）'},
        };

        if (on('indices')) {
          final r = await market.indices();
          payload['indices'] = r.items;
          if (r.error != null) errors['indices'] = r.error!;
        }
        if (on('sectors')) {
          final r = await market.sectors(descending: dir, limit: limit);
          payload['sectors_title'] = dir ? '涨幅榜' : '跌幅榜';
          payload['sectors'] = r.items;
          payload['sector_total'] = r.total;
          // 排序语义必须显式给出：涨跌幅才是「涨得最好」的依据，
          // net_inflow_yi（主力净流入）只是附带字段，不是排序字段。
          payload['sectors_sorted_by'] = r.sortedBy;
          payload['sectors_order'] = r.order;
          if (!r.monotonic) payload['sectors_note'] = '接口返回顺序不单调，已在本地按涨跌幅重排';
          if (r.error != null) errors['sectors'] = r.error!;
        }
        if (on('limit_up')) {
          final r = await market.limitUpPool(limit: limit);
          payload['limit_up_count'] = r.count;
          payload['limit_up'] = r.items;
          if (r.error != null) errors['limit_up'] = r.error!;
        }
        if (on('margin')) {
          final r = await market.margin(limit: 3);
          payload['margin'] = r.items;
          if (r.error != null) errors['margin'] = r.error!;
        }
        if (on('billboard')) {
          final r = await market.billboard(limit: limit);
          payload['billboard'] = r.items;
          if (r.error != null) errors['billboard'] = r.error!;
        }
        if (on('hot')) {
          final ths = await market.popularityThs(limit: limit);
          payload['hot_ths'] = ths.items;
          if (ths.error != null) errors['hot_ths'] = ths.error!;
          final east = await market.popularityEast(limit: limit);
          payload['hot_east'] = east.items;
          if (east.error != null) errors['hot_east'] = east.error!;
        }
        if (on('fast_news')) {
          final fn = await news.fastNews(limit: limit > 10 ? limit : 10);
          payload['fast_news'] = fn.items;
          if (fn.error != null) errors['fast_news'] = fn.error!;
        }
        if (on('billboard_seats')) {
          final bs = await news.billboardSeats(limit: limit > 15 ? limit : 15);
          payload['billboard_seats'] = bs.items;
          if (bs.error != null) errors['billboard_seats'] = bs.error!;
        }
        if (on('limit_up_reason')) {
          final pool = await market.limitUpPool(limit: 500);
          if (pool.error != null) {
            errors['limit_up_reason'] = pool.error!;
          } else {
            final bySector = <String, List<String>>{};
            for (final it in pool.items) {
              final sector = (it['sector'] as String?) ?? '未知';
              bySector.putIfAbsent(sector, () => <String>[]).add((it['name'] as String?) ?? '');
            }
            final ranked = bySector.entries.toList()..sort((a, b) => b.value.length.compareTo(a.value.length));
            payload['limit_up_reason'] = [
              for (final e in ranked.take(10))
                {'sector': e.key, 'count': e.value.length, 'stocks': e.value.take(6).toList()},
            ];
            payload['limit_up_reason_total'] = pool.count;
          }
        }

        if (errors.isNotEmpty) payload['errors'] = errors;
        payload['unavailable'] = ['北向资金逐日净额（接口返回全 0，额度披露已停）', '连板梯队细分（只有每只股的连板数）'];
        return jsonEncode(payload);
      },
    ),
    AppTool(
      name: 'stock_news',
      displayName: '个股消息面',
      description: '''看一只股票的消息面，包含「钱投票」与「发酵」判定：
- notices：最近公司公告
- reports：券商研报（机构/研究员/评级/目标价/预测EPS）
- news：与该股相关的财经快讯
- changes：该股盘口异动
- **news_signal：把每条消息和它之后的价量反应对上**——消息后首日涨跌、量比、
  资金认不认（涨>2% 且放量=认），以及同一题材方向上语料是否在累积（发酵判定）。
  消息按影响量级分四档：1改变世界 / 2改变国家 / 3改变行业 / 4改变个股。
各块独立取数，失败只影响该块（errors 里注明）。消息面只做证据，不替代缠论买点。''',
      parameters: objectSchema({'symbol': strProp('股票代码。不传则用面板当前标的')}),
      promptHint:
          '消息面是**证据**，不替代买卖点：\n'
          '\n'
          '★ 用户对「支持上涨的消息」的定义是：**市场已经用钱投票认作利好**的消息，\n'
          '  并且后续在这个方向上还有继续发酵的语料。不是「我认为是利好」。\n'
          '  所以判断一条消息好不好，看 `news_signal.reactions` 里的 `voted_bull`：\n'
          '  · `voted_bull=true` = 消息后首日涨超 2% 且放量，资金认了\n'
          '  · `voted_bull=false` = 资金不认，哪怕消息本身看起来很正面\n'
          '  · 没有这个字段 = 消息之后还没交易日，无法判断，**不要猜**\n'
          '\n'
          '· `news_signal.fermentation.verdict`：`在发酵` = 同方向多条语料跨多日且资金认；\n'
          '  `一次性事件` = 只有一条，涨完就完；`证据不足` = 别下结论。\n'
          '\n'
          '★ 回答必须分成三栏，缺的那栏直接不出现，不要写「暂无」：\n'
          '  · 支持（资金已投票认作利好）：引用 `news_signal.reactions` 里 `voted_bull=true` 的\n'
          '  · 反对（消息出了但资金不认）：引用 `voted_bull=false` 的——这一栏最容易被漏掉，\n'
          '    但用户明确要「哪些消息支持上涨、哪些支持下跌」。公告看起来越正面而\n'
          '    `voted_bull=false`，越要单独点出来，那是最有信息量的一条。\n'
          '  · 待验（消息之后还没有交易日）：`voted_bull` 为空的那批，不能算利好也不能算利空。\n'
          '· 档位 1~4 是按「改变世界 > 改变国家 > 改变行业 > 改变个股」分的，\n'
          '  1 档语料比 10 条 4 档公告更重要。`未分类` 是词库没覆盖，不要强行归类。\n'
          '· 研报看时间要新；目标价是机构观点不是承诺。\n'
          '· errors 里的块取不到，如实说，不要用其他块反推。',
      execute: (args) async {
        try {
          final symbol = resolveSymbol(args['symbol']);
          if (symbol == null) return jsonEncode({'error': '缺少 symbol，且面板没有正在看的股票'});
          final six = RegExp(r'\d{6}').firstMatch(symbol)?.group(0) ?? symbol;
          final cacheKey = 'stock_news|$six';
          final cached = TtlCache.get<Map<String, dynamic>>(cacheKey, const Duration(minutes: 5));
          if (cached != null) return jsonEncode(cached);
          final errors = <String, String>{};
          final notices = await news.notices(six, limit: 10);
          final reports = await news.reports(six, limit: 8);
          final fn = await news.fastNews(limit: 60);
          String? stockName;
          try {
            stockName = (await source.quote(six)).name;
          } catch (_) {
            stockName = null;
          }
          final related = fn.items
              .where((e) {
                final st = e['stocks'];
                if (st is List && st.any((s) => asStr(s) == six)) return true;
                if (stockName != null && stockName.length >= 2) {
                  final txt = '${e['title'] ?? ''}${e['summary'] ?? ''}';
                  if (txt.contains(stockName)) return true;
                }
                return false;
              })
              .take(8)
              .toList();
          final changes = await news.changes(symbol: six, limit: 10);
          if (notices.error != null) errors['notices'] = notices.error!;
          if (reports.error != null) errors['reports'] = reports.error!;
          if (fn.error != null) errors['news'] = fn.error!;
          if (changes.error != null) errors['changes'] = changes.error!;
          final payload = <String, dynamic>{
            'symbol': six,
            'notices': notices.items,
            'reports': reports.items,
            'news': related,
            'changes': changes.items,
          };
          // ---- 钱投票 + 发酵：把消息和之后的价量反应对上 ----
          try {
            final k = await source.klineCached(six, period: 'day', count: 120);
            final allNews = <({String title, String date})>[
              for (final n in notices.items)
                if (asStr(n['title']).isNotEmpty) (title: asStr(n['title']), date: asStr(n['date'])),
              for (final r in reports.items)
                if (asStr(r['title']).isNotEmpty) (title: asStr(r['title']), date: asStr(r['date'])),
              for (final n in related)
                if (asStr(n['title']).isNotEmpty) (title: asStr(n['title']), date: _dateOf(asStr(n['time']))),
            ];
            final reactions = [
              for (final n in allNews) NewsSignalAnalyzer.react(title: n.title, msgDate: n.date, bars: k.bars),
            ];
            final ferm = NewsSignalAnalyzer.judge(reactions);
            payload['news_signal'] = {
              'text': renderNewsSignal(reactions: reactions, fermentation: ferm),
              'fermentation': ferm.toJson(),
              'reactions': [for (final r in reactions.take(12)) r.toJson()],
            };
          } catch (e) {
            errors['news_signal'] = '$e';
          }

          if (errors.isNotEmpty) payload['errors'] = errors;
          TtlCache.put(cacheKey, payload);
          return jsonEncode(payload);
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),
    AppTool(
      name: 'market_mainline',
      displayName: '市场主线',
      description:
          '给出判断市场主线所需的**原始数据**（不做结论）：市场成交额环比、各板块成交额及占比/环比、板块内涨停家数、中军（市值最大票）涨跌、占成交额前50的席位与个股。\n'
          '主线是不是、走到哪个阶段，**由你自己判断**。\n'
          '判断「今天主线是什么 / 资金在哪个方向 / 哪个板块最强」时用它拿数据。',
      parameters: objectSchema({'top': intProp('候选板块数，默认 8，上限 15')}),
      promptHint:
          '这是原始数据，**没有给你主线结论**——是不是主线、走到哪个阶段，由你判断，且必须引用下面这些数字作依据：\n'
          '\n'
          '判断「够不够格当主线」，主要看：\n'
          '· 市场整体有没有增量（market.change_pct 明显为正才算放量）\n'
          '· 板块成交额占全市场比重（amount_share_pct）：越大越是主线，占比很小的通常只是轮动支线\n'
          '· 板块内涨停家数（limit_up_count）：越多说明扩散越好，只有一两家说明还是孤军\n'
          '· 中军（leader 与其涨幅）：板块内市值最大的票也在涨，说明不是纯情绪炒作\n'
          '· 板块占成交额前50的席位（top50_hits）与命中个股涨幅：核心资金是否真的在这\n'
          '\n'
          '判断「走到第几阶段」，主要看：\n'
          '· 涨停家数是在增加还是在减少（扩散 → 收缩是分歧的前兆）\n'
          '· 成交额环比 amount_change_pct 是持续放大还是已经开始缩\n'
          '· 中军是否还在涨（中军掉队往往是退潮先行信号）\n'
          '\n'
          '注意：\n'
          '· 工具返回的 reference_score / reference_established / stage 只是**程序的机械参考**，你可以不采信，但如果你不同意它，要说出你依据的原始数字。\n'
          '· `summary` 里可能有「主线生命线」一块：那是**逐日归档的真实序列**，'
          '形如「在榜第 4 天 · 连续 3 日放量 · 涨停 2→5→9→12 · 中军 +7.2%→+4.1%」。\n'
          '  这块是回答「走到第几天、还能不能上」的唯一依据——有它就引用，没有就明说'
          '「历史还没积累够」，**绝不允许靠猜来编造天数、编造涨停家数的变化**。\n'
          '· `reference_score` 不要写进回答——它不可复算，引用了用户无法核对。\n'
          '· 引用数字必须准确，工具给多少说多少。\n'
          '· 数据不支持判断就直说「数据不足」，不要硬给主线。\n'
          '· match_mode=industry 表示板块成分股接口不可用、按行业口径降级匹配，要如实说明。',
          '\n'
          '★ `summary` 末尾还有「主线轮动」一块，这是**跨日比较**，不是当日快照：\n'
          '· 状态只有五种：主线延续 / 轮动观察 / 切换证据增强 / 市场整体影响 / 数据不足。\n'
          '· 「市场整体影响」表示全市场都在放量，**不要**把这种情况说成某条主线独占资金。\n'
          '· 「切换证据增强」也只是证据判断，不是确定性预测，措辞要用「证据显示」而不是「已经切换」。\n'
          '· 「掉出榜单」**不等于资金撤离**——归档只记录每天扫描的前 N 个板块，必须如实说明这一点。\n'
          '· 轮动段落里的「支持证据」和「反对证据」都要引用，不要只挑支持的说。\n'
          '· 归档天数少于 5 天时，结论可信度有限，要明说。\n'
          '· 数据不足时不要硬给结论，直接说「历史归档不足，无法判断轮动」。',
      execute: (args) async {
        try {
          final top = (args['top'] is int ? args['top'] as int : 8).clamp(3, 15).toInt();
          final r = await MainlineScanner.scan(topSectors: top);
          // 生命线：逐日归档的事实序列。没有历史就整块不出（缺失即沉默）。
          final life = await LifeLine.recent(n: 20);
          final lifeText = LifeLine.render(life);
          // 轮动：跨日相对位置比较。数据不足时也会输出，但会明确说明缺什么。
          final rot = RotationAnalyzer.analyze(life);
          final rotText = renderRotation(rot);
          return jsonEncode({
            'summary': [renderMainline(r), if (lifeText.isNotEmpty) lifeText, rotText].join('\n\n'),
            'detail': r.toJson(),
            if (life.isNotEmpty) 'lifeline': [for (final x in life) x.toJson()],
            'rotation': rot.toJson(),
          });
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),
    AppTool(
      name: 'market_emotion',
      displayName: '市场情绪',
      description: '''给出当下市场情绪的**原始数据**（不做阶段判断）：
涨停/跌停家数、涨跌停比、最高连板、二板及以上家数、涨跌家数、上涨占比、两市成交额及环比、指数涨跌幅。

阶段（冰点/修复/发酵/高潮/分歧/退潮）**由你自己判断**，工具只给数字。
回答「今天能不能做」「该重仓还是空仓」「市场情绪怎么样」时用它拿数据。''',
      parameters: objectSchema({}),
      promptHint:
          '这是原始数据，没有给你阶段结论——**阶段由你判断，并且必须引用上面的数字作为依据**。\n'
          '· 判断时把几组数一起看：涨跌停比、连板高度、上涨占比、成交额环比。\n'
          '· 不要只看指数涨跌：指数涨 2% 但只有 20 家涨停，那是权重拉抬，不是情绪好。\n'
          '· 引用数字要准确，工具给多少就说多少，不要凑整、不要估。\n'
          '· 数不出结论就说「数据不支持判断」，不要硬给阶段。',
      execute: (args) async {
        try {
          final errors = <String, String>{};
          final br = await market.breadth();
          if (br.error != null) errors['breadth'] = br.error!;
          final lad = await market.boardLadder();
          if (lad.error != null) errors['board_ladder'] = lad.error!;
          final amt = await market.indexAmount(days: 6);
          if (amt.error != null) errors['amount'] = amt.error!;
          final idx = await market.indices();
          if (idx.error != null) errors['indices'] = idx.error!;

          // 成交额环比：取最近两根上证日线
          double? amountYi;
          double? prevAmountYi;
          double? amountMa5Yi;
          String? tradeDate;
          if (amt.items.isNotEmpty) {
            final lastRow = amt.items.last;
            amountYi = (lastRow['amount_yi'] as num?)?.toDouble();
            tradeDate = lastRow['date'] as String?;
            if (amt.items.length >= 2) {
              prevAmountYi = (amt.items[amt.items.length - 2]['amount_yi'] as num?)?.toDouble();
            }
            if (amt.items.length >= 5) {
              final seg = amt.items.sublist(amt.items.length - 5);
              final sum = seg.fold<double>(0, (a, e) => a + ((e['amount_yi'] as num?)?.toDouble() ?? 0));
              amountMa5Yi = sum / seg.length;
            }
          }

          // 指数涨跌幅：优先创业板（小盘弹性更能代表情绪）
          double? indexPct;
          for (final e in idx.items) {
            if (e['name'] == '创业板指') {
              final v = e['change_pct'];
              if (v is num) indexPct = v.toDouble();
            }
          }
          indexPct ??= idx.items.isEmpty ? null : (idx.items.first['change_pct'] as num?)?.toDouble();

          final input = EmotionInput(
            limitUp: br.limitUp ?? lad.limitUp,
            limitDown: br.limitDown,
            maxBoards: lad.maxBoards,
            boardCount2Plus: lad.boards2Plus,
            advance: br.advance,
            decline: br.decline,
            amountYi: amountYi,
            prevAmountYi: prevAmountYi,
            amountMa5Yi: amountMa5Yi,
            indexChangePct: indexPct,
            asOf: tradeDate,
          );
          final facts = EmotionFacts.from(input);

          final payload = <String, dynamic>{
            ...facts.toJson(),
            'raw': {
              'limit_up': br.limitUp,
              'limit_down': br.limitDown,
              'advance': br.advance,
              'decline': br.decline,
              'flat': br.flat,
              'max_boards': lad.maxBoards,
              'boards_2plus': lad.boards2Plus,
              'amount_yi': amountYi,
              'prev_amount_yi': prevAmountYi,
              'amount_ma5_yi': amountMa5Yi,
              'index_change_pct': indexPct,
              'trade_date': tradeDate,
            },
          };
          if (errors.isNotEmpty) payload['errors'] = errors;
          return jsonEncode(payload);
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),
    AppTool(
      name: 'chart_context',
      displayName: '当前图表',
      description:
          '读取用户此刻正在看的 K 线图：标的、周期、数据源、可视范围、'
          '十字光标选中的那一根 K 线及其当前指标值、缠论结构摘要。\n'
          '当用户说「这根」「现在这个图」「当前指标」「我选中这个」时，'
          '先调它拿到真实数据，不要根据文字猜他在看什么。\n'
          '无需参数，返回的就是面板当前状态。',
      parameters: objectSchema({}),
      promptHint:
          '回答里引用具体日期和数值时，必须来自这个工具的结果；'
          '没选中某根时就说明「当前没有选中 K 线」，不要编。'
          '读 adjust 确认复权口径。'
          '不要在回答里描述数据缓存、收盘状态、质量检查这类技术细节——'
          '用户要的是这根 K 线说明什么，不是它怎么取来的。',
      execute: (args) async {
        try {
          final ctx = await stockPanelRequest.snapshot();
          if (ctx == null) {
            return jsonEncode({
              'error':
                  'K 线面板没有打开或还没有数据。可以让用户先打开图表，'
                  '或者直接用 stock_kline / analyze_chan 按代码和周期取数。',
            });
          }
          return jsonEncode({'text': ctx.renderText(), 'detail': ctx.toJson()});
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),

    AppTool(
      name: 'stock_kline',
      displayName: 'K线',
      description:
          '获取 A 股/指数的 K 线数据。返回最近若干根的开高低收量与均线、涨跌幅。'
          '用于确认价格位置、趋势方向和关键价位。代码可用 6 位数字（300274）或带前缀（sz300274）。',
      parameters: objectSchema({
        'symbol': strProp('股票代码，如 300274 / sh510300 / sh000001。不传则分析面板当前标的'),
        'period': strProp(
          '周期：day/week/month/m60/m30/m15/m5/minute（分时）。不传则沿用面板当前周期',
          enumValues: ['day', 'week', 'month', 'm60', 'm30', 'm15', 'm5', 'minute'],
        ),
        'count': intProp('取多少根，默认 60，最多 640'),
      }),
      promptHint:
          '这个工具只用来**看价格和趋势**：现价位置、方向、关键价位、均线。'
          '取到 K 线后先看趋势方向和关键价位，再谈结论；不要凭一根 K 线下判断。'
          '要算分型请调 analyze_chan 读 fractals，不要用这里返回的 bars 自己数。'
          '回答里不要描述数据来历、缓存状态、质量检查——这些是内部细节。'
          '只有一种情况要提：最后一根还没收盘（`last.is_intraday=true`），'
          '这时说明「盘中价，收盘后需重取」，因为价格还会变。\n'
          '\n'
          '★ **不要用这个工具去数分型**。返回的 K 线根数有限（最多 60 根），'
          '  手动数包含关系和顶底分型一定数错。要分型就用 `analyze_chan`，'
          '  它的返回里有 `fractals` 字段，是服务端在完整历史上算好的。\n'
          '★ 也不要为了数分型派子智能体——子智能体拿到的工具和数据和你一样，派出去只会更慢。',
      execute: (args) async {
        try {
          final symbol = resolveSymbol(args['symbol']);
          if (symbol == null) return jsonEncode({'error': '缺少 symbol，且面板没有正在看的股票'});
          final away = routeAway(symbol);
          if (away != null) return away;
          // 用户要求：问个股第一件事就是把面板切到这只。
          await focusPanel(symbol, period: args['period']);
          final pr = resolvePeriod(
            explicit: args['period'],
            panel: panelPeriod(),
            allowed: kChartPeriods,
            toolLabel: 'stock_kline',
          );
          if (!pr.isOk) return jsonEncode({'error': pr.error});
          final period = pr.value!;

          // 分时：结构完全不同（按时间等分，没有 OHLC），单独处理。
          // 241 个点全返回会吃掉大量 token，所以只给摘要 + 每 15 分钟采样。
          if (period == 'minute') {
            final m = await source.minuteCached(symbol);
            final prices = [for (final p in m.points) p.price];
            final hi = prices.reduce((a, b) => a > b ? a : b);
            final lo = prices.reduce((a, b) => a < b ? a : b);
            final above = m.points.where((p) => p.price >= m.prevClose).length;
            final sampled = <List<Object>>[];
            for (var i = 0; i < m.points.length; i += 15) {
              sampled.add([m.points[i].label, r2(m.points[i].price) ?? 0]);
            }
            // 收盘那一点单独补上，采样可能刚好错过
            final lastLabel = m.points.last.label;
            if (sampled.isEmpty || sampled.last[0] != lastLabel) {
              sampled.add([lastLabel, r2(m.lastPrice) ?? 0]);
            }
            return jsonEncode({
              'symbol': m.symbol,
              'name': m.name,
              'period': 'minute',
              'date': m.date,
              'prev_close': r2(m.prevClose),
              'open': r2(prices.first),
              'high': r2(hi),
              'low': r2(lo),
              'last': r2(m.lastPrice),
              'change_pct': r2(m.changePct),
              'points': m.points.length,
              // 高于昨收的时间占比：粗看多空强弱，比逐点读省很多 token
              'above_prev_ratio': r2(m.points.isEmpty ? null : above / m.points.length),
              'sampled': sampled,
              'note': '分时没有 OHLC，缠论不适用于分时；量能请用日线或分钟线看',
            });
          }

          final rawCount = args['count'];
          final count = rawCount is int ? rawCount.clamp(1, chanBarCount) : 60;

          // 走缓存：面板刚拉过同一只的话直接命中，不再重复打三级降级。
          // 缓存给的可能是 1–60 秒内的数据，quality/clock 会如实标出来。
          final s = await source.klineCached(symbol, period: period, count: count);
          // ★ 返回给模型的根数。
          //
          //   历史：最初写死 30，模型想自己数分型时不够用，反复重取直到超时；
          //   后来放到 60，实测仍然不够——包含处理会吃掉约三分之一，
          //   60 根只剩三十几根，算出来的分型是错的。
          //
          //   现在按请求的 count 给，上限 250。250 根日线约 1 年，足够人工核对分型，
          //   token 也在可接受范围（一根约 60 token，250 根约 15k）。
          //
          //   注意：**算分型仍然推荐 analyze_chan 的 fractals**，那边是在全量历史上
          //   做包含处理再识别的，比模型自己数准确。这里放宽只是给模型一个可核对的原数据。
          const maxBarsToModel = 250;
          final bars = s.bars.length > maxBarsToModel ? s.bars.sublist(s.bars.length - maxBarsToModel) : s.bars;

          final closes = s.bars.map((b) => b.c).toList();
          double? maOf(int n) {
            // 数据不足返回 null：NaN 会让 jsonEncode 抛异常，整个工具挂掉
            if (closes.length < n) return null;
            final seg = closes.sublist(closes.length - n);
            return seg.reduce((a, b) => a + b) / n;
          }

          return jsonEncode({
            'symbol': s.symbol,
            'name': s.name,
            'period': s.period,
            'total_bars': s.length,
            'first_date': displayBarTime(s.period, s.first.t),
            'last_date': displayBarTime(s.period, s.last.t),
            'ma5': r2(maOf(5)),
            'ma10': r2(maOf(10)),
            'ma20': r2(maOf(20)),
            'ma60': r2(maOf(60)),
            // 数据来历只给源和复权口径，不给质量计数——
            // 模型读到「跳空 3 处」一定会转述成「数据有问题，结论打折」。
            'data': {'source': s.source, 'adjust': s.adjust},
            'bars': [
              for (final b in bars) {'t': b.t, 'o': b.o, 'h': b.h, 'l': b.l, 'c': b.c, 'v': b.v},
            ],
          });
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),

    AppTool(
      name: 'analyze_chan',
      displayName: '缠论',
      description:
          '对单个标的做完整分析：笔、中枢、背驰、三类买卖点（一买/二买/三买/一卖/二卖/三卖）、'
          '强势分型、蜡烛图组合、典型形态（双底/头肩/三角/箱体/旗形/缺口/圆弧）、弱转强，'
          '最后合成**买入机会清单**（含触发价、止损价、目标价）。'
          '返回可直接引用的中文结论与全部关键数字。这是分析个股的首选工具。',
      parameters: objectSchema({
        'symbol': strProp('股票代码。不传则分析面板当前标的'),
        'period': strProp(
          '周期：day/week/month/m60/m30/m15，默认沿用面板周期',
          enumValues: ['day', 'week', 'month', 'm60', 'm30', 'm15'],
        ),
        'with_fundamental': boolProp('同时返回基本面（公司概况/主营/财报/估值），默认 false'),
        'with_news': boolProp('同时返回消息面（公告/研报/相关快讯/异动），默认 false'),
      }),
      promptHint:
          '返回四块，按这个顺序读：\n'
          '1) `structure_type` + `position`：走势类型（上涨趋势/下跌趋势/盘整/无中枢）'
          '与现价位置（中枢上方/内/下方）。这是结构总判断，先看它。\n'
          '2) `boxes`：每个中枢带 `level`（笔级别/线段级别/本级别/更高级别）、'
          '`evolution`（新生/延伸/扩展）、`height`、`pen_count`。'
          '级别是按跨度估计的（`level_estimated=true`），回答时说明是估计值。\n'
          '3) `divergences` + `points`：背驰带 `area_prev`/`area_cur`，'
          '强度 = 1 - area_cur/area_prev，可以自己复算；'
          '买卖点带 `box_zg`/`box_zd` 引用链，二买二卖还带 `ref_kind`/`ref_idx` 指向一买一卖。\n'
          '4) `fractals`：**已算好的顶底分型**，带 `strong`（是否强势）、`basis`（判定依据）、'
          '`invalidation`（失效价）、`pause_date`（分型停顿）、`validated_by_date`（验证分型）。\n'
          '\n'
          '★ 问「分型」「强势分型」「有没有顶分型/底分型」时，**直接读 `fractals`，不要自己算**。\n'
          '  分型判定口径：包含处理之后，强势底分型 = 右K收盘 > 左K最高；'
          '强势顶分型 = 右K收盘 < 左K最低。这个口径已经在服务端算好，'
          '不要再去 stock_kline 取原始 K 线手动数——那边只给最近 30 根，数不准。\n'
          '  也不要为此派子智能体：数据就在这个工具的返回里。\n'
          '\n'
          '回答要求：\n'
          '· 买卖点必须给失效价位（跌破/突破哪个价），不要说「注意风险」这类空话。\n'
          '· 背驰必须说清是哪两段、围绕哪个中枢，不要只说「有背驰」。\n'
          '· 三买/三卖不需要背驰——它是回抽确认，不要把它和背驰混为一谈。\n'
          '· `last.is_intraday=true` 时说明是盘中价，收盘后需重取。\n'
          '· `repaints=true` 是 BACKSET 的固有行为，中枢右端会随新 K 线后延。\n'
          '· 不要描述数据来源、缓存、根数——用户不看这些。\n'
          '\n'
          '5) `buy_plan`：**这是最终结论，回答「能不能买」时直接用它**。\n'
          '  · `summary` 一句话结论；`opportunities[]` 每条带 `grade`（可买/观察/等确认）、'
          '`trigger`（触发价）、`stop`（失效价）、`target`（目标价）、`rr`（盈亏比）、'
          '`level`（该结构属于哪一级别）、`invalidation`（失效条件原文）、`evidence`、`risk`。\n'
          '  · **止损必须连级别一起说**：写「跌破 12.34 则日线笔结构失效」，'
          '不要只写「止损 12.34」——离开级别的止损位在缠论上没有意义。\n'
          '  · **不要提分数**：工具不再返回 score，你也不要自己造一个「综合评分」「强度分」。\n'
          '  · `chase=true` 表示现价已高于触发价 3% 以上，必须提醒「不要追，等回踩」。\n'
          '  · `grade=等确认` 时不要写成「可以买」，要写「等站上 trigger」。\n'
          '  · 没有 `stop` 的机会不存在——所有机会都必须报止损价。\n'
          '  · 引用机会时带上 `position`（结构位置，如「中枢上方的三买」），让用户知道买点在结构上的方位。\n'
          '  · `key_rejection` 是「关键位长上影」：上影线打在某条关键均线/中枢上沿/前高上。'
          '这是下跌前兆的概率提示，不是断言——要说清打在哪个位、上影多长，不要说成「一定会跌」。\n'
          '  · `ma_rejection` 是「均线反压」：上涨后 MA5/MA10 已拐头向下，价格反抽打到均线过不去、收在均线下方。'
          '这比单纯碰压力位更凶（趋势转折后的反抽失败），但同样只是概率提示。\n'
          '5.5) `volume_divergence`：量价背离（价格创新高/新低但量能没跟上）。'
          '**与第 3 条的背驰是两件事**——背驰比的是 MACD 柱面积并要求围绕中枢，'
          '量价背离比的是两个极值点的成交量基准，不需要中枢。'
          '两者都出现要说「共振」，只出现一个就只说那一个，不要互相替代。'
          '每条都带前/后两个日期、价格、量能与变化百分比，可自行复算；'
          '它是概率提示，不要说成「一定会跌/涨」。\n'
          '5.6) `price_action`：价格行为（市场周期 / 最近 K 线性质 / 突破跟进 / H-L 计数）。'
          '**它是必写项，不是可选项**：分析个股走势时，回答里必须同时出现缠论与价格行为两部分。'
          '只写缠论、不写价格行为，等于这份分析没做完。\n'
          '· 定位上它是**观察维度不是信号源**——买卖点判定仍以缠论为准，'
          '  但「这个买点出现在什么背景下、突破有没有跟进」必须由它提供，不能省略。\n'
          '· `cycle` 是粗判（趋势/通道/交易区间/方向不明），依据是重叠率与首尾涨跌幅，'
          '  不是阿布体系里的急速/窄通道/宽通道细分——那些需要人眼读图，代码不细分。'
          '  引用时说明「按重叠率粗判」。\n'
          '· `follow_through` 是假突破的核心判据：突破后 1~2 根没有一根收在突破位之外，'
          '  就是「突破无跟进」，要明确说假突破风险高，不要只说「已突破」。\n'
          '· `bars` 里每根带实体占比与收盘位置，可复算；`hl_counts` 是 H1/H2/L1/L2，'
          '  引用时必须说明所在背景与计数依据，单独一个 H2 不构成入场理由。\n'
          '· 价格行为与缠论结论相反时（例如缠论三买但突破无跟进），**两个都写出来**，'
          '  说明这是分歧，不要替用户选一个。\n'
          '6) `candles` / `patterns` / `weak_to_strong`：证据层。引用时带具体名字与依据，'
          '不要只说「出现了看涨形态」。`weak_to_strong.ok=false` 时把 `gate_failed` 说出来。\n'
          '6.5) `detail.signal_review`：图上历史买卖点的**事后检验**（之后 20 根的最高/最低/收盘）。'
          '这是已经发生的事实，可被任何人拿 K 线复算。'
          '它**只能用来检验历史信号准不准，绝不能反过来当买入理由**——'
          '说「上次三买之后涨了 15%」可以，说「这次三买也会涨 15%」不行。\n'
          '7) 市场情绪不在这个工具里：需要判断「今天能不能做」时单独调 `market_emotion`，'
          '它给涨跌停家数、连板高度、成交额环比等原始数字，阶段由你自己判断。',
      execute: (args) async {
        try {
          final symbol = resolveSymbol(args['symbol']);
          if (symbol == null) return jsonEncode({'error': '缺少 symbol，且面板没有正在看的股票'});
          final away = routeAway(symbol);
          if (away != null) return away;
          // 用户要求：问个股第一件事就是把面板切到这只。
          await focusPanel(symbol, period: args['period']);
          final pr = resolvePeriod(
            explicit: args['period'],
            panel: panelPeriod(),
            allowed: kAnalysisPeriods,
            toolLabel: 'analyze_chan',
          );
          // 面板停在分时 / m5 时明确告知，而不是偷偷切成日线
          if (!pr.isOk) return jsonEncode({'error': pr.error});
          final period = pr.value!;
          final az = await analyzer();
          // 走缓存：面板刚分析过同一只就直接命中，两边算的是同一份结果。
          final r = await az.analyze(symbol, period: period, useCache: true);
          final ma = MaAnalyzer.analyze(r.series.bars);
          final maText = renderMa(ma);
          // 量价背离：与缠论背驰并列的证据层，不是替代品。
          final volDiv = r.volumeDivergence;
          final volDivText = renderVolumeDivergence(volDiv);
          // 价格行为：观察维度，与缠论并列呈现，不覆盖彼此结论。
          final paView = r.priceAction;
          final paText = renderPriceAction(paView);
          final rej = KeyLevelRejection.scan(r.series.bars, boxes: r.chan.boxes);
          final rejText = renderKeyRejection(rej);
          final maRej = MaRejectionScanner.scan(r.series.bars);
          final maRejText = renderMaRejection(maRej);
          // 历史信号事后检验：图上标出来的买卖点，之后实际怎样了。
          // 只取日线——分钟级别的「之后 20 根」几分钟就走完，没有参考价值。
          final reviews = period == 'day'
              ? SignalReview.review(r.series.bars, r.analysis.points)
              : const <PointOutcome>[];
          final reviewText = SignalReview.render(reviews);

          final blocks = <String>[
            r.summary,
            if (maText.isNotEmpty) maText,
            if (volDivText.isNotEmpty) volDivText,
            if (paText.isNotEmpty) paText,
            if (rejText.isNotEmpty) rejText,
            if (maRejText.isNotEmpty) maRejText,
            if (reviewText.isNotEmpty) reviewText,
          ];
          final payload = <String, dynamic>{
            'summary': blocks.join('\n\n'),
            'detail': {
              ...r.toJson(),
              'ma': ma.toJson(),
              if (volDiv.isNotEmpty) 'volume_divergence': [for (final x in volDiv) x.toJson()],
              if (!paView.isEmpty || paView.cycle != PaCycle.unclear) 'price_action': paView.toJson(),
              'key_rejection': [for (final x in rej) x.toJson()],
              'ma_rejection': [for (final x in maRej) x.toJson()],
              if (reviews.isNotEmpty) 'signal_review': [for (final x in reviews) x.toJson()],
            },
          };

          // 一次调用拿全套：可选附基本面 / 消息面，省去模型再调两个工具。
          // best-effort：任一块失败只影响该块，结构分析照常返回。
          if (args['with_fundamental'] == true) {
            try {
              final f = await source.fundamental(symbol);
              final cp = await companyProfile.full(symbol);
              final f10Text = renderCompanyProfile(cp);
              payload['fundamental'] = {
                'summary': f10Text.isEmpty ? renderFundamental(f) : '$f10Text\n\n${renderFundamental(f)}',
                if (cp.errors.isNotEmpty) 'f10_errors': cp.errors,
              };
            } catch (e) {
              payload['fundamental'] = {'error': '$e'};
            }
          }
          if (args['with_news'] == true) {
            try {
              final six = RegExp(r'\d{6}').firstMatch(symbol)?.group(0) ?? symbol;
              final notices = await news.notices(six, limit: 5);
              final reports = await news.reports(six, limit: 3);
              final fn = await news.fastNews(limit: 60);
              final related = fn.items
                  .where((e) {
                    final sl = e['stocks'];
                    return sl is List && sl.any((s) => asStr(s) == six);
                  })
                  .take(3)
                  .toList();
              payload['news'] = {'notices': notices.items, 'reports': reports.items, 'related': related};
            } catch (e) {
              payload['news'] = {'error': '$e'};
            }
          }
          return jsonEncode(payload);
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),

    AppTool(
      name: 'stock_quote',
      displayName: '实时行情',
      description: '获取实时价格、涨跌幅、开高低、成交量。用于确认当前价位，回答「现在多少钱」这类问题。',
      parameters: objectSchema({'symbol': strProp('股票代码。不传则取面板当前标的')}),
      execute: (args) async {
        try {
          final symbol = resolveSymbol(args['symbol']);
          if (symbol == null) return jsonEncode({'error': '缺少 symbol，且面板没有正在看的股票'});
          final away = routeAway(symbol);
          if (away != null) return away;
          // 用户要求：问个股第一件事就是把面板切到这只。
          await focusPanel(symbol, period: args['period']);
          final q = await source.quote(symbol);
          return jsonEncode({
            'symbol': q.symbol,
            'name': q.name,
            'price': q.price,
            'prev_close': q.prevClose,
            'change': r2(q.change),
            'change_pct': r2(q.changePct),
            'open': q.open,
            'high': q.high,
            'low': q.low,
            'volume': q.volume,
            'amount': q.amount,
            'time': q.time,
            // 腾讯给的是 20261120161454 这种 14 位串，直接读没法看
            'as_of': _fmtStamp14(q.time),
            // 降级到备源会标出来：东财是延迟行情，不能当实时价用。
            if (q.fallbackReason != null) 'degraded_reason': q.fallbackReason,
            if (q.delayed) 'note': '这份快照来自备源（东财延迟行情），不是实时价',
          });
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),

    AppTool(
      name: 'stock_levels',
      displayName: '多级别',
      description:
          '一次分析多个周期（周/日/60分/30分/15分）的缠论结构，也可以一次传多只股票。'
          '判断「大级别方向 + 小级别买点」、或横向对比几只股票时用它，'
          '不要自己切周期或逐个问——那样会多花好几倍轮次。\n'
          'symbols 支持多只（逗号分隔），内部并行取数。',
      parameters: objectSchema(
        {
          'symbols': strProp('股票代码，多只用逗号分隔，如 300274,600519,000001'),
          'periods': strProp('要对照的周期，逗号分隔，默认 week,day,m60,m30,m15'),
          'bars': intProp('每个周期取多少根，默认 400（缠论建议 >=400）'),
        },
        required: ['symbols'],
      ),
      promptHint:
          '多级别结论按这个顺序组织，缺一不可：\n'
          '1) 大级别（周线）趋势是什么；\n'
          '2) 日线当前处在什么位置（中枢上方/内/下方）；\n'
          '3) 60 分钟与日线方向是否一致——不一致时说明以哪一级别为准、为什么；\n'
          '4) 值得关注的关键价位或结构；\n'
          '5) 哪些条件会支持或推翻当前判断。\n'
          '不要把各周期的买卖信号数一数、加个权——那没有意义。矛盾就直说矛盾。'
          '不要在回答里讨论数据根数够不够、数据源是哪家——那是内部细节。'
          '多只股票对比要给出横向排序依据，而不是逐只念一遍。',
      execute: (args) async {
        try {
          final rawSymbols = '${args['symbols'] ?? args['symbol'] ?? ''}'.trim();
          if (rawSymbols.isEmpty) return jsonEncode({'error': '缺少 symbols'});

          final symbols = rawSymbols.split(RegExp(r'[,，\s]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
          if (symbols.isEmpty) return jsonEncode({'error': 'symbols 解析后为空'});
          // 多级别对照只对接口覆盖的标的成立；混进外汇/黄金会让整次调用白跑。
          final unsupported = symbols.where((s) => RouteTable.plan(null, s).route == DataRoute.app).toList();
          if (unsupported.isNotEmpty) return routeAway(unsupported.first)!;
          // 只分析一只时把面板切过去；多只对比不切，否则面板会停在他不看的那只上。
          if (symbols.length == 1) await focusPanel(symbols.first);

          // 批量上限：再多会被接口限流，也超出模型一次能消化的量
          const maxSymbols = 8;
          final truncated = symbols.length > maxSymbols;
          final list = truncated ? symbols.take(maxSymbols).toList() : symbols;

          final rawPeriods = '${args['periods'] ?? 'week,day,m60,m30,m15'}';
          final periods = rawPeriods.split(RegExp(r'[,，\s]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
          final barsRaw = args['bars'];
          // 默认取满 chanBarCount(640)：和面板、analyze_chan 用同一份缓存。
          // 以前是 400，等于每次多打一遍网络还把缓存拆成两份。
          final bars = barsRaw is int ? barsRaw.clamp(100, chanBarCount) : chanBarCount;

          final az = await analyzer();

          // 并行：股票 × 周期 全部同时发，接口本身有缓存兜底。
          // 8 只 × 5 周期 = 40 个请求，全部并发容易触发限流。按股票分批，一次 4 只。
          // 两级限流：外层按股票 3 只，内层按周期 3 个 → 峰值 9 个请求。
          // 全放开的话 8 只 × 5 周期 = 40 个并发，容易被限流。
          final results = await mapLimit(
            list,
            3,
            (String sym) => mapLimit(
              periods,
              3,
              (String p) => az
                  .analyze(sym, period: p, count: bars, useCache: true)
                  .then<Map<String, dynamic>>(
                    (r) => {
                      'period': StockAnalyzer.periodName(p),
                      'period_key': p,
                      'bars': r.series.length,
                      'close': r2(r.series.last.c),
                      'last_date': displayBarTime(p, r.series.last.t),
                      'source': r.series.source,
                      'adj': r.series.adjust,
                      'trend': trendOf(r.chan.pens),
                      'pens': r.chan.pens.length,
                      'boxes': r.chan.boxes.length,
                      'box_position': r.chan.stats.boxPosition,
                      'last_signals': [
                        for (final s in r.chan.signals.take(2))
                          {'label': s.label, 'price': r2(s.price), 'strength': s.strength},
                      ],
                      'last_points': [
                        for (final pt in r.chan.points.take(2)) {'label': pt.label, 'price': r2(pt.price)},
                      ],
                      if (r.chan.unknownFunctions.isNotEmpty) 'formula_gaps': r.chan.unknownFunctions,
                    },
                  )
                  .catchError((Object e) => {'period': p, 'error': '$e'}),
            ),
          );

          // 跨周期冲突检测：只看「大级别 vs 小级别」方向是否相反。
          // 不做加权、不做计数——提案明确说过不要机械加权，
          // 矛盾本身就值得单独说，而不是被平均掉。
          final conflicts = <String, List<String>>{};
          for (var i = 0; i < list.length; i++) {
            final levels = {for (final m in results[i]) '${m['period_key'] ?? ''}': m};
            final found = <String>[];
            void cmp(String a, String b, String label) {
              final ta = levels[a]?['trend'];
              final tb = levels[b]?['trend'];
              if (ta == null || tb == null) return;
              if (ta == '数据不足' || tb == '数据不足') return;
              if (ta != tb && (ta == '上升' || ta == '下降') && (tb == '上升' || tb == '下降')) {
                found.add('${levels[a]?['period']}($ta) 与 ${levels[b]?['period']}($tb) $label');
              }
            }

            cmp('week', 'day', '方向相反');
            cmp('day', 'm60', '方向相反');
            cmp('day', 'm30', '方向相反');
            if (found.isNotEmpty) conflicts[list[i]] = found;
          }

          final payload = <String, dynamic>{
            'symbols': list,
            'levels': {for (var i = 0; i < list.length; i++) list[i]: results[i]},
            if (conflicts.isNotEmpty) 'conflicts': conflicts,
            if (truncated) 'note': '一次最多 $maxSymbols 只，已截断。剩下的请再调一次。',
          };
          return jsonEncode(payload);
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),
    AppTool(
      name: 'stock_panel_show',
      displayName: '打开K线',
      description:
          '把 App 底部的 K 线面板切到指定股票和周期，用户能立刻看到你在分析的图。'
          '当你为用户分析某只股票、或要配合画线说明走势时调用它——'
          '分析完 A 股面板还停在 B 股，用户会困惑。'
          '同一只股票不必重复调用。',
      parameters: objectSchema(
        {
          'symbol': strProp('股票代码，如 300274 或 sh600519'),
          'period': strProp(
            '周期：minute/day/week/month/m60/m30/m15/m5，默认保持用户当前选择',
            enumValues: ['minute', 'day', 'week', 'month', 'm60', 'm30', 'm15', 'm5'],
          ),
        },
        required: ['symbol'],
      ),
      promptHint:
          '问个股时面板已经由 stock_kline / analyze_chan / stock_quote 自动切过去了，你不用为了对齐图表再调一次；'
          '只有两种情况才需要它：用户明确说「别动面板」，或者你要让用户看一只你这次并不打算分析的股票。',
      execute: (args) async {
        try {
          final raw = '${args['symbol'] ?? ''}'.trim();
          if (raw.isEmpty) return jsonEncode({'error': '缺少 symbol'});

          final code = source.normalize(raw);
          final period = args['period']?.toString();
          final ok = await stockPanelRequest.show(code, period: period);
          if (!ok) return jsonEncode({'error': '面板切换失败'});

          return jsonEncode({
            'ok': true,
            'symbol': code,
            'period': period ?? 'unchanged',
            'note': 'K 线面板已切到该标的，用户现在能看到这张图',
          });
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),

    AppTool(
      name: 'get_fundamental',
      displayName: '基本面',
      description:
          '取一只股票的估值、财报、龙虎榜。\n'
          '  · 估值：PE(TTM)、PB、总市值、流通市值、换手率\n'
          '  · 财报：最近 4 期，营收/净利及同比、毛利率、ROE、EPS\n'
          '  · 公司概况/主营构成/行业地位：公司简介、行业分类、员工/注册资本、主营构成(按产品/行业/地区，营收占比毛利率)、所属板块排名、核心题材\n'
          '  · 龙虎榜：最近 5 次上榜，买卖额、上榜原因、机构动向、上榜后 5/10 日表现\n'
          '要判断「贵不贵」「业绩好不好」「有没有资金关注」就用它。\n'
          '⚠ 同比都是「去年同期」的报告期口径，不要说成环比。',
      parameters: objectSchema({'symbol': strProp('股票代码。不传则取面板当前标的')}),
      promptHint: '报表数字要带单位和报告期。ROE、毛利率这类比率要和同业比才有意义，不要孤立地说好坏。判断市场地位看所属板块排名与主营占比；产品类型看主营构成，不要臆造。',
      execute: (args) async {
        try {
          final symbol = resolveSymbol(args['symbol']);
          if (symbol == null) return jsonEncode({'error': '缺少 symbol，且面板没有正在看的股票'});
          final away = routeAway(symbol);
          if (away != null) return away;
          // 用户要求：问个股第一件事就是把面板切到这只。
          await focusPanel(symbol, period: args['period']);
          final f = await source.fundamental(symbol);
          final cp = await companyProfile.full(symbol);
          final f10Text = renderCompanyProfile(cp);
          return jsonEncode({
            'summary': f10Text.isEmpty ? renderFundamental(f) : '$f10Text\n\n${renderFundamental(f)}',
            'detail': {
              'symbol': f.symbol,
              'name': f.name,
              'valuation': f.valuation == null
                  ? null
                  : {
                      'pe_ttm': f.valuation!.pe,
                      'pb': f.valuation!.pb,
                      'total_cap': f.valuation!.totalCap,
                      'float_cap': f.valuation!.floatCap,
                      'turnover_pct': f.valuation!.turnover,
                    },
              'reports': [
                for (final r in f.reports)
                  {
                    'period': r.period,
                    'eps': r.eps,
                    'revenue': r.revenue,
                    'revenue_yoy_pct': r.revenueYoy,
                    'net_profit': r.netProfit,
                    'net_profit_yoy_pct': r.netProfitYoy,
                    'gross_margin_pct': r.grossMargin,
                    'roe_pct': r.roe,
                  },
              ],
              'boards': [
                for (final b in f.boards)
                  {
                    'date': b.date,
                    'close': b.close,
                    'change_pct': b.changePct,
                    'buy_amt': b.buyAmt,
                    'sell_amt': b.sellAmt,
                    'ratio_pct': b.ratio,
                    'reason': b.reason,
                    'explain': b.explain,
                  },
              ],
              'company': cp.overview,
              'f10_boards': cp.boards,
              'f10_themes': cp.themes,
              'f10_segments': cp.segments,
              if (cp.errors.isNotEmpty) 'f10_errors': cp.errors,
              if (f.note != null) 'note': f.note,
            },
          });
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),

    AppTool(
      name: 'scan_stocks',
      displayName: '批量扫描',
      description: '''批量扫描多只股票，只返回摘要（现价、涨跌、缠论结构、最近买卖点、距失效价），
不返回 K 线明细——用来快速筛出值得深入看的那几只。

symbols 留空 = 自动扫描自选股（盘前/盘后巡检）；传了代码 = 扫指定的几只。
用途是「我该看哪几只」而不是「我该买哪只」——筛出来的再单独调 analyze_chan 深入。''',
      parameters: objectSchema({
        'symbols': strProp('股票代码，多只用逗号分隔，如 300274,600519。留空则扫描自选股'),
        'period': strProp('分析周期，默认 day', enumValues: ['day', 'week', 'm60', 'm30', 'm15']),
      }),
      promptHint: '扫描结果是筛选用的，不要逐只罗列。挑出符合条件的那几只说明理由，其余一句话带过。',
      execute: (args) async {
        try {
          var raw = '${args['symbols'] ?? ''}'.trim();
          var fromWatchlist = false;
          if (raw.isEmpty) {
            // 留空 = 巡检自选股（原来是独立的 watchlist_patrol 工具）
            final wl = WatchlistStore.instance;
            await wl.load();
            raw = [for (final it in wl.items) it.code].join(',');
            fromWatchlist = true;
            if (raw.isEmpty) return jsonEncode({'error': '自选股是空的，先在面板里加几只，或传 symbols'});
          }
          final symbols = raw
              .split(RegExp(r'[,，\s]+'))
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toSet()
              .take(20)
              .toList();
          // 扫描是 A 股内部的事：混进外汇/黄金只会让 20 只全报「取数失败」。
          final unsupported = symbols.where((s) => RouteTable.plan(null, s).route == DataRoute.app).toList();
          if (unsupported.isNotEmpty) return routeAway(unsupported.first)!;
          final period = '${args['period'] ?? 'day'}';

          final az = await analyzer();
          // 全部并行。单只失败不影响其他。
          // 20 只 × 2 请求 = 40 个并发，容易被限流。按股票分批，一次 6 只。
          final rows = await mapLimit(
            symbols,
            6,
            (String sym) =>
                Future.wait([
                  source.quoteCached(sym).then<Quote?>((q) => q).catchError((Object _) => null),
                  az
                      // 扫描是粗筛：400 根够用，且走缓存不会因为扫 20 只就断网。
                      .analyze(sym, period: period, count: 400, useCache: true)
                      .then<StockAnalysis?>((r) => r)
                      .catchError((Object _) => null),
                ]).then((pair) {
                  final q = pair[0] as Quote?;
                  final r = pair[1] as StockAnalysis?;
                  if (r == null) {
                    return {'symbol': sym, 'error': '取数失败'};
                  }
                  return {
                    'symbol': r.series.symbol,
                    'name': r.series.name,
                    if (q != null) 'price': q.price,
                    if (q != null) 'change_pct': r2(q.changePct),
                    'close': r.series.last.c,
                    'boxes': r.chan.boxes.length,
                    'box_position': r.chan.stats.boxPosition,
                    'last_point': r.chan.points.isEmpty ? null : r.chan.points.last.label,
                    'last_point_price': r.chan.points.isEmpty ? null : r2(r.chan.points.last.price),
                    'last_signal': r.chan.signals.isEmpty ? null : r.chan.signals.last.label,
                  };
                }),
          );

          return jsonEncode({
            'period': StockAnalyzer.periodName(period),
            'source': fromWatchlist ? 'watchlist' : 'symbols',
            'count': rows.length,
            'results': rows,
          });
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),

    AppTool(
      name: 'chart_annotate',
      displayName: '标注',
      description:
          '在 K 线图上画标注：水平线（支撑/压力/止损价）、趋势线、矩形区间、文字、箭头、圆点。\n'
          '用户看图比你说话快。只要你的回答里出现了具体价位、区间或走势判断，就应该画出来——'
          '让图和你说的对上，用户不用在文字和数字之间来回换算。\n'
          '典型用法：\n'
          '  · 提到「支撑 68.5」→ hline 画一条，配 text 写「支撑」\n'
          '  · 提到「中枢 ZG=71.74 ZD=62.24」→ rect 把区间框出来\n'
          '  · 提到「这个下跌笔要跌破 X 才失效」→ arrow 从当前价指向 X\n'
          '  · 提到「三买出现在某根」→ dot 标在那根上\n'
          '多次调用会累加，不会覆盖。\n'
          '画线按「这一根 K 线」作锚点：跨交易日（分钟线是走完新的一根）会自动清空，'
          '因为滚动窗口会让旧线的索引位移。所以不要说「这条线会一直留着」。',
      parameters: objectSchema(
        {
          'symbol': strProp('股票代码。不传则画在面板当前标的上'),
          'period': strProp('周期：day/week/month/m60/m30/m15，默认沿用面板周期'),
          'shapes': {
            'type': 'array',
            'description': '要画的图元列表',
            'items': {
              'type': 'object',
              'properties': {
                'kind': strProp('类型', enumValues: ['hline', 'trendline', 'rect', 'text', 'arrow', 'dot']),
                'index': intProp('起始 K 线索引（0=最早，-1=最新）'),
                'price': {'type': 'number', 'description': '起始价格'},
                'index2': intProp('终点 K 线索引（两点图元用）'),
                'price2': {'type': 'number', 'description': '终点价格（两点图元用）'},
                'text': strProp('文字内容（text 类型必填）'),
                'color': strProp('颜色含义', enumValues: ['up', 'down', 'resist', 'support', 'stop', 'target', 'accent']),
              },
              'required': ['kind'],
            },
          },
        },
        required: ['shapes'],
      ),
      promptHint:
          '画完要说明每条线代表什么价位、为什么在这个位置，不要只报坐标。'
          '正文里提到的关键价位，图上都应该能找到对应的线。',
      execute: (args) async {
        try {
          final symbol = resolveSymbol(args['symbol']);
          if (symbol == null) return jsonEncode({'error': '缺少 symbol，且面板没有正在看的股票'});
          final away = routeAway(symbol);
          if (away != null) return away;
          // 用户要求：问个股第一件事就是把面板切到这只。
          await focusPanel(symbol, period: args['period']);
          final pr = resolvePeriod(
            explicit: args['period'],
            panel: panelPeriod(),
            allowed: kAnalysisPeriods,
            toolLabel: 'chart_annotate',
          );
          if (!pr.isOk) return jsonEncode({'error': pr.error});
          final period = pr.value!;
          final raw = args['shapes'];
          if (raw is! List || raw.isEmpty) return jsonEncode({'error': 'shapes 不能为空'});

          // 用真实 K 线确定有效索引范围，越界的坐标直接拒绝（避免画出乱线）
          // 同 stock_kline：走缓存，面板已加载过的标的直接命中。
          final series = await source.klineCached(symbol, period: period);
          final total = series.bars.length;
          // 读的时候把「这组线属于哪一天」一起带上：跨日会整组作废
          final barDate = barDateOf(series.last.t);
          final existing = await ShapeStore.instance.load(
            series.symbol,
            period,
            currentBarDate: barDate,
            currentStamp: series.last.t,
            intraday: minutesOfPeriod(period) != null,
          );

          int resolveIndex(Object? v, int fallback) {
            if (v is! num) return fallback;
            final i = v.toInt();
            if (i < 0) return (total + i).clamp(0, total - 1);
            return i.clamp(0, total - 1);
          }

          final added = <ChartShape>[];
          final rejected = <String>[];
          for (final item in raw) {
            if (item is! Map) continue;
            final kindName = '${item['kind'] ?? ''}';
            final kind = shapeKindFromName(kindName);
            if (kind == null) {
              rejected.add('未知类型 $kindName');
              continue;
            }
            // 模型给的参数不一定都是数字：可能是 "72.5" 这样的字符串，
            // 甚至 "NaN"。强转会抛 TypeError 把整批图元搞挂，所以统一走宽容解析。
            final price = _num(item['price']);
            if (price == null) {
              rejected.add('$kindName 缺少有效的 price');
              continue;
            }
            final idx = resolveIndex(item['index'], total - 1);
            final needTwo =
                kind == ShapeKind.trendline ||
                kind == ShapeKind.rect ||
                kind == ShapeKind.arrow ||
                kind == ShapeKind.ray;
            final price2 = _num(item['price2']);
            if (needTwo && (item['index2'] == null || price2 == null)) {
              rejected.add('$kindName 需要 index2 和 price2');
              continue;
            }
            added.add(
              ChartShape(
                kind: kind,
                i1: idx,
                p1: price,
                i2: needTwo ? resolveIndex(item['index2'], idx) : null,
                p2: price2,
                text: item['text']?.toString(),
                color: shapeColorFromName('${item['color'] ?? 'accent'}'),
              ),
            );
          }

          if (added.isEmpty) {
            return jsonEncode({'error': '没有可画的图元', 'rejected': rejected});
          }

          final next = [...existing, ...added];
          await ShapeStore.instance.save(series.symbol, period, next, barDate: barDate, barStamp: series.last.t);

          // 如果画的正是面板当前那一屏，让它立刻重读，用户不用手动刷新
          if (stockPanelRequest.currentSymbol == series.symbol &&
              (stockPanelRequest.currentPeriod == null || stockPanelRequest.currentPeriod == period)) {
            stockPanelRequest.refreshShapes();
          }

          return jsonEncode({
            'ok': true,
            'symbol': series.symbol,
            'name': series.name,
            'period': period,
            'bars': total,
            'added': added.length,
            'total_shapes': next.length,
            if (rejected.isNotEmpty) 'rejected': rejected,
            'note': '已画到图上，用户切到该股该周期即可看到',
          });
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),
    AppTool(
      name: 'backtest',
      displayName: '信号回测',
      description: '''回测某个买卖点信号在这只股票历史上的真实表现。
  滚动窗口回放历史 K 线，统计该信号的胜率、期望（R 倍数）、平均盈亏比、最大回撤。
  - 只统计「当时就能识别」的信号，不用未来数据
  - 到 2R 止盈、跌破买点下方 1% 止损、最长持有 hold_bars 根
  - 样本 < 30 一律标「样本不足」，不给胜率结论
  回答「这个信号靠不靠谱 / 历史上准不准 / 值不值得按这个买」用它，用数据说话。''',
      parameters: objectSchema({
        'symbol': strProp('股票代码。不传则用面板当前标的'),
        'kind': strProp('回测哪个信号', enumValues: ['全部买点', '三买', '二买', '一买']),
        'hold_bars': intProp('最长持有几根，默认 20'),
        'step': intProp('窗口步长（越小越精细越慢），默认 10'),
      }),
      promptHint:
          '回测结果是**历史统计**，不是保证：\n'
          '· `sufficient=false` 时不许说胜率，只说「样本不足，无法判断」。\n'
          '· `expectancy_r <= 0` 表示这类信号在本股历史上是亏的，必须明确说出来，不能还推荐。\n'
          '· 胜率高但期望低说明赚小亏大，要一起说。\n'
          '· 回测基于历史 K 线，结构会重绘（BACKSET），结论是统计性质，不是精确复现。\n'
          '· 不要用一次回测就断言「一定赚」，只能说「历史上这类信号的表现是……」。',
      execute: (args) async {
        try {
          final symbol = resolveSymbol(args['symbol']);
          if (symbol == null) return jsonEncode({'error': '缺少 symbol，且面板没有正在看的股票'});
          final away = routeAway(symbol);
          if (away != null) return away;
          final kindRaw = asStr(args['kind']).trim();
          final kind = kindRaw.isEmpty ? null : kindRaw;
          final holdBars = (args['hold_bars'] is int ? args['hold_bars'] as int : 20).clamp(5, 60).toInt();
          final step = (args['step'] is int ? args['step'] as int : 10).clamp(3, 30).toInt();
          final f = await _formula();
          final s = await source.klineCached(symbol, period: 'day', count: 800);
          if (s.bars.length < 300) {
            return jsonEncode({'error': '历史数据不足（${s.bars.length} 根），至少需要 300 根日线才能回测'});
          }
          final r = Backtester.run(
            symbol: s.symbol,
            bars: s.bars,
            kind: kind,
            holdBars: holdBars,
            step: step,
            analyze: (window) => analyzeShared(window, f, period: 'day', symbol: s.symbol, name: s.name),
          );
          return jsonEncode({'summary': renderBacktest(r), 'detail': r.toJson()});
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),
    AppTool(
      name: 'stock_brief',
      displayName: '个股全景',
      description: '''一只股票的全景快照，**一次返回六层**，不用反复调工具：
0. 市场环境：两市成交额环比、成交额占比最大的几个板块
1. 行业归属：该股属于哪个东财行业/板块，该板块当前成交额占比、涨停家数、中军
2. 缠论结构：走势类型、中枢、买卖点、背驰、强势分型
3. 均线形态：MA5/10/20/60/120/250、多头空头排列、金叉死叉、粘合、年线位置、乖离率
4. 基本面：估值、最近财报、公司概况/主营构成/行业地位
5. 消息面：近期公告、研报、相关快讯

每层独立取数，任一层失败只影响该层（errors 里注明），其余照常返回。
这是了解一只股票最快的方式；需要深入某一层时再调对应工具。''',
      parameters: objectSchema({
        'symbol': strProp('股票代码。不传则用面板当前标的'),
        'period': strProp('缠论分析周期，默认 day', enumValues: ['day', 'week', 'month', 'm60', 'm30', 'm15']),
        'with_fundamental': boolProp('是否包含基本面（较慢，默认 true）'),
        'with_news': boolProp('是否包含消息面（较慢，默认 true）'),
      }),
      promptHint:
          '六层是**并列的证据**，没有哪一层可以一票否决——用户明确说过不存在「不满足就放弃」的项。\n'
          '返回里的 `matrix` 已经把六层摆成一张表，**优先直接用这张表回答**：\n'
          '· 表格四列：层 / 事实 / 数据截至。事实格里的数字原样引用，不要重算、不要凑整。\n'
          '· 表下面那行「共振/打架」是让你填的：一句话说清哪几层指向一致、哪几层互相矛盾。\n'
          '  没有相反证据就明写「无相反证据」，不要为了对称硬找一条反面。\n'
          '· 不要给「能做/不能做」的单一结论，要给「结构如何、环境如何、还缺什么」。\n'
          '· 每层的数字必须来自工具返回，不要补充工具没给的东西。\n'
          '· 哪层没有事实，表里就不会有那一行——**不要为缺失的层补一句「无数据」**。\n'
          '· 均线层没有买卖结论，只有形态（排列/穿越/粘合/乖离），不要自行推断出金叉就买。',
      execute: (args) async {
        try {
          final symbol = resolveSymbol(args['symbol']);
          if (symbol == null) return jsonEncode({'error': '缺少 symbol，且面板没有正在看的股票'});
          final away = routeAway(symbol);
          if (away != null) return away;
          await focusPanel(symbol, period: args['period']);
          final pr = resolvePeriod(
            explicit: args['period'],
            panel: panelPeriod(),
            allowed: kAnalysisPeriods,
            toolLabel: 'stock_brief',
          );
          if (!pr.isOk) return jsonEncode({'error': pr.error});
          final period = pr.value!;
          final six = RegExp(r'\d{6}').firstMatch(symbol)?.group(0) ?? symbol;
          final errors = <String, String>{};
          final out = <String, dynamic>{'symbol': six, 'period': period};

          // 六层事实矩阵：只往这里 push 已经算出来的事实，缺失的层不加行。
          final layers = <LayerFacts>[];
          final today = _todayStr();
          // 日线 bars 留给消息面「钱投票」配对用；chan 块失败时为空。
          List<Bar>? dayBars;

          // ---- 0/1 市场与板块 ----
          try {
            final ml = await MainlineScanner.scan(topSectors: 8);
            out['market'] = ml.market;
            out['sectors_top'] = [for (final s in ml.sectors.take(5)) s.toJson()];

            // 市场层
            final amt = r2(_asD(ml.market['amount_yi']));
            final prev = r2(_asD(ml.market['prev_amount_yi']));
            final chg = r2(_asD(ml.market['change_pct']));
            final mf = <String>[];
            if (amt != null) mf.add('两市成交额 ${amt.toStringAsFixed(0)} 亿');
            if (prev != null) mf.add('上一交易日 ${prev.toStringAsFixed(0)} 亿');
            if (chg != null) mf.add('环比 ${chg >= 0 ? '+' : ''}${chg.toStringAsFixed(1)}%');
            if (mf.isNotEmpty) layers.add(LayerFacts(key: 'market', label: '市场', facts: mf, asOf: today));

            // 板块层：优先用成分股精确命中的那个板块
            final mineList = ml.sectors.where((sec) => sec.hits.any((h) => h.code == six)).take(1).toList();
            if (mineList.isNotEmpty) {
              final mine = mineList.first;
              final sf = <String>['所属板块 ${mine.name}'];
              if (mine.amountSharePct != null) sf.add('占全市场成交额 ${mine.amountSharePct!.toStringAsFixed(1)}%');
              if (mine.limitUpCount != null) sf.add('板块内涨停 ${mine.limitUpCount} 家');
              if (mine.leaderName != null) {
                final lc = mine.leaderChangePct;
                sf.add('中军 ${mine.leaderName}${lc == null ? '' : ' ${lc.toStringAsFixed(1)}%'}');
              }
              layers.add(LayerFacts(key: 'sector', label: '板块', facts: sf, asOf: today));
            }
          } catch (e) {
            errors['market'] = '$e';
          }

          // ---- 2/3 缠论 + 均线 ----
          try {
            final az = await analyzer();
            final r = await az.analyze(symbol, period: period, useCache: true);
            out['chan_summary'] = r.summary;
            out['chan'] = r.toJson();
            dayBars = r.series.bars;

            // 缠论层：只写结构与价位，不写「看多看空」
            final cf = <String>[];
            cf.add('${r.analysis.structureType} · 现价在${r.analysis.position}');
            final lastBox = r.analysis.lastBox;
            if (lastBox != null) {
              cf.add(
                '最后中枢 ${fmtNum(lastBox.zd)}~${fmtNum(lastBox.zg)}'
                '（${lastBox.level.label}，跨度 ${lastBox.e - lastBox.s} 根）',
              );
            }
            if (r.analysis.points.isNotEmpty) {
              final p = r.analysis.points.last;
              cf.add('最近买卖点 ${p.kind} ${fmtNum(p.price)}${p.confirmed ? '' : '（未确认）'}');
            }
            if (r.analysis.divergences.isNotEmpty) {
              final d = r.analysis.divergences.last;
              cf.add(
                '最近${d.isTop ? '顶' : '底'}背驰 ${fmtNum(d.price)}'
                '（面积 ${d.areaPrev.toStringAsFixed(1)} → ${d.areaCur.toStringAsFixed(1)}）',
              );
            }
            // 价格行为：市场周期与突破跟进，作为逐根层面的补充事实。
            final pa = r.priceAction;
            if (pa.cycle != PaCycle.unclear) {
              cf.add('价格行为 ${pa.cycle.label}（重叠率 ${(pa.overlapRatio * 100).toStringAsFixed(0)}%）');
            }
            if (pa.followThrough != null) {
              final ft = pa.followThrough!;
              cf.add(
                '${ft.breakoutDate} ${ft.direction == 'up' ? '向上突破' : '向下跌破'} '
                '${fmtNum(ft.level)}，${ft.followed ? '有跟进' : '无跟进（假突破风险）'}',
              );
            }
            // 量价背离：与缠论背驰并列，不是替代。两者同向时才算「共振」。
            if (r.volumeDivergence.isNotEmpty) {
              final vd = r.volumeDivergence.last;
              cf.add(
                '${vd.kind.label} ${vd.curDate} ${fmtNum(vd.curPrice)}'
                '（量能 ${vd.volumeChangePct >= 0 ? '+' : ''}${vd.volumeChangePct.toStringAsFixed(1)}%）',
              );
            }
            layers.add(
              LayerFacts(
                key: 'chan',
                label: '缠论',
                facts: cf,
                asOf: r.series.bars.isEmpty ? null : (barDateOf(r.series.bars.last.t) ?? today),
              ),
            );

            final ma = MaAnalyzer.analyze(r.series.bars);
            final t = renderMa(ma);
            if (t.isNotEmpty) out['ma_text'] = t;
            out['ma'] = ma.toJson();

            // 均线层：只有形态，没有买卖结论
            final mf = <String>[];
            if (ma.alignment != '数据不足') mf.add('排列 ${ma.alignment}');
            for (final mp in ma.points) {
              if (mp.value == null) continue;
              final vs = mp.priceVsPct == null
                  ? ''
                  : '（现价${mp.priceVsPct! >= 0 ? '上' : '下'}方 ${mp.priceVsPct!.abs().toStringAsFixed(1)}%）';
              mf.add('MA${mp.period} ${mp.value!.toStringAsFixed(2)}$vs');
            }
            if (ma.biasPct != null) mf.add('MA20 乖离 ${ma.biasPct!.toStringAsFixed(1)}%');
            if (ma.crosses.isNotEmpty) mf.add('近期穿越 ${ma.crosses.join('；')}');
            if (mf.isNotEmpty) {
              layers.add(
                LayerFacts(
                  key: 'ma',
                  label: '均线',
                  facts: mf,
                  asOf: r.series.bars.isEmpty ? null : (barDateOf(r.series.bars.last.t) ?? today),
                ),
              );
            }
            final rej = KeyLevelRejection.scan(r.series.bars, boxes: r.chan.boxes);
            final rt = renderKeyRejection(rej);
            if (rt.isNotEmpty) out['key_rejection_text'] = rt;
            out['key_rejection'] = [for (final x in rej) x.toJson()];
            final maRej = MaRejectionScanner.scan(r.series.bars);
            final mrt = renderMaRejection(maRej);
            if (mrt.isNotEmpty) out['ma_rejection_text'] = mrt;
            out['ma_rejection'] = [for (final x in maRej) x.toJson()];
          } catch (e) {
            errors['chan'] = '$e';
          }

          // ---- 4 基本面 ----
          if (args['with_fundamental'] != false) {
            try {
              final f = await source.fundamental(symbol);
              final cp = await companyProfile.full(symbol);
              final f10 = renderCompanyProfile(cp);
              out['fundamental'] = f10.isEmpty ? renderFundamental(f) : '$f10\n\n${renderFundamental(f)}';

              // 基本面层：估值与最新一期财报，全部带口径
              final ff = <String>[];
              final v = f.valuation;
              if (v != null && !v.isEmpty) {
                if (v.pe != null) ff.add('PE(TTM) ${fmtNum(v.pe)}');
                if (v.pb != null) ff.add('PB ${fmtNum(v.pb)}');
                if (v.totalCap != null) ff.add('总市值 ${fmtMoney(v.totalCap)}');
                if (v.turnover != null) ff.add('换手 ${fmtNum(v.turnover)}%');
              }
              if (f.reports.isNotEmpty) {
                final rp = f.reports.first;
                ff.add(
                  '${rp.period} 营收 ${fmtMoney(rp.revenue)}（同比 ${fmtPct(rp.revenueYoy)}）'
                  ' 净利 ${fmtMoney(rp.netProfit)}（同比 ${fmtPct(rp.netProfitYoy)}）',
                );
                if (rp.roe != null) ff.add('ROE ${fmtNum(rp.roe)}%');
              }
              if (cp.overview != null) {
                final ind = asStr(cp.overview!['industry_em']);
                if (ind.isNotEmpty) ff.add('东财行业 $ind');
              }
              if (ff.isNotEmpty) {
                layers.add(
                  LayerFacts(
                    key: 'fundamental',
                    label: '基本面',
                    facts: ff,
                    // 财报期的口径是报告期，不是今天；这里不写 as_of，避免把旧财报说成今天的数据。
                    asOf: f.reports.isEmpty ? null : f.reports.first.period,
                  ),
                );
              }
            } catch (e) {
              errors['fundamental'] = '$e';
            }
          }

          // ---- 5 消息面 ----
          if (args['with_news'] != false) {
            try {
              final notices = await news.notices(six, limit: 5);
              final reports = await news.reports(six, limit: 3);
              final fn = await news.fastNews(limit: 60);
              String? nm;
              try {
                nm = (await source.quote(six)).name;
              } catch (_) {}
              final related = fn.items
                  .where((e) {
                    final sl = e['stocks'];
                    if (sl is List && sl.any((s) => asStr(s) == six)) return true;
                    if (nm != null && nm.length >= 2) {
                      final txt = '${e['title'] ?? ''}${e['summary'] ?? ''}';
                      if (txt.contains(nm)) return true;
                    }
                    return false;
                  })
                  .take(5)
                  .toList();
              out['news'] = {'notices': notices.items, 'reports': reports.items, 'related': related};

              // 消息面层：三栏（支持 / 反对 / 待验）+ 发酵判定。
              // 分流依据是「钱投票」的客观结果（voted_bull），不是模型猜利好利空。
              // 反方栏天然存在：资金不认的语料一定进「反对」，不需要人为配额。
              final db = dayBars;
              if (db != null && db.length >= 20) {
                final allNews = <({String title, String date})>[
                  for (final n in notices.items)
                    if (asStr(n['title']).isNotEmpty) (title: asStr(n['title']), date: asStr(n['date'])),
                  for (final rp in reports.items)
                    if (asStr(rp['title']).isNotEmpty) (title: asStr(rp['title']), date: asStr(rp['date'])),
                  for (final n in related)
                    if (asStr(n['title']).isNotEmpty) (title: asStr(n['title']), date: _dateOf(asStr(n['time']))),
                ];
                final reactions = [
                  for (final n in allNews) NewsSignalAnalyzer.react(title: n.title, msgDate: n.date, bars: db),
                ];
                final ferm = NewsSignalAnalyzer.judge(reactions);
                final triage = NewsTriage.from(reactions).withFermentation(ferm);
                if (!triage.isEmpty) {
                  out['news_triage'] = triage.toJson();
                  out['news_triage_text'] = triage.render();
                  layers.add(
                    LayerFacts(
                      key: 'news',
                      label: '消息面',
                      facts: [
                        '发酵判定 ${triage.verdict}'
                            '${triage.direction == null ? '' : '（方向 ${triage.direction}）'}',
                        if (triage.support.isNotEmpty) '资金已认 ${triage.support.length} 条',
                        if (triage.against.isNotEmpty) '资金不认 ${triage.against.length} 条',
                        if (triage.pending.isNotEmpty) '待验 ${triage.pending.length} 条',
                      ],
                      asOf: today,
                    ),
                  );
                }
              }
            } catch (e) {
              errors['news'] = '$e';
            }
          }

          // 六层矩阵：表格优先，没有事实的层不出现（缺失即沉默）。
          final matrixText = SixLayerMatrix.render(layers);
          if (matrixText.isNotEmpty) out['matrix'] = matrixText;
          out['layers'] = SixLayerMatrix.toJson(layers);

          if (errors.isNotEmpty) out['errors'] = errors;
          return jsonEncode(out);
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),
  ];
}

/// 从 `2026-11-30 08:37:11` 这类时间串里取日期部分。
String _dateOf(String t) => t.length >= 10 ? t.substring(0, 10) : t;

/// 今天的日期 `yyyy-MM-dd`。作为「数据截至」的兜底口径。
String _todayStr() {
  final d = DateTime.now();
  String p2(int v) => v < 10 ? '0$v' : '$v';
  return '${d.year}-${p2(d.month)}-${p2(d.day)}';
}

/// 宽容取 double：数字 / 数字字符串都收，NaN 与无穷返回 null。
double? _asD(Object? v) {
  if (v == null) return null;
  final d = v is num ? v.toDouble() : double.tryParse('$v');
  if (d == null || !d.isFinite) return null;
  return d;
}

/// 腾讯快照时间戳 `20261120161454` → `2026-11-20 16:14:54`。格式不符原样返回。
String? _fmtStamp14(String? t) {
  if (t == null || t.length < 14 || int.tryParse(t) == null) return t;
  return '${t.substring(0, 4)}-${t.substring(4, 6)}-${t.substring(6, 8)} '
      '${t.substring(8, 10)}:${t.substring(10, 12)}:${t.substring(12, 14)}';
}
