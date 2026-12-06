/// 复盘类工具：把结论写进账本，再拿账本反过来校准结论。
///
/// ## 为什么是这两个工具，而不是又一个分析工具
///
/// 现有的 15 个工具都在回答「现在是什么样」。缺的那一环是「上次你说的是什么样，后来怎样了」。
/// 没有这一环，每一次分析都是重新开始，模型永远学不到自己在这只票上准不准。
///
///  - `review_write`：把这一次的方向、关键位、依据落成一条可回验记录。
///  - `review_check`：拿最新 K 线把账本逐条重算，给出命中率与校准建议。
///
/// 两个工具都不新增数据源，也不碰缠论计算——它们只是让已有分析结果可以被追溯。
library;

import 'dart:convert';

import '../core/util.dart';
import '../stock/chanlun.dart';
import '../stock/period_resolver.dart';
import '../stock/review_journal.dart';
import '../stock/review_verify.dart';
import 'stock_tools_common.dart';
import 'tool.dart';

/// 复盘工具集合，由 [buildStockTools] 并入总表。
Map<String, AppTool> reviewToolMap() => <String, AppTool>{'review_write': _reviewWrite, 'review_check': _reviewCheck};

final AppTool _reviewWrite = AppTool(
  name: 'review_write',
  displayName: '记录复盘判断',
  description: '''把**这一次**的结论写成一条可回验的记录，存进本地判断账本。

不是每次聊天都要写。**该写的时候**：
1) 用户明确问你「后面怎么看」「能不能上」「这波到哪」——你给了方向；
2) 你自己在 `stock_brief` / `analyze_chan` 之后下了带方向的结论；
3) 用户说「记一下」「先这样看着」。

**不该写的时候**：纯数据查询（今天涨了多少、有几个涨停）、用户只要事实不要观点、方向你自己也没底。

写进去的每一条，日后都会被 `review_check` 拿真实 K 线逐条打分。所以：
- `basis` 必须写清是哪一条证据支撑这个方向（结构/量价/关键位），不写「感觉会涨」「基本面不错」；
- `invalidation` 是这个判断的生死线，必须写。看多就写在下方，看空就写在上方；
- `target` 可以留空——留空就按到期方向是否兑现来判定，一样有效。

**自相矛盾的记录会被拒收**：看多却把失效位写在观察价上方，等于怎么走都算对，
这种记录进了账本只会污染命中率，工具会直接返回 error。

写入后返回账本条数与这条的记录质量。**不要向用户复述 JSON**，用一句话说「已记下：某标的、看多/看空、失效位 X」，然后继续原来的回答。''',
  parameters: objectSchema(
    <String, dynamic>{
      'symbol': strProp('标的代码或名称；留空用面板当前标的'),
      'direction': strProp('判断方向：bull 看多 / bear 看空 / neutral 观望', enumValues: <String>['bull', 'bear', 'neutral']),
      'basis': strProp('依据摘要（必填）：写清哪一条结构、量价或关键位支撑这个方向，日后要能对照'),
      'period': strProp('周期，默认跟随面板；不传按日线记', enumValues: kAnalysisPeriods),
      'support': <String, dynamic>{
        'type': 'array',
        'items': <String, dynamic>{'type': 'number'},
        'description': '支撑位，可多个（观望判断必须给支撑与压力，否则无法回验区间）',
      },
      'resistance': <String, dynamic>{
        'type': 'array',
        'items': <String, dynamic>{'type': 'number'},
        'description': '压力位，可多个',
      },
      'invalidation': <String, dynamic>{'type': 'number', 'description': '失效位：价格到这里判断即作废。看多写在观察价下方，看空写在上方'},
      'target': <String, dynamic>{'type': 'number', 'description': '目标位，可留空'},
      'horizon': intProp('观察窗口（同周期 K 线根数），默认 5，范围 1–60'),
    },
    required: <String>['direction', 'basis'],
  ),
  promptHint: '这条记录日后会被真实 K 线检验。宁可写得保守、把失效位写清楚，也不要为了好看而模糊表述。',
  execute: (args) async {
    try {
      final symbol = resolveSymbol(args['symbol']);
      if (symbol == null) return jsonEncode(<String, dynamic>{'error': '缺少 symbol，且面板没有正在看的股票'});
      final away = routeAway(symbol);
      if (away != null) return away;
      final pr = resolvePeriod(
        explicit: args['period'],
        panel: panelPeriod(),
        allowed: kAnalysisPeriods,
        toolLabel: 'review_write',
      );
      if (!pr.isOk) return jsonEncode(<String, dynamic>{'error': pr.error});
      final period = pr.value;
      if (period == null) return jsonEncode(<String, dynamic>{'error': '周期解析失败'});

      final s = await stockSource.klineCached(symbol, period: period, count: 60);
      if (s.bars.isEmpty) {
        return jsonEncode(<String, dynamic>{'error': '取不到 $symbol 的 $period K 线，先确认代码或换周期'});
      }
      final last = s.bars.last;
      final entry = ReviewEntry(
        symbol: s.symbol,
        name: s.name,
        period: period,
        direction: ReviewDirection.parse(asStr(args['direction'])),
        observDate: dateOf(last.t),
        observClose: last.c,
        basis: asStr(args['basis']),
        support: _nums(args['support']),
        resistance: _nums(args['resistance']),
        invalidation: asD(args['invalidation']),
        target: asD(args['target']),
        horizon: asInt(args['horizon'], 5).clamp(1, 60).toInt(),
        createdAt: DateTime.now().toIso8601String(),
      );

      final errs = entry.validate();
      if (errs.isNotEmpty) {
        return jsonEncode(<String, dynamic>{'error': errs.join('；'), 'hint': '改掉这些再写：自相矛盾的记录会让命中率失去意义'});
      }

      final written = await ReviewJournal.instance.append(entry);
      final all = await ReviewJournal.instance.all();
      final hasInv = entry.invalidation != null;
      final hasTg = entry.target != null;
      return jsonEncode(<String, dynamic>{
        'written': written,
        'id': entry.id,
        'symbol': entry.symbol,
        'name': entry.name,
        'period': entry.period,
        'direction': entry.direction.code,
        'direction_label': entry.direction.label,
        'observ_date': entry.observDate,
        'observ_close': entry.observClose,
        'invalidation': entry.invalidation,
        'target': entry.target,
        'horizon': entry.horizon,
        'quality': hasInv && hasTg
            ? '完整：失效位与目标位都有，可判成立/失效/到期'
            : (hasInv ? '可判失效：有失效位、无目标位，到期按方向兑现判定' : '偏弱：没有失效位，只能等窗口走完看方向'),
        'ledger_total': all.length,
        if (!written) 'note': '同标的、同周期、同观察日、同方向已有一条，未重复写入',
        'next': '下次复盘调 review_check 用真实 K 线检验这条',
      });
    } catch (e) {
      return jsonEncode(<String, dynamic>{'error': '记录失败：$e'});
    }
  },
);

