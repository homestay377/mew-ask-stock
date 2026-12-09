/// 价格预警：让「等它跌破 68.20」这件事不用人盯着。
///
/// ## 解决什么问题
///
/// 缠论给出的是**条件**：三买触发价 71.74、失效价 68.20。但这些条件只在
/// 用户主动问一句的时候被检查一次。真正需要知道的是「它什么时候到了」——
/// 而那通常发生在用户没看手机的时候。
///
/// ## 五条纪律（全部来自踩坑）
///
///  1. **每交易日每规则只提示一次。** 触发过就不再重复，即使价格回落再涨回来。
///     否则一只股票在阈值附近震荡，一上午能刷几十条。
///  2. **休市/节假日不评估。** 按 [TradingCalendar] 判定，且要求
///     「报价日 == 该市场本地当日」——休市时报价停在上一个交易日，
///     条件可能恒真，不跳过就会每逢节假日误报一次。
///  3. **缺数据宁可不报。** 没有时间戳、没有现价、成本缺失（已清仓）一律跳过。
///     误报的代价远大于漏报：漏报是没提醒，误报是让人做出错误决定。
///  4. **规则没有「停用」一说。** 存在即评估，删除就是停用。
///     加一个「启用/停用」开关，就会出现「看得见却永远不响」的规则。
///  5. **状态与规则分文件落盘。** 评估循环高频读写「今天提示过没有」，
///     不该每次都重写整份规则、搅动用户的配置。
///
/// ## 落盘
///
///  - 规则：`support/stock/alerts.json`
///  - 状态：`support/stock/alerts.state.json`（只存「哪条规则在哪个交易日提示过」）
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'numbers.dart';
import 'trading_calendar.dart';

/// 预警条件类型。
///
/// 每一种都是**可复算**的：给定现价与参照价，结果唯一。
enum AlertKind {
  /// 现价上穿阈值。
  priceAbove('price_above', '现价上穿'),

  /// 现价下穿阈值。
  priceBelow('price_below', '现价下穿'),

  /// 突破持仓成本价（盈利）。
  breakCostUp('break_cost_up', '突破成本'),

  /// 跌破持仓成本价（亏损）。
  breakCostDown('break_cost_down', '跌破成本'),

  /// 涨幅达到（%）。
  gainAbove('gain_above', '涨幅达标'),

  /// 跌幅达到（%）。
  lossBelow('loss_below', '跌幅达标'),

  /// 接近涨停（距离涨停价 N% 以内）。
  nearLimitUp('near_limit_up', '接近涨停'),

  /// 接近跌停。
  nearLimitDown('near_limit_down', '接近跌停');

  const AlertKind(this.id, this.label);

  final String id;
  final String label;

  static AlertKind? byId(String id) {
    for (final k in AlertKind.values) {
      if (k.id == id) return k;
    }
    return null;
  }

  /// 这一类是否需要持仓成本。
  bool get needsCost =>
      this == AlertKind.breakCostUp || this == AlertKind.breakCostDown;

  /// 这一类是否需要昨收（算涨跌幅）。
  bool get needsPrevClose =>
      this == AlertKind.gainAbove ||
      this == AlertKind.lossBelow ||
      this == AlertKind.nearLimitUp ||
      this == AlertKind.nearLimitDown;
}

/// 一条预警规则。
class AlertRule {
  AlertRule({
    required this.id,
    required this.code,
    required this.name,
    required this.kind,
    required this.threshold,
    this.note,
    this.createdAt,
  });

  /// 规则 id。由代码 + 类型 + 阈值生成，保证同一条规则不会重复添加。
  final String id;

  /// 6 位代码。
  final String code;
  String name;

  final AlertKind kind;

  /// 阈值。`priceAbove/Below` 是价格，`gainAbove/lossBelow` 是百分比，
  /// `nearLimitUp/Down` 是「距涨停多少 % 以内」，成本类**忽略此字段**（自动取持仓成本）。
  final double threshold;

