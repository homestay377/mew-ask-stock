/// 个股类工具：缠论分析、快照、多级别、基本面、扫描、回测、六层全景。
///
/// 从 `stock_tools.dart` 拆出来的分组，只做文件移动，工具定义逐字未改。
library;

import 'dart:convert';

import '../core/util.dart';
import '../stock/chanlun.dart';
import '../stock/data_quality.dart';
import '../stock/company_profile.dart';
import '../stock/mainline.dart';
import '../stock/backtest.dart';
import '../stock/ma_analysis.dart';
import '../stock/price_levels.dart';
import '../stock/research_note.dart';
import '../stock/price_action.dart';
import '../stock/volume_divergence.dart';
import '../stock/key_level_rejection.dart';
import '../stock/news_signal.dart';
import '../stock/layers_matrix.dart';
import '../stock/report_card.dart';
import '../stock/signal_review.dart';
import '../stock/watchlist_store.dart';
import '../stock/chan_cache.dart';
import '../stock/stock_analyzer.dart';
import '../stock/numbers.dart';
import '../stock/period_resolver.dart';
import '../stock/stock_fundamental.dart';
import '../stock/route_table.dart';
import '../stock/stock_source.dart';
import 'tool.dart';
import 'stock_tools_common.dart';

Map<String, AppTool> stockToolMap() {
  final tools = [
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
        'with_history': boolProp(
          '同时与上次分析比较（结构/位置/条件是否触发），默认 false。'
          '第一次分析没有历史，会如实说明',
        ),
      }),
      promptHint:
          '★ 这个工具的返回里带 `card`，界面已经把它画成卡片（现价/结构/中枢/背驰/买卖点/'
          '价位/操作建议都在卡上）。所以**不要复述卡片里的数字**：\n'
          '· 你要说的只有一句结论（60 字以内）和至多 3 条补充（矛盾点、需要人工核对的地方）。\n'
          '· 不要写「## 结论」「## 图表证据」「## 关键位置」这类分段标题——卡片就是那些段。\n'
          '· 不要把中枢区间、均线数值、六层事实再抄一遍，用户已经在卡上看到了。\n'
          '· 只有在卡片**没有**某块、而那块又确实影响结论时，才用一句话点出来。\n'
          '\n'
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
          '5.7) `price_levels`：支撑/压力清单，每个价位都带 basis（从哪来、怎么算）。'
          '**这是已经组装好的表，不要再自己从 K 线里找支撑压力**。\n'
          '· `resistances` / `supports` / `pivots` 已按现价分好档，且按远近排序；\n'
          '· `strong=true` 表示 ≥2 个独立来源（中枢/均线/形态/前高低/成交密集）指向同一位置；\n'
          '· 强度只表示「几个依据重合」，**不代表价格一定在此转向**，不要说成「铁底」「必破」；\n'
          '· 引用时带上 basis 里的来源与数字，用户要能回图核对；\n'
          '· `notes` 里会说明缺哪类依据（例如没有中枢），如实转述，不要补一个整数关口。\n'
          '5.8) `history_diff`（仅 with_history=true 时出现）：与**上次分析**的事实比较。\n'
          '· 五类：`triggered`（条件已触发）/`strengthened`（强化）/`weakened`（削弱）/`new_uncertainty`（新增不确定）/`unchanged`（未变）；\n'
          '· `triggered` 里带【成立】【失效】【达标】，按**收盘价**判定，盘中价不算；\n'
          '· `has_change=false` 时明说「无实质变化」，不要编造变化；\n'
          '· `history_note` 说明为什么没比较（第一次分析 / 周期不同），如实转述；\n'
          '· 这是**事实快照的差异**，不是买卖建议，不要说成「上次说对了/错了」。\n'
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
          final az = await stockAnalyzer();
          // 走缓存：面板刚分析过同一只就直接命中，两边算的是同一份结果。
          final r = await az.analyze(symbol, period: period, useCache: true);
          final ma = MaAnalyzer.analyze(r.series.bars);
          final maText = renderMa(ma);
          // 支撑/压力清单：把中枢/均线/形态/前高低组装成一张可核对的表。
          final levels = PriceLevelBuilder.build(
            bars: r.series.bars,
            analysis: r.analysis,
            ma: ma,
            patterns: r.patterns,
          );
          final levelsText = renderPriceLevels(levels);

          // 与上次比较：只在 with_history=true 时读档案。
          // 读档案是本地文件操作，不产生网络请求，所以默认也可以开；
          // 但默认关是为了不给第一次使用的用户塞一句「没有历史」。
          String? historyText;
          Map<String, dynamic>? historyJson;
          String? historyNote;
          if (args['with_history'] == true) {
            final prev = await ResearchStore.latest(r.series.symbol);
            if (prev == null) {
              historyNote = '这是第一次分析 ${r.series.name}，没有可比较的历史';
            } else if (prev.period != r.series.period) {
              // 周期不同不能比：日线的结构和周线的结构不是一个东西
              historyNote =
                  '上次分析的是${periodLabel(prev.period)}（${prev.dataAsOf}），'
                  '本次是${periodLabel(r.series.period)}，周期不同不做比较';
            } else {
              final cur = ResearchStore.fromAnalysis(series: r.series, analysis: r.analysis, plan: r.plan);
              final d = ResearchStore.diff(prev, cur);
              historyText = renderNoteDiff(d);
              historyJson = d.toJson();
              // 写入本次档案：只在成功比较后写，避免第一次就写脏
              await ResearchStore.append(cur);
            }
          }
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
            if (levelsText.isNotEmpty) levelsText,
            ?historyText,
            if (volDivText.isNotEmpty) volDivText,
            if (paText.isNotEmpty) paText,
            if (rejText.isNotEmpty) rejText,
            if (maRejText.isNotEmpty) maRejText,
            if (reviewText.isNotEmpty) reviewText,
          ];
          final payload = <String, dynamic>{
            // 这是**核对用**的拼接文本，不是给人读的报告：
            // 卡片（`card`）才是呈现层。保留它是因为模型有时需要引用某一行的原文。
            'summary': blocks.join('\n\n'),
            'summary_note': '这段是给核对用的拼接原文，界面已用 card 呈现，不要整段复述',
            'detail': {
              ...r.toJson(),
              'ma': ma.toJson(),
              if (!levels.isEmpty) 'price_levels': levels.toJson(),
              'history_diff': ?historyJson,
              'history_note': ?historyNote,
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
              final f = await stockSource.fundamental(symbol);
              final cp = await companyProfileSource.full(symbol);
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
              final notices = await newsSource.notices(six, limit: 5);
              final reports = await newsSource.reports(six, limit: 3);
              final fn = await newsSource.fastNews(limit: 60);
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
          // 卡片：把已算好的 detail 摆进槽位，供界面直接渲染。
          //
          // ★ 必须放在 payload **最前面**：发往模型的工具结果超过 12000 字符会被
          //   裁到前 9000（见 `tool_output_clip.dart`），JSON 末尾的字段必被砍掉。
          //   卡片排最后曾导致「界面上有卡片、模型却看不到」——模型只能照抄 summary 长文。
          final card = ReportCardAssembler.fromDetail(
            detail: payload['detail'] as Map<String, dynamic>,
            plan: r.plan.toJson(),
            priceLevels: levels.toJson(),
          );
          final ordered = <String, dynamic>{
            if (!card.isEmpty) 'card': card.toJson(),
            ...payload,
          };
          return jsonEncode(ordered);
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
          final q = await stockSource.quote(symbol);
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
            'as_of': fmtStamp14(q.time),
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

          final az = await stockAnalyzer();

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
          final f = await stockSource.fundamental(symbol);
          final cp = await companyProfileSource.full(symbol);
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

          final az = await stockAnalyzer();
          // 全部并行。单只失败不影响其他。
          // 20 只 × 2 请求 = 40 个并发，容易被限流。按股票分批，一次 6 只。
          final rows = await mapLimit(
            symbols,
            6,
            (String sym) =>
                Future.wait([
                  stockSource.quoteCached(sym).then<Quote?>((q) => q).catchError((Object _) => null),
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
          final f = await stockFormula();
          final s = await stockSource.klineCached(symbol, period: 'day', count: 800);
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
          '★ 返回里带 `card`，六层矩阵与消息三栏已经画在卡片上。'
          '**不要把这些事实再复述一遍**——只说一句结论 + 至多 3 条补充。\n'
          '\n'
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
          final today = todayStr();
          // 日线 bars 留给消息面「钱投票」配对用；chan 块失败时为空。
          List<Bar>? dayBars;

          // ---- 0/1 市场与板块 ----
          try {
            final ml = await MainlineScanner.scan(topSectors: 8);
            out['market'] = ml.market;
            out['sectors_top'] = [for (final s in ml.sectors.take(5)) s.toJson()];

            // 市场层
            final amt = r2(asD(ml.market['amount_yi']));
            final prev = r2(asD(ml.market['prev_amount_yi']));
            final chg = r2(asD(ml.market['change_pct']));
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
            final az = await stockAnalyzer();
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
              final f = await stockSource.fundamental(symbol);
              final cp = await companyProfileSource.full(symbol);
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
              final notices = await newsSource.notices(six, limit: 5);
              final reports = await newsSource.reports(six, limit: 3);
              final fn = await newsSource.fastNews(limit: 60);
              String? nm;
              try {
                nm = (await stockSource.quote(six)).name;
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
                    if (asStr(n['title']).isNotEmpty) (title: asStr(n['title']), date: dateOf(asStr(n['time']))),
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

          // 卡片：六层 + 缠论结构 + 消息三栏，全部取已算好的结果。
          // 只增不改——matrix / layers / chan / news_triage 等旧字段原样保留。
          final cardDetail = <String, dynamic>{'symbol': six, 'period': period};
          final ch = out['chan'];
          if (ch is Map) {
            cardDetail['structure_type'] = ch['structure_type'];
            cardDetail['position'] = ch['position'];
            cardDetail['boxes'] = ch['boxes'];
            cardDetail['divergences'] = ch['divergences'];
            cardDetail['points'] = ch['points'];
            if (ch['last'] is Map) cardDetail['last'] = ch['last'];
            if (ch['data'] is Map) cardDetail['data'] = ch['data'];
            if (ch['name'] != null) cardDetail['name'] = ch['name'];
          }
          final card = ReportCardAssembler.fromDetail(
            detail: cardDetail,
            layers: (out['layers'] as List?)?.cast<Map<String, dynamic>>(),
            newsTriage: out['news_triage'] is Map ? (out['news_triage'] as Map).cast<String, dynamic>() : null,
          );

          if (errors.isNotEmpty) out['errors'] = errors;
          // ★ 卡片放最前：模型拿到的工具结果会被裁到前 9000 字符，末尾字段必丢。
          return jsonEncode({if (!card.isEmpty) 'card': card.toJson(), ...out});
        } catch (e) {
          return jsonEncode({'error': '$e'});
        }
      },
    ),
  ];
  return {for (final t in tools) t.name: t};
}
