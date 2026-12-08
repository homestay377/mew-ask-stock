/// 持仓与预警类工具：把「我的账户」接进对话。
///
/// 与另外三组的分工：
///
/// ```
/// stock_tools_market.dart   市场类：指数/板块/涨停/两融/龙虎榜/主线/情绪
/// stock_tools_chart.dart    图表类：面板上下文/K线/切标的/图上标注
/// stock_tools_stock.dart    个股类：缠论/快照/多级别/基本面/扫描/回测/六层全景
/// stock_tools_position.dart 持仓类：台账读写、按成本复核结构、预警管理、交易日
/// ```
///
/// ## 这组工具的一条硬规矩
///
/// **只报事实，不给买卖建议**。台账返回的是成本、盈亏、结构位置；
/// 「该不该卖」由模型结合缠论结构去说，工具本身不输出结论。
/// 这和 `buy_opportunity.dart` 开头「分数不进正文」是同一个克制。
library;

import 'dart:convert';

import '../stock/stock_alert.dart';
import '../stock/stock_ledger.dart';
import '../stock/stock_source.dart';
import '../stock/trading_calendar.dart';
import 'stock_tools_common.dart';
import 'tool.dart';

/// 构造持仓与预警工具集。
Map<String, AppTool> positionToolMap() {
  final tools = [
    AppTool(
      name: 'ledger_view',
      displayName: '持仓台账',
      description: '''查看持仓台账与组合汇总。

返回每只持仓的：代码、名称、成本价（加权平均）、持股数、现价、浮动盈亏（额+率）、
已实现盈亏（做 T 累加的部分）、市值；以及组合层面的总成本、总市值、总浮盈、
最大单一持仓占比。

传 code 只看一只；不传看全部。refresh=true 时先联网刷新现价（较慢，但盈亏是当天的）。

**没有现价时盈亏是 null，不是 0**——返回里会带 note 说明，不要把它当成不赚不亏。''',
      parameters: objectSchema({
        'code': strProp('只查这一只（6 位代码）。不传则看全部'),
        'refresh': boolProp('是否先联网刷新现价，默认 true'),
      }),
      promptHint:
          '这是用户的**真实持仓**，不是模拟盘。引用数字时原样照抄，不要四舍五入、不要估算。\n'
          '盈亏为 null 时说明还没刷新到现价，**不要说成「不赚不亏」**。\n'
          '台账只提供事实：成本、盈亏、市值。**不要据此直接给出「该卖」的结论**——\n'
          '要判断该不该动，必须再用 analyze_chan 或 stock_levels 看结构。',
      execute: (args) async {
        try {
          final ledger = StockLedger.instance;
          await ledger.load();
          if (ledger.positions.isEmpty && ledger.closed.isEmpty) {
            return jsonEncode({
              'empty': true,
              'note': '台账还是空的。要记账用 ledger_open（建仓/加仓）、ledger_reduce（减仓）、ledger_close（清仓）',
            });
          }

          final want = '${args['code'] ?? ''}'.trim();
          final refresh = args['refresh'] != false;

          // 刷新现价：只刷需要的那几只，一只失败不影响其他
          if (refresh) {
            final codes = want.isEmpty
                ? [for (final p in ledger.positions) p.code]
                : [if (RegExp(r'^\d{6}$').hasMatch(want)) want];
            if (codes.isNotEmpty) {
              final prices = <String, double>{};
              final errors = <String, String>{};
              for (final c in codes) {
                try {
                  final q = await sharedStockSource.quote(c);
                  if (q.price > 0) prices[c] = q.price;
                } catch (e) {
                  errors[c] = '$e';
                }
              }
              if (prices.isNotEmpty) await ledger.refreshPrices(prices);
              if (errors.isNotEmpty) {
                // 刷新失败要说出来，否则用户以为盈亏是实时的
                return jsonEncode({
                  'error': '现价刷新失败，以下标的的盈亏可能是旧值：${errors.keys.join("、")}',
                  'detail': errors,
                });
              }
            }
          }

          if (want.isNotEmpty) {
            final p = ledger.positions.where((e) => e.code == want).firstOrNull;
            if (p == null) {
              final c = ledger.closed.where((e) => e.code == want).firstOrNull;
              if (c != null) {
                return jsonEncode({
                  'closed': true,
                  'code': c.code,
                  'name': c.name,
                  'note': '这只已经清仓了，不在持仓里',
                  'closed_record': c.toJson(),
                });
              }
              return jsonEncode({'error': '台账里没有 $want'});
            }
            return jsonEncode({'position': _posJson(p)});
          }

          return jsonEncode({
            'summary': ledger.summary(),
            'positions': [for (final p in ledger.positions) _posJson(p)],
            'closed_count': ledger.closed.length,
          });
        } catch (e) {
          return jsonEncode({'error': '读台账失败：$e'});
        }
      },
    ),

    AppTool(
      name: 'ledger_open',
      displayName: '建仓/加仓',
      description: '''记一笔买入。同一代码已有持仓时按成交量**加权平均**合并成本。

price 是每股成交价，quantity 是正整数股数。code 必须是 6 位数字带前导零。

这是记账，不是下单——不会向任何券商发送委托。''',
      parameters: objectSchema(
        {
          'code': strProp('6 位代码，如 000001'),
          'price': {'type': 'number', 'description': '成交价（元/股）'},
          'quantity': intProp('成交股数（正整数）'),
          'name': strProp('股票名称，可选。不传则用代码'),
        },
        required: ['code', 'price', 'quantity'],
      ),
      promptHint:
          '记账前先跟用户确认代码、价格、股数三个数都对——记错了要改很麻烦。\n'
          '**不要自己编价格**：用户没说成交价就问，或从 stock_quote 取现价并明确告诉用户「按现价 X 记的」。\n'
          '同一只票第二次买入会自动加权平均成本，不需要先减仓再建仓。',
      execute: (args) async {
        final code = '${args['code'] ?? ''}'.trim();
        final price = numOf(args['price']);
        final qty = args['quantity'];
        if (price == null) return jsonEncode({'error': 'price 必须是数字'});
        if (qty is! int) return jsonEncode({'error': 'quantity 必须是整数股数'});
        final r = await StockLedger.instance.open(
          code: code,
          price: price,
          quantity: qty,
          name: '${args['name'] ?? ''}'.trim().isEmpty
              ? null
              : '${args['name']}'.trim(),
        );
        return jsonEncode(r.toJson());
      },
    ),

    AppTool(
      name: 'ledger_reduce',
      displayName: '减仓',
      description: '''卖出部分持股（做 T 的高抛）。

**成本均价不变**，这一笔的盈亏累加到「已实现盈亏」上——这样低价买回之后，
这轮 T 到底赚没赚一眼可见。卖光时自动写一条清仓记录。''',
      parameters: objectSchema(
        {
          'code': strProp('6 位代码'),
          'price': {'type': 'number', 'description': '卖出价（元/股）'},
          'quantity': intProp('卖出股数（不能超过持有数）'),
        },
        required: ['code', 'price', 'quantity'],
      ),
      promptHint: '减仓不改变成本均价，这是刻意的口径：做 T 的收益要能单独看见，不能摊进成本里。',
      execute: (args) async {
        final code = '${args['code'] ?? ''}'.trim();
        final price = numOf(args['price']);
        final qty = args['quantity'];
        if (price == null) return jsonEncode({'error': 'price 必须是数字'});
        if (qty is! int) return jsonEncode({'error': 'quantity 必须是整数股数'});
        final r = await StockLedger.instance.reduce(
          code: code,
          price: price,
          quantity: qty,
        );
        return jsonEncode(r.toJson());
      },
    ),

    AppTool(
      name: 'ledger_close',
      displayName: '清仓',
      description: '''清仓一只股票。收益 = (清仓价 − 成本) × 股数 + 之前做 T 的已实现盈亏。

记录会移到历史里（不删除），保留成本、清仓价、持有天数、盈亏率，供复盘使用。''',
      parameters: objectSchema(
        {
          'code': strProp('6 位代码'),
          'close_price': {'type': 'number', 'description': '清仓价（元/股）'},
        },
        required: ['code', 'close_price'],
      ),
      promptHint: '清仓是**不可逆**的记录动作，执行前必须跟用户确认代码和价格。',
      execute: (args) async {
        final code = '${args['code'] ?? ''}'.trim();
        final price = numOf(args['close_price']);
        if (price == null) return jsonEncode({'error': 'close_price 必须是数字'});
        final r = await StockLedger.instance.close(
          code: code,
          closePrice: price,
        );
        return jsonEncode(r.toJson());
      },
    ),

    AppTool(
      name: 'ledger_review',
      displayName: '交易复盘',
      description: '''已清仓交易的复盘统计：清仓笔数、胜率、总已实现盈亏、平均收益率、
平均持有天数、最好与最差的一笔。

样本少于 10 笔时会明确标注「胜率还不具备统计意义」。''',
      parameters: objectSchema({}),
      promptHint:
          '样本不足 10 笔时，**不要**把胜率当成结论讲，要明确说「样本太少，还不能说明问题」。\n'
          '复盘是事后统计，不含任何预测。',
      execute: (args) async {
        await StockLedger.instance.load();
        return jsonEncode(StockLedger.instance.review());
      },
    ),

    AppTool(
      name: 'session_status',
      displayName: '交易时段',
      description: '''判断现在是不是交易时段，以及最近一个已收盘交易日是哪天。

返回：状态（盘中/午休/盘前/已收盘/休市/未知）、市场日期、是否交易日、判定依据。

交易日集合来自上证指数日线的日期序列反推，**不依赖内置节假日表**（表会过期）。
判不出来时返回 unknown 并写明原因——这时不要假设「在盘中」。''',
      parameters: objectSchema({
        'quote_time': strProp('行情自带的时间戳（可选）。传了就按这份行情判断它是哪天的，比按手机当前时间更准'),
      }),
      promptHint:
          '回答「今天怎么样」之前先确认这个工具的结果。状态是「休市」时，行情是上一个交易日的，\n'
          '**必须明确告诉用户「今天是休市，以下是最新交易日 X 的数据」**，不能把这些数字说成今天的。\n'
          '状态是 unknown 时，如实说判不出来，不要猜。',
      execute: (args) async {
        final qt = '${args['quote_time'] ?? ''}'.trim();
        final DaySession ds = qt.isEmpty
            ? await TradingCalendar.nowSession()
            : await TradingCalendar.sessionOfQuote(qt);
        final last = await TradingCalendar.lastClosedDate();
        return jsonEncode({...ds.toJson(), 'last_closed_date': last});
      },
    ),

    AppTool(
      name: 'alert_manage',
      displayName: '预警管理',
      description: '''管理价格预警规则。action 取值：

- `list`：列出全部规则（按股票分组）
- `add`：加一条。需要 code、kind、threshold
- `remove`：删一条。需要 id
- `remove_code`：删掉某只股票的全部规则。需要 code
- `clear`：清空全部

kind 可选：price_above（上穿价）、price_below（下穿价）、break_cost_up（突破成本）、
break_cost_down（跌破成本）、gain_above（涨幅达%）、loss_below（跌幅达%）、
near_limit_up（距涨停%内）、near_limit_down（距跌停%内）。

成本类（break_cost_*）的 threshold 忽略，自动取台账里的成本价。''',
      parameters: objectSchema(
        {
          'action': strProp(
            '操作',
            enumValues: ['list', 'add', 'remove', 'remove_code', 'clear'],
          ),
          'code': strProp('6 位代码（add / remove_code 需要）'),
          'kind': strProp(
            '预警类型（add 需要）',
            enumValues: [
              'price_above',
              'price_below',
              'break_cost_up',
              'break_cost_down',
              'gain_above',
              'loss_below',
              'near_limit_up',
              'near_limit_down',
            ],
          ),
          'threshold': {'type': 'number', 'description': '阈值（add 需要，成本类忽略）'},
          'name': strProp('股票名称，可选'),
          'id': strProp('规则 id（remove 需要）'),
        },
        required: ['action'],
      ),
      promptHint:
          '加预警前先确认阈值有意义（比如失效价来自 stock_levels 的真实数字，不是随便填一个）。\n'
          '规则**没有「停用」一说**：存在即评估，删除就是停用。不要跟用户说有开关。\n'
          '每交易日每规则只提示一次，触发过就不再重复——这是刻意的，避免阈值附近震荡刷屏。',
      execute: (args) async {
        final engine = AlertEngine.instance;
        await engine.load();
        final action = '${args['action'] ?? 'list'}'.trim();

        switch (action) {
          case 'list':
            final grouped = engine.byCode;
            return jsonEncode({
              'enabled': engine.enabled,
              'total': engine.rules.length,
              'by_code': {
                for (final e in grouped.entries)
                  e.key: {
                    'name': e.value.first.name,
                    'rules': [
                      for (final r in e.value)
                        {
                          'id': r.id,
                          'kind': r.kind.id,
                          'label': r.kind.label,
                          'threshold': r.threshold,
                          'desc': r.describe(),
                        },
                    ],
                  },
              },
              if (engine.rules.isEmpty) 'note': '还没有任何预警规则',
            });

          case 'add':
            final code = '${args['code'] ?? ''}'.trim();
            if (!RegExp(r'^\d{6}$').hasMatch(code)) {
              return jsonEncode({'error': 'code 必须是 6 位数字（带前导零）'});
            }
            final kind = AlertKind.byId('${args['kind'] ?? ''}');
            if (kind == null) {
              return jsonEncode({'error': 'kind 不认识，见工具说明里的可选值'});
            }
            var th = numOf(args['threshold']) ?? 0.0;
            // 成本类：threshold 忽略，但为了 id 稳定取 0
            if (kind.needsCost) th = 0;
            if (!kind.needsCost && th <= 0) {
              return jsonEncode({'error': '${kind.label} 需要大于 0 的 threshold'});
            }
            // 成本类规则必须有持仓，否则永远评估不了
            if (kind.needsCost) {
              final ledger = StockLedger.instance;
              await ledger.load();
              if (!ledger.positions.any((p) => p.code == code)) {
                return jsonEncode({
                  'error': '台账里没有 $code，成本类预警无法评估。先用 ledger_open 记账',
                });
              }
            }
            final rule = AlertRule(
              id: AlertRule.makeId(code, kind, th),
              code: code,
              name: '${args['name'] ?? ''}'.trim().isEmpty
                  ? code
                  : '${args['name']}'.trim(),
              kind: kind,
              threshold: th,
              createdAt: DateTime.now().toIso8601String(),
            );
            final added = await engine.add(rule);
            return jsonEncode({
              'ok': true,
              'added': added,
              'id': rule.id,
              'desc': rule.describe(),
              if (!added) 'note': '这条规则已经存在，没有重复添加',
            });

          case 'remove':
            final id = '${args['id'] ?? ''}'.trim();
            if (id.isEmpty) return jsonEncode({'error': '需要 id'});
            final ok = await engine.remove(id);
            return jsonEncode({'ok': ok, if (!ok) 'error': '没有这条规则：$id'});

          case 'remove_code':
            final code = '${args['code'] ?? ''}'.trim();
            final n = await engine.removeByCode(code);
            return jsonEncode({'ok': true, 'removed': n});

          case 'clear':
            await engine.clearAll();
            return jsonEncode({'ok': true, 'note': '已清空全部预警规则'});

          default:
            return jsonEncode({'error': 'action 不认识：$action'});
        }
      },
    ),
  ];

  return {for (final t in tools) t.name: t};
}

Map<String, dynamic> _posJson(Position p) => {
  'code': p.code,
  'name': p.name,
  'cost': p.cost,
  'quantity': p.quantity,
  if (p.lastPrice != null) 'last_price': p.lastPrice,
  if (p.unrealizedPnl != null) 'unrealized_pnl': p.unrealizedPnl,
  if (p.unrealizedPct != null) 'unrealized_pct': p.unrealizedPct,
  if (p.marketValue != null) 'market_value': p.marketValue,
  if (p.realizedPnl != 0) 'realized_pnl': p.realizedPnl,
  if (p.openedAt.isNotEmpty) 'opened_at': p.openedAt,
};