  final String? note;
  final String? createdAt;

  /// 生成规则 id。
  static String makeId(String code, AlertKind kind, double threshold) =>
      '$code|${kind.id}|${threshold.toStringAsFixed(2)}';

  Map<String, dynamic> toJson() => {
    'id': id,
    'code': code,
    'name': name,
    'kind': kind.id,
    'threshold': r2(threshold),
    if (note != null) 'note': note,
    if (createdAt != null) 'created_at': createdAt,
  };

  static AlertRule? fromJson(Object? j) {
    if (j is! Map) return null;
    final m = j.cast<String, dynamic>();
    final code = '${m['code'] ?? ''}'.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) return null;
    final kind = AlertKind.byId('${m['kind'] ?? ''}');
    if (kind == null) return null;
    final th = m['threshold'];
    if (th is! num) return null;
    return AlertRule(
      id: '${m['id'] ?? makeId(code, kind, th.toDouble())}',
      code: code,
      name: '${m['name'] ?? code}',
      kind: kind,
      threshold: th.toDouble(),
      note: m['note'] is String ? m['note'] as String : null,
      createdAt: m['created_at'] is String ? m['created_at'] as String : null,
    );
  }

  /// 给人看的一句话。
  String describe() => switch (kind) {
    AlertKind.priceAbove => '价格上穿 ${threshold.toStringAsFixed(2)}',
    AlertKind.priceBelow => '价格下穿 ${threshold.toStringAsFixed(2)}',
    AlertKind.breakCostUp => '突破成本价',
    AlertKind.breakCostDown => '跌破成本价',
    AlertKind.gainAbove => '涨幅达 ${threshold.toStringAsFixed(1)}%',
    AlertKind.lossBelow => '跌幅达 ${threshold.toStringAsFixed(1)}%',
    AlertKind.nearLimitUp => '距涨停 ${threshold.toStringAsFixed(1)}% 内',
    AlertKind.nearLimitDown => '距跌停 ${threshold.toStringAsFixed(1)}% 内',
  };

  /// 界面展示文案：成本类规则要带上**实际取的成本价**。
  ///
  /// ★ 成本类规则的 `threshold` 是 0（自动取台账成本），直接调 [describe]
  ///   会显示成「跌破成本价」，但用户更想知道「跌破多少」。而如果台账里
  ///   没有这只票，规则**永远不会触发**——这必须说出来，不能显示一个
  ///   看起来正常的文案让用户以为在监控。
  ///
  /// 放在逻辑层而不是 UI 层，是为了能被纯 Dart 单测覆盖。
  String describeWithCost(double? cost) {
    if (!kind.needsCost) return describe();
    if (cost == null || cost <= 0) {
      return '${kind.label}（台账里没有成本，不会触发）';
    }
    return '${kind.label} ${cost.toStringAsFixed(2)}';
  }
}

/// 一次触发。
class AlertHit {
  AlertHit({
    required this.rule,
    required this.price,
    required this.at,
    required this.reason,
    this.changePct,
  });

  final AlertRule rule;

  /// 触发时的现价。
  final double price;

  /// 触发时刻（市场本地）。
  final String at;

  /// 判定依据，一句话。
  final String reason;

  /// 当日涨跌幅（%）。
  final double? changePct;

  Map<String, dynamic> toJson() => {
    'code': rule.code,
    'name': rule.name,
    'kind': rule.kind.id,
    'kind_label': rule.kind.label,
    'threshold': r2(rule.threshold),
    'price': r2(price),
    if (changePct != null) 'change_pct': r2(changePct),
    'at': at,
    'reason': reason,
  };
}

/// 评估用的行情快照。只放判定需要的那几个字段，不依赖 `Quote` 类型
/// （否则这个文件又要 import 数据层，单测就跑不动了）。
class AlertQuote {
  const AlertQuote({
    required this.code,
    required this.name,
    required this.price,
    required this.prevClose,
    required this.quoteTime,
    this.cost,
  });