final AppTool _reviewCheck = AppTool(
  name: 'review_check',
  displayName: '复盘检验账本',
  description: '''拿最新 K 线把账本里的判断逐条重算，回答「之前说的成不成立」。

输出两块：
1) `items`：逐条结论。每条带 `outcome`（hit 成立 / miss 失效 / expired 到期未达 / pending 待验）、
   `mfe` / `mae`（窗口内顺向最大涨幅、逆向最大回撤，百分比）、`bars_to_hit`（几根内兑现）、
   `event_date` 与 `event_price`（哪一天、在哪个价位触及的）。这些都是拿 K 线能复算的事实。
2) `stats` + `calibration`：命中率与一句校准话。
3) `pending`：还没走完观察窗口的记录清单，带 `bars_left`（还剩几根）。
   用户问「还有什么没验」「哪些还不能下结论」时，直接念这份清单。

**判定口径（必须原样转述给用户，不要自己改）**：
- 先看失效位再看目标位；同一根 K 线两端都碰到，按失效算（日线看不出先后，不给自己刷胜率）；
- 观察窗口没走完的记 `pending`，不判输赢；
- 「到期未达」不进命中率分母——它既没证明也没否定判断；
- 没有目标位的记录，到期涨跌在 ±1% 以内也算「到期未达」。

**怎么用**：用户问「最近看得准不准」「上次那个判断怎么样了」「复盘一下」时调它。
拿到结果后**先把命中率说出来**，再挑 1–2 条最典型的展开，不要逐条念 JSON。
如果 `calibration` 显示命中率偏低，后面给方向时必须明显放软，不要继续高确信表达。''',
  parameters: objectSchema(<String, dynamic>{
    'symbol': strProp('只看某只标的；留空看全部'),
    'lookback': intProp('回看最近多少条，默认 20，上限 50'),
  }),
  promptHint: '这里的数字是给模型自查用的：先看命中率，再决定这次该用多强的语气。',
  execute: (args) async {
    try {
      final raw = asStr(args['symbol']).trim();
      final String? filter;
      if (raw.isEmpty) {
        filter = null;
      } else {
        try {
          filter = stockSource.normalize(raw);
        } catch (_) {
          return jsonEncode(<String, dynamic>{'error': '标的「$raw」无法识别，换用 6 位代码'});
        }
      }
      final lookback = asInt(args['lookback'], 20).clamp(1, 50).toInt();
      final entries = await ReviewJournal.instance.recent(limit: lookback, symbol: filter);
      if (entries.isEmpty) {
        return jsonEncode(<String, dynamic>{
          'as_of': todayStr(),
          'scope': filter ?? '全部',
          'total': 0,
          'stats': _statsJson(ReviewStats.of(const <VerifyResult>[])),
          'calibration': calibrate(ReviewStats.of(const <VerifyResult>[])),
          'items': const <Object>[],
          'pending': const <Object>[],
        });
      }

      final results = <VerifyResult>[];
      for (final e in entries) {
        final bars = await _barsOf(e.symbol, e.period);
        if (bars.isEmpty) {
          results.add(
            VerifyResult(
              entry: e,
              outcome: ReviewOutcome.pending,
              mfe: 0,
              mae: 0,
              barsSeen: 0,
              note: '取不到 ${e.period} K 线，本条待验',
            ),
          );
          continue;
        }
        results.add(verifyEntry(e, bars));
      }

      // 最新判断排在前面：用户最关心的是「昨天说的那条」。
      results.sort((a, b) => b.entry.observDate.compareTo(a.entry.observDate));
      final stats = ReviewStats.of(results);
      return jsonEncode(<String, dynamic>{
        'as_of': todayStr(),
        'scope': filter ?? '全部',
        'total': results.length,
        'stats': _statsJson(stats),
        'calibration': calibrate(stats),
        'items': <Object>[for (final r in results) _itemJson(r)],
        'pending': <Object>[
          for (final r in results)
            if (r.outcome == ReviewOutcome.pending) _pendingJson(r),
        ],
      });
    } catch (e) {
      return jsonEncode(<String, dynamic>{'error': '复盘失败：$e'});
    }
  },
);

