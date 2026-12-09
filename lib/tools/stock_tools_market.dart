/// 市场类工具：指数、板块、涨停、两融、龙虎榜、主线、情绪。
///
/// 从 `stock_tools.dart` 拆出来的分组，只做文件移动，工具定义逐字未改。
library;

import 'dart:convert';

import '../core/util.dart';
import '../stock/emotion_cycle.dart';
import '../stock/mainline.dart';
import '../stock/market_card.dart';
import '../stock/ttl_cache.dart';
import '../stock/news_signal.dart';
import '../stock/life_line.dart';
import '../stock/rotation.dart';
import '../stock/stage_crosscheck.dart';
import 'tool.dart';
import 'stock_tools_common.dart';

Map<String, AppTool> marketToolMap() {
  final tools = [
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
          '★ 返回里带 `card`，指数/涨跌分布/板块/涨停/两融/龙虎榜/人气榜**已经画在卡片上**。\n'
          '**不要把这些数字再复述一遍**——用户已经看到了。只说卡片上没有的判断。\n'
          '\n'
          '回答格式（务必短）：\n'
          '· 一句话结论：今天市场是什么状态（强/弱/分化），不超过 40 字。\n'
          '· 至多 2 条补充：卡片里看不出来的东西（比如「涨停集中在同一个板块」\n'
          '  这种需要横看才能得出的判断）。\n'
          '· **不要**逐条列指数、不要重复板块涨跌幅、不要念涨停股名单。\n'
          '\n'
          '口径：\n'
          '· 「今天涨得最好的板块」= 按 change_pct 排序，**不要按 net_inflow_yi 排**。\n'
          '· errors 里出现的模块就是取不到，如实说，不要用别的模块反推。\n'
          '· 北向资金逐日净额接口返回全 0（额度披露已停），不要当有效数据用。',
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
          final r = await marketSource.indices();
          payload['indices'] = r.items;
          if (r.error != null) errors['indices'] = r.error!;
        }
        if (on('sectors')) {
          final r = await marketSource.sectors(descending: dir, limit: limit);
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
          final r = await marketSource.limitUpPool(limit: limit);
          payload['limit_up_count'] = r.count;
          payload['limit_up'] = r.items;
          if (r.error != null) errors['limit_up'] = r.error!;
        }
        if (on('margin')) {
          final r = await marketSource.margin(limit: 3);
          payload['margin'] = r.items;
          if (r.error != null) errors['margin'] = r.error!;
        }
        if (on('billboard')) {
          final r = await marketSource.billboard(limit: limit);
          payload['billboard'] = r.items;
          if (r.error != null) errors['billboard'] = r.error!;
        }
        if (on('hot')) {
          final ths = await marketSource.popularityThs(limit: limit);
          payload['hot_ths'] = ths.items;
          if (ths.error != null) errors['hot_ths'] = ths.error!;
          final east = await marketSource.popularityEast(limit: limit);
          payload['hot_east'] = east.items;
          if (east.error != null) errors['hot_east'] = east.error!;
        }
        if (on('fast_news')) {
          final fn = await newsSource.fastNews(limit: limit > 10 ? limit : 10);
          payload['fast_news'] = fn.items;
          if (fn.error != null) errors['fast_news'] = fn.error!;
        }
        if (on('billboard_seats')) {
          final bs = await newsSource.billboardSeats(limit: limit > 15 ? limit : 15);
          payload['billboard_seats'] = bs.items;
          if (bs.error != null) errors['billboard_seats'] = bs.error!;
        }
        if (on('limit_up_reason')) {
          final pool = await marketSource.limitUpPool(limit: 500);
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
        // ★ 把数字摆进卡片，模型就不用再逐条复述了（见 market_card.dart）
        final card = marketOverviewCard(payload);
        return jsonEncode({if (card != null) 'card': card.toJson(), ...payload});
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
          final notices = await newsSource.notices(six, limit: 10);
          final reports = await newsSource.reports(six, limit: 8);
          final fn = await newsSource.fastNews(limit: 60);
          String? stockName;
          try {
            stockName = (await stockSource.quote(six)).name;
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
          final changes = await newsSource.changes(symbol: six, limit: 10);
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
            final k = await stockSource.klineCached(six, period: 'day', count: 120);
            final allNews = <({String title, String date})>[
              for (final n in notices.items)
                if (asStr(n['title']).isNotEmpty) (title: asStr(n['title']), date: asStr(n['date'])),
              for (final r in reports.items)
                if (asStr(r['title']).isNotEmpty) (title: asStr(r['title']), date: asStr(r['date'])),
              for (final n in related)
                if (asStr(n['title']).isNotEmpty) (title: asStr(n['title']), date: dateOf(asStr(n['time']))),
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
          final card = marketMainlineCard(payload);
          return jsonEncode({if (card != null) 'card': card.toJson(), ...payload});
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
          '★ 返回里带 `card`，板块占比/阶段/中军**已经画在卡片上**。\n'
          '**不要复述卡片里的数字**，只说判断：哪个板块够格当主线、为什么、还缺什么。\n'
          '结论控制在 3 句以内。\n'
          '\n'
          '判断依据（自己心里用，不要逐条抄进回答）：\n'
          '\n'
          '判断「够不够格当主线」，主要看：\n'
          '· 市场整体有没有增量（marketSource.change_pct 明显为正才算放量）\n'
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
          '· match_mode=industry 表示板块成分股接口不可用、按行业口径降级匹配，要如实说明。\n'
          '★ `summary` 末尾还有「主线轮动」一块，这是**跨日比较**，不是当日快照：\n'
          '· 状态只有五种：主线延续 / 轮动观察 / 切换证据增强 / 市场整体影响 / 数据不足。\n'
          '· 「市场整体影响」表示全市场都在放量，**不要**把这种情况说成某条主线独占资金。\n'
          '· 「切换证据增强」也只是证据判断，不是确定性预测，措辞要用「证据显示」而不是「已经切换」。\n'
          '· 「掉出榜单」**不等于资金撤离**——归档只记录每天扫描的前 N 个板块，必须如实说明这一点。\n'
          '· 轮动段落里的「支持证据」和「反对证据」都要引用，不要只挑支持的说。\n'
          '· 归档天数少于 5 天时，结论可信度有限，要明说。\n'
          '· 数据不足时不要硬给结论，直接说「历史归档不足，无法判断轮动」。\n'
          '★ `summary` 最后还有「主线阶段 · 双路径对照」一块。它把两条独立路径摆在一起：\n'
          '· 当日快照（`stage`，单日）：看今天的环比+涨停家数+中军\n'
          '· 跨日比较（`rotation`，多日）：看这几天排名和占比怎么变\n'
          '· 「一致」时两条互相印证，可以放心引用。\n'
          '· 「分歧」时**不是谁错了，是时间跨度不同**。例如当日「加速」但跨日「切换证据增强」，\n'
          '  说明今天在反弹、多日看在走弱。这种时候必须把两个结论和各自依据都写出来，\n'
          '  说明分歧在哪，**不要替用户选一个**。\n'
          '· 「单边有效」时只有一条路径有数据，按 `preference` 的建议采信，并说明另一条为什么没有。\n'
          '· 归档少于 3 天时跨日路径样本太少，以当日快照为主，并明说这一点。',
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
          // 双路径对照：当日快照 vs 跨日比较。只做解释，不产生第三套判定。
          final cross = StageCrossChecker.check(r, rot);
          final crossText = renderStageCrossCheck(cross);
          return jsonEncode({
            'summary': [
              renderMainline(r),
              if (lifeText.isNotEmpty) lifeText,
              rotText,
              if (crossText.isNotEmpty) crossText,
            ].join('\n\n'),
            'detail': r.toJson(),
            if (life.isNotEmpty) 'lifeline': [for (final x in life) x.toJson()],
            'rotation': rot.toJson(),
            if (!cross.isEmpty) 'stage_crosscheck': cross.toJson(),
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
          '★ 返回里带 `card`，涨跌停/连板高度/上涨占比/成交额环比**已经画在卡片上**。\n'
          '**不要复述这些数字**。只给一句阶段判断 + 至多一条理由，40 字以内。\n'
          '\n'
          '判断口径（不要抄进回答）：\n'
          '· 把几组数一起看：涨跌停比、连板高度、上涨占比、成交额环比。\n'
          '· 不要只看指数涨跌：指数涨 2% 但只有 20 家涨停，那是权重拉抬。\n'
          '· 数不出结论就说「数据不支持判断」，不要硬给阶段。',
      execute: (args) async {
        try {
          final errors = <String, String>{};
          final br = await marketSource.breadth();
          if (br.error != null) errors['breadth'] = br.error!;
          final lad = await marketSource.boardLadder();
          if (lad.error != null) errors['board_ladder'] = lad.error!;
          final amt = await marketSource.indexAmount(days: 6);
          if (amt.error != null) errors['amount'] = amt.error!;
          final idx = await marketSource.indices();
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
          final card = marketEmotionCard(payload);
          return jsonEncode({if (card != null) 'card': card.toJson(), ...payload});
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),
  ];
  return {for (final t in tools) t.name: t};
}