  final String code;
  final String name;
  final double price;
  final double prevClose;

  /// 行情自带的时间戳（原始字符串，由 [parseQuoteTime] 解析）。
  final String? quoteTime;

  /// 持仓成本价。没有持仓时传 null。
  final double? cost;

  double get changePct =>
      prevClose > 0 ? (price - prevClose) / prevClose * 100 : 0;
}

/// 评估结果。
class AlertEvaluation {
  const AlertEvaluation({required this.hits, this.skipped = 0, this.reason});

  final List<AlertHit> hits;

  /// 被跳过的规则数（缺数据、已提示过、休市等）。
  final int skipped;

  /// 整体被跳过的原因（比如「非交易日」）。
  final String? reason;
}

/// 预警引擎。
class AlertEngine {
  AlertEngine._();

  static final AlertEngine instance = AlertEngine._();

  static const _ruleFile = 'alerts.json';
  static const _stateFileName = 'alerts.state.json';

  /// 规则按 id 存，顺序即添加顺序。
  final Map<String, AlertRule> _rules = <String, AlertRule>{};
  bool _loaded = false;

  /// 状态：规则 id → 最后提示过的交易日（`yyyy-MM-dd`）。
  final Map<String, String> _lastHitDay = <String, String>{};

  /// 总开关。
  bool enabled = true;

  /// 串行化写。
  Future<void> _queue = Future<void>.value();

  static String Function() _supportDir = () => '.';
  static void setSupportDir(String Function() f) => _supportDir = f;

  File _rulesFile() => File('${_supportDir()}/stock/$_ruleFile');
  File _stateFile() => File('${_supportDir()}/stock/$_stateFileName');

  List<AlertRule> get rules => List.unmodifiable(_rules.values);