/// 取某一周期的 K 线；取不到就返回空表。
///
/// 回验是**整本账逐条重算**，一只票的源挂了不该让整个复盘查不出来，
/// 所以这里把异常收敛成空表，由调用方记成「待验」。
Future<List<Bar>> _barsOf(String symbol, String period) async {
  try {
    final s = await stockSource.klineCached(symbol, period: period, count: 250);
    return s.bars;
  } catch (_) {
    return const <Bar>[];
  }
}

Map<String, dynamic> _itemJson(VerifyResult r) => <String, dynamic>{
  'id': r.entry.id,
  'symbol': r.entry.symbol,
  'name': r.entry.name,
  'period': r.entry.period,
  'direction': r.entry.direction.label,
  'observ_date': r.entry.observDate,
  'observ_close': r.entry.observClose,
  'invalidation': r.entry.invalidation,
  'target': r.entry.target,
  'horizon': r.entry.horizon,
  'outcome': r.outcome.code,
  'outcome_label': r.outcome.label,
  'mfe_pct': double.parse(r.mfe.toStringAsFixed(2)),
  'mae_pct': double.parse(r.mae.toStringAsFixed(2)),
  'bars_seen': r.barsSeen,
  'bars_to_hit': r.barsToHit,
  'event_date': r.hitDate ?? r.failDate,
  'event_price': r.hitPrice ?? r.failPrice,
  'note': r.note,
  'basis': r.entry.basis,
};

/// 待验记录：只写「哪条还没走完、还剩几根、界限在哪」，不带任何倾向。
Map<String, dynamic> _pendingJson(VerifyResult r) {
  final left = r.entry.horizon - r.barsSeen;
  return <String, dynamic>{
    'id': r.entry.id,
    'symbol': r.entry.symbol,
    'name': r.entry.name,
    'direction': r.entry.direction.label,
    'period': r.entry.period,
    'observ_date': r.entry.observDate,
    'observ_close': r.entry.observClose,
    'horizon': r.entry.horizon,
    'bars_seen': r.barsSeen,
    'bars_left': left < 0 ? 0 : left,
    'invalidation': r.entry.invalidation,
    'target': r.entry.target,
    'mfe_pct': double.parse(r.mfe.toStringAsFixed(2)),
    'mae_pct': double.parse(r.mae.toStringAsFixed(2)),
    'note': r.note,
  };
}

Map<String, dynamic> _statsJson(ReviewStats s) => <String, dynamic>{
  'total': s.total,
  'decided': s.decided,
  'hits': s.hits,
  'misses': s.misses,
  'expired': s.expired,
  'pending': s.pending,
  'hit_rate_pct': double.parse(s.hitRate.toStringAsFixed(1)),
  'avg_mfe_pct': double.parse(s.avgMfe.toStringAsFixed(2)),
  'avg_mae_pct': double.parse(s.avgMae.toStringAsFixed(2)),
  'avg_bars_to_hit': double.parse(s.avgBarsToHit.toStringAsFixed(1)),
};

/// 宽容取一组数字：单个数字也收，非数字直接丢。
List<double> _nums(Object? v) {
  if (v is List) {
    final out = <double>[];
    for (final e in v) {
      final d = asD(e);
      if (d != null) out.add(d);
    }
    return out;
  }
  final d = asD(v);
  return d == null ? const <double>[] : <double>[d];
}
