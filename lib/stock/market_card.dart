/// 市场类卡片：把大盘/板块/情绪的数据摆成格子，让模型不用再用长文复述。
///
/// ## 为什么需要
///
/// `ReportCard` 原本只服务于个股（`analyze_chan` / `stock_brief`）。
/// 市场类工具（`market_overview` / `market_emotion` / `market_mainline`）
/// 返回的是裸 JSON——界面没法画，模型只能把数字逐条写成文字。
///
/// 用户看到的就变成「一大段话里夹着数字」，重点埋在里面。
///
/// 这里复用 `ReportCard` 的 `layers` 槽位：市场数据天然适合按层摆
/// （指数 / 涨跌分布 / 涨停梯队 / 板块 / 资金），每层几条带数字的事实。
///
/// ## 一条纪律：只搬已经算好的数
///
/// 组装器**不做任何再计算**。涨跌家数、涨停数、板块涨幅全部来自工具返回值，
/// 原样搬进卡片。任何「顺手算一下占比」都可能和工具口径不一致，
/// 出现「卡片说 60%、正文说 58%」这种自相矛盾。
library;

import 'report_card.dart';

/// 把 `market_overview` 的 payload 组装成卡片。
///
/// 缺失的模块不产生空层——「缺失即沉默」是项目一贯的口径。
ReportCard? marketOverviewCard(Map<String, dynamic> payload) {
  final layers = <LayerSlot>[];

  // ---- 指数 ----
  final indices = payload['indices'];
  if (indices is List && indices.isNotEmpty) {
    final facts = <String>[];
    for (final e in indices.take(6)) {
      if (e is! Map) continue;
      final name = '${e['name'] ?? ''}';
      final price = _num(e['price']);
      final pct = _num(e['change_pct']);
      if (name.isEmpty || price == null) continue;
      facts.add('$name ${_fmt(price)}${pct == null ? '' : ' ${_pct(pct)}'}');
    }
    if (facts.isNotEmpty) {
        layers.add(LayerSlot(key: 'index', label: '指数', facts: facts));
    }
  }

  // ---- 涨跌分布 ----
  final breadth = payload['breadth'];
  if (breadth is Map) {
    final up = _num(breadth['advance']);
    final down = _num(breadth['decline']);
    final limitUp = _num(breadth['limit_up']);
    final limitDown = _num(breadth['limit_down']);
    final facts = <String>[];
    if (up != null && down != null) {
        facts.add('上涨 ${up.toInt()} 家 / 下跌 ${down.toInt()} 家');
    }
    if (limitUp != null) {
        facts.add(
          '涨停 ${limitUp.toInt()} 家${limitDown == null ? '' : ' / 跌停 ${limitDown.toInt()} 家'}',
        );
    }
    if (facts.isNotEmpty) {
      layers.add(
        LayerSlot(
          key: 'breadth',
          label: '涨跌分布',
          facts: facts,
          asOf: _str(breadth['date']),
        ),
      );
    }
  }

  // ---- 板块 ----
  final sectors = payload['sectors'];
  if (sectors is List && sectors.isNotEmpty) {
    final title = _str(payload['sectors_title']) ?? '板块';
    final facts = <String>[];
    for (final e in sectors.take(6)) {
      if (e is! Map) continue;
      final name = _str(e['name']);
      final pct = _num(e['change_pct']);
      if (name == null) continue;
      final inflow = _num(e['net_inflow_yi']);
      facts.add(
        '$name${pct == null ? '' : ' ${_pct(pct)}'}${inflow == null ? '' : '（主力 ${_yi(inflow)}）'}',
      );
    }
    if (facts.isNotEmpty) {
        layers.add(LayerSlot(key: 'sector', label: title, facts: facts));
    }
  }

  // ---- 涨停 ----
  final limitUp = payload['limit_up'];
  if (limitUp is Map) {
    final count = _num(limitUp['count']);
    final items = limitUp['items'];
    final facts = <String>[];
    if (count != null) facts.add('共 ${count.toInt()} 家涨停');
    if (items is List && items.isNotEmpty) {
      final names = <String>[];
      for (final e in items.take(8)) {
        if (e is! Map) continue;
        final n = _str(e['name']);
        final boards = _num(e['boards']);
        if (n == null) continue;
        names.add(boards != null && boards > 1 ? '$n(${boards.toInt()}板)' : n);
      }
      if (names.isNotEmpty) facts.add(names.join('、'));
    }
    if (facts.isNotEmpty) {
        layers.add(LayerSlot(key: 'limit_up', label: '涨停', facts: facts));
    }
  }

  // ---- 两融 ----
  final margin = payload['margin'];
  if (margin is List && margin.isNotEmpty) {
    final facts = <String>[];
    for (final e in margin.take(3)) {
      if (e is! Map) continue;
      final date = _str(e['date']);
      final bal = _num(e['balance_yi']);
      if (date == null || bal == null) continue;
      facts.add('$date 两融余额 ${_yi(bal)}');
    }
    if (facts.isNotEmpty) {
        layers.add(LayerSlot(key: 'margin', label: '两融', facts: facts));
    }
  }

  // ---- 龙虎榜 ----
  final billboard = payload['billboard'];
  if (billboard is List && billboard.isNotEmpty) {
    final facts = <String>[];
    for (final e in billboard.take(5)) {
      if (e is! Map) continue;
      final name = _str(e['name']);
      final pct = _num(e['change_pct']);
      if (name == null) continue;
      facts.add('$name${pct == null ? '' : ' ${_pct(pct)}'}');
    }
    if (facts.isNotEmpty) {
        layers.add(LayerSlot(key: 'billboard', label: '龙虎榜', facts: facts));
    }
  }

  // ---- 热门 ----
  final hot = payload['hot'];
  if (hot is List && hot.isNotEmpty) {
    final facts = <String>[];
    for (final e in hot.take(8)) {
      if (e is! Map) continue;
      final name = _str(e['name']);
      final rank = _num(e['rank']);
      if (name == null) continue;
      facts.add(rank == null ? name : '${rank.toInt()}. $name');
    }
    if (facts.isNotEmpty) {
        layers.add(LayerSlot(key: 'hot', label: '人气榜', facts: facts));
    }
  }

  if (layers.isEmpty) return null;
  return ReportCard(
    asOf: _str(payload['as_of']) ?? _str(payload['trade_date']),
    source: _str(payload['source']),
    layers: layers,
  );
}