  /// 按代码分组的规则（界面按股票分组展示用）。
  Map<String, List<AlertRule>> get byCode {
    final out = <String, List<AlertRule>>{};
    for (final r in _rules.values) {
      (out[r.code] ??= <AlertRule>[]).add(r);
    }
    return out;
  }

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    // 规则
    try {
      final f = _rulesFile();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        final list = j is Map ? j['rules'] : j;
        if (list is List) {
          _rules.clear();
          for (final e in list) {
            final r = AlertRule.fromJson(e);
            if (r != null) _rules[r.id] = r;
          }
        }
      }
    } catch (_) {
      // 规则文件坏了：当作没有规则。预警是附加功能，不该因为它崩掉主流程。
      // 但**不覆盖**原文件——下次保存时用户会看到规则不见了，比静默丢好。
    }
    // 状态
    try {
      final f = _stateFile();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        if (j is Map) {
          _lastHitDay.clear();
          for (final e in j.entries) {
            if (e.value is String) _lastHitDay['${e.key}'] = e.value as String;
          }
        }
      }
    } catch (_) {
      // 状态坏了最坏结果是今天重复提示一次，可接受
    }
    _loaded = true;
  }

  Future<T> _serial<T>(Future<T> Function() op) {
    final done = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        done.complete(await op());
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<void> _persistRules() async {
    final f = _rulesFile();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.${nextTmpSeq()}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'version': 1,
        'enabled': enabled,
        'rules': [for (final r in _rules.values) r.toJson()],
      }),
      flush: true,
    );
    await tmp.rename(f.path);
  }

  /// 状态单独落盘：评估循环高频读写，不该搅动规则文件。
  Future<void> _persistState() async {
    final f = _stateFile();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.${nextTmpSeq()}.tmp');
    await tmp.writeAsString(jsonEncode(_lastHitDay), flush: true);
    await tmp.rename(f.path);
  }

  /// 添加一条规则。已存在同 id 的规则时返回 false（不重复添加）。
  Future<bool> add(AlertRule rule) {
    return _serial(() async {
      await load();
      if (_rules.containsKey(rule.id)) return false;
      _rules[rule.id] = rule;
      await _persistRules();
      return true;
    });
  }

  /// 删除规则。这就是「停用」——没有单独的开关状态。
  Future<bool> remove(String id) {
    return _serial(() async {
      await load();
      final ok = _rules.remove(id) != null;
      if (ok) {
        _lastHitDay.remove(id);
        await _persistRules();
        await _persistState();
      }
      return ok;
    });
  }

  /// 删除某只股票的全部规则。
  Future<int> removeByCode(String code) {
    return _serial(() async {
      await load();
      final ids = [
        for (final r in _rules.values)
          if (r.code == code) r.id,
      ];
      for (final id in ids) {
        _rules.remove(id);
        _lastHitDay.remove(id);
      }
      if (ids.isNotEmpty) {
        await _persistRules();
        await _persistState();
      }
      return ids.length;
    });
  }

  /// 清空全部规则。
  Future<void> clearAll() {
    return _serial(() async {
      _rules.clear();
      _lastHitDay.clear();
      _loaded = true;
      await _persistRules();
      await _persistState();
    });
  }

  /// 评估一组行情。
  ///
  /// 这是纯逻辑：给定行情和「今天是哪一天」，返回该触发的规则。
  /// 不发请求、不读时钟——[marketDay] 由调用方从行情时间戳算出。
  ///
  /// 纪律 2 的落点：如果 [isTradingDay] 明确为 false，直接返回空。
  AlertEvaluation evaluate({
    required List<AlertQuote> quotes,
    required String marketDay,
    bool? isTradingDay,
  }) {
    if (!enabled) {
      return const AlertEvaluation(hits: [], skipped: 0, reason: '预警总开关已关闭');
    }
    if (isTradingDay == false) {
      return AlertEvaluation(
        hits: [],
        skipped: _rules.length,
        reason: '$marketDay 不是交易日，不评估',
      );
    }
    if (marketDay.isEmpty) {
      return AlertEvaluation(
        hits: [],
        skipped: _rules.length,
        reason: '判不出这是哪一天的数据，不评估',
      );
    }

    final hits = <AlertHit>[];
    var skipped = 0;
    final quoteByCode = {for (final q in quotes) q.code: q};

    for (final rule in _rules.values) {
      final q = quoteByCode[rule.code];
      if (q == null || q.price <= 0) {
        skipped++;
        continue;
      }
      // 纪律 1：今天已经提示过这条规则
      if (_lastHitDay[rule.id] == marketDay) {
        skipped++;
        continue;
      }
      // 纪律 3：缺数据不报
      if (rule.kind.needsPrevClose && q.prevClose <= 0) {
        skipped++;
        continue;
      }
      if (rule.kind.needsCost && (q.cost == null || q.cost! <= 0)) {
        skipped++;
        continue;
      }
      final hit = _check(rule, q, marketDay);
      if (hit != null) hits.add(hit);
    }
    return AlertEvaluation(hits: hits, skipped: skipped);
  }

  /// 单条规则判定。返回 null 表示没触发。
  AlertHit? _check(AlertRule rule, AlertQuote q, String marketDay) {
    final price = q.price;
    final prev = q.prevClose;
    String? reason;
    switch (rule.kind) {
      case AlertKind.priceAbove:
        if (price >= rule.threshold) {
          reason = '现价 ${_p(price)} 已达 ${_p(rule.threshold)}';
        }
      case AlertKind.priceBelow:
        if (price <= rule.threshold) {
          reason = '现价 ${_p(price)} 已跌到 ${_p(rule.threshold)}';
        }
      case AlertKind.breakCostUp:
        final cost = q.cost;
        if (cost != null && price >= cost) {
          reason = '现价 ${_p(price)} 已站上成本 ${_p(cost)}';
        }
      case AlertKind.breakCostDown:
        final cost = q.cost;
        if (cost != null && price <= cost) {
          reason = '现价 ${_p(price)} 已跌破成本 ${_p(cost)}';
        }
      case AlertKind.gainAbove:
        if (prev > 0 && q.changePct >= rule.threshold) {
          reason =
              '今日涨幅 ${q.changePct.toStringAsFixed(2)}% 已达 ${rule.threshold.toStringAsFixed(1)}%';
        }
      case AlertKind.lossBelow:
        if (prev > 0 && -q.changePct >= rule.threshold) {
          reason =
              '今日跌幅 ${(-q.changePct).toStringAsFixed(2)}% 已达 ${rule.threshold.toStringAsFixed(1)}%';
        }
      case AlertKind.nearLimitUp:
        final limit = _limitUpPrice(rule.code, prev);
        if (limit != null && limit > 0) {
          final gap = (limit - price) / limit * 100;
          if (gap <= rule.threshold) {
            reason =
                '现价 ${_p(price)} 距涨停 ${_p(limit)} 还有 ${gap.toStringAsFixed(2)}%';
          }
        }
      case AlertKind.nearLimitDown:
        final limit = _limitDownPrice(rule.code, prev);
        if (limit != null && limit > 0) {
          final gap = (price - limit) / limit * 100;
          if (gap <= rule.threshold) {
            reason =
                '现价 ${_p(price)} 距跌停 ${_p(limit)} 还有 ${gap.toStringAsFixed(2)}%';
          }
        }
    }
    if (reason == null) return null;
    return AlertHit(
      rule: rule,
      price: price,
      at: marketDay,
      reason: reason,
      changePct: prev > 0 ? q.changePct : null,
    );
  }

  /// 记账：标记这些规则在今天已经提示过。**由调用方在真正送达后调用**，
  /// 不要在评估时就写——评估了但没送达（页面关了、通知被系统拦了），
  /// 写进去就等于这条规则今天永远不会再提醒。
  Future<void> markHit(List<AlertHit> hits, String marketDay) {
    if (hits.isEmpty) return Future<void>.value();
    return _serial(() async {
      for (final h in hits) {
        _lastHitDay[h.rule.id] = marketDay;
      }
      await _persistState();
    });
  }

  /// 清掉过期的提示状态（只保留今天的）。
  Future<void> pruneState(String today) {
    return _serial(() async {
      final before = _lastHitDay.length;
      _lastHitDay.removeWhere((_, day) => day != today);
      if (_lastHitDay.length != before) await _persistState();
    });
  }
}

