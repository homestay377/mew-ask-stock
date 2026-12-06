/// 图表类工具：当前面板上下文、K 线、切换标的、图上标注。
///
/// 从 `stock_tools.dart` 拆出来的分组，只做文件移动，工具定义逐字未改。
library;

import 'dart:convert';

import '../core/util.dart';
import '../stock/chart_shapes.dart';
import '../stock/data_quality.dart';
import '../stock/shape_store.dart';
import '../stock/numbers.dart';
import '../stock/period_resolver.dart';
import '../stock/chanlun.dart';
import '../stock/stock_bridge.dart';
import '../stock/stock_source.dart';
import 'tool.dart';
import 'stock_tools_common.dart';

Map<String, AppTool> chartToolMap() {
  final tools = [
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
            final m = await stockSource.minuteCached(symbol);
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
          final s = await stockSource.klineCached(symbol, period: period, count: count);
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

          final code = stockSource.normalize(raw);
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
          final series = await stockSource.klineCached(symbol, period: period);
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
            final price = numOf(item['price']);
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
            final price2 = numOf(item['price2']);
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
  ];
  return {for (final t in tools) t.name: t};
}