/// 把 `market_emotion` 的 payload 组装成卡片。
ReportCard? marketEmotionCard(Map<String, dynamic> payload) {
  final layers = <LayerSlot>[];

  // 情绪事实：工具已经算好了一批派生值，原样搬。
  final facts = payload['facts'];
  if (facts is Map) {
    final items = <String>[];
    void take(String key, String label) {
      final v = _num(facts[key]);
      if (v == null) return;
      items.add('$label ${_fmt(v)}');
    }

    take('limit_up', '涨停');
    take('limit_down', '跌停');
    take('max_boards', '最高连板');
    take('boards_2plus', '二板以上');
    take('advance', '上涨');
    take('decline', '下跌');
    take('amount_yi', '成交额(亿)');
    take('amount_chg_pct', '量能环比(%)');
    if (items.isNotEmpty) {
        layers.add(LayerSlot(key: 'emotion', label: '情绪事实', facts: items));
    }
  }

  // 派生指标
  final derived = <String>[];
  final ratio = _num(payload['limit_ratio']);
  if (ratio != null) derived.add('涨跌停比 ${_fmt(ratio)}');
  final upPct = _num(payload['up_ratio']);
  if (upPct != null) derived.add('上涨占比 ${_fmt(upPct)}%');
  final chg = _num(payload['amount_chg_pct']);
  if (chg != null) derived.add('成交额环比 ${_pct(chg)}');
  if (derived.isNotEmpty) {
      layers.add(LayerSlot(key: 'derived', label: '派生', facts: derived));
  }

  if (layers.isEmpty) return null;
  return ReportCard(asOf: _str(payload['trade_date']), layers: layers);
}