/// A 股涨跌停价。
///
/// 口径：
///  - 主板 ±10%
///  - 创业板（300/301）、科创板（688/689）±20%
///  - 北交所（43/83/87/92 开头）±30%
///  - ST 股 ±5%（无法从代码判断，调用方若要精确需自己判断并传入）
///
/// **一律按四舍五入到分**，和交易所口径一致。用 `toStringAsFixed(2)` 会
/// 出现「10.05 算成 10.04」这类偏差。
double? _limitRatio(String code) {
  if (code.startsWith('30') || code.startsWith('68')) {
    return 0.20;
  }
  if (code.startsWith('43') ||
      code.startsWith('83') ||
      code.startsWith('87') ||
      code.startsWith('92')) {
    return 0.30;
  }
  if (code.startsWith('60') || code.startsWith('00')) {
    return 0.10;
  }
  return null;
}

double? _limitUpPrice(String code, double prevClose) {
  final r = _limitRatio(code);
  if (r == null || prevClose <= 0) return null;
  return _round2(prevClose * (1 + r));
}

double? _limitDownPrice(String code, double prevClose) {
  final r = _limitRatio(code);
  if (r == null || prevClose <= 0) return null;
  return _round2(prevClose * (1 - r));
}

/// 四舍五入到分（银行家舍入会造成 1 分偏差，这里用标准四舍五入）。
double _round2(double v) => (v * 100 + 0.5).floor() / 100;

String _p(double v) => v.toStringAsFixed(2);