/// 把 `market_mainline` 的 payload 组装成卡片。
ReportCard? marketMainlineCard(Map<String, dynamic> payload) {
  final layers = <LayerSlot>[];

  final market = payload['market'];
  if (market is Map) {
    final facts = <String>[];
    final amt = _num(market['amount_yi']);
    final chg = _num(market['change_pct']);
    if (amt != null) facts.add('两市成交 ${_yi(amt)}');
    if (chg != null) facts.add('指数 ${_pct(chg)}');
    if (facts.isNotEmpty) {
        layers.add(LayerSlot(key: 'market', label: '市场', facts: facts));
    }
  }

  final sectors = payload['sectors'];
  if (sectors is List && sectors.isNotEmpty) {
    final facts = <String>[];
    for (final e in sectors.take(8)) {
      if (e is! Map) continue;
      final name = _str(e['name']);
      final share = _num(e['share_pct']);
      final stage = _str(e['stage']);
      if (name == null) continue;
      facts.add(
        '$name${share == null ? '' : ' 占比 ${_fmt(share)}%'}${stage == null ? '' : ' · $stage'}',
      );
    }
    if (facts.isNotEmpty) {
        layers.add(LayerSlot(key: 'sector', label: '板块主线', facts: facts));
    }
  }

  if (layers.isEmpty) return null;
  return ReportCard(asOf: _str(payload['trade_date']), layers: layers);
}

/// 把 `screen_market` 的结果组装成卡片。
ReportCard? screenMarketCard(Map<String, dynamic> payload) {
  final layers = <LayerSlot>[];

  // 漏斗：让用户一眼看到筛了多少
  final funnel = payload['funnel'];
  if (funnel is List && funnel.isNotEmpty) {
    final parts = <String>[];
    for (final e in funnel) {
      if (e is! Map) continue;
      final label = _str(e['stage']);
      final count = _num(e['count']);
      if (label == null || count == null) continue;
      parts.add('$label ${count.toInt()}');
    }
    if (parts.isNotEmpty) {
        layers.add(
          LayerSlot(key: 'funnel', label: '漏斗', facts: [parts.join(' → ')]),
        );
    }
  }

  final stocks = payload['stocks'];
  if (stocks is List && stocks.isNotEmpty) {
    final facts = <String>[];
    for (final e in stocks.take(10)) {
      if (e is! Map) continue;
      final name = _str(e['name']);
      final code = _str(e['code']);
      final pct = _num(e['change_pct']);
      final amt = _num(e['amount_yi']);
      if (name == null || code == null) continue;
      facts.add(
        '$name $code${pct == null ? '' : ' ${_pct(pct)}'}${amt == null ? '' : ' 额${_fmt(amt)}亿'}',
      );
    }
    if (facts.isNotEmpty) {
        layers.add(LayerSlot(key: 'stocks', label: '筛选结果', facts: facts));
    }
  }

  if (layers.isEmpty) return null;
  return ReportCard(layers: layers);
}

// ------------------------------------------------------------------ 格式化

String? _str(Object? v) {
  if (v == null) return null;
  final s = '$v'.trim();
  return s.isEmpty ? null : s;
}

double? _num(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

/// 数字：两位小数，去掉多余的 0。
String _fmt(double v) {
  if (v.abs() >= 10000) return v.toStringAsFixed(0);
  final s = v.toStringAsFixed(2);
  return s.endsWith('.00') ? s.substring(0, s.length - 3) : s;
}

/// 涨跌幅带正负号。
String _pct(double v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(2)}%';

/// 金额（亿）。
///
/// 大数字保留 1 位小数而不是取整：两融余额 18420.5 取整成 18421 会丢掉
/// 半个亿——市场数据里这种「看起来差不多」的误差最容易被当成精确值引用。
String _yi(double v) {
  if (v.abs() >= 1000) return '${v.toStringAsFixed(1)}亿';
  if (v.abs() >= 100) return '${v.toStringAsFixed(1)}亿';
  return '${v.toStringAsFixed(2)}亿';
}
