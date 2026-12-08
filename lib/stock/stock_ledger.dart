/// 持仓台账：把「缠论结构」和「我的成本」接在一起。
///
/// ## 解决什么问题
///
/// 在此之前，这个项目能回答「三买出现了，触发价 71.74，失效价 68.20」，
/// 但答不了用户真正想问的那句：**「以我的成本 73.5 来看，现在该怎么办」**。
/// 结构是客观的，账户是主观的，两者不在同一个坐标系里——中间缺一张台账。
///
/// 插件生态里做这件事的是 `dsh-stock-tracker`，它的几个口径我原样照搬，
/// 因为都是踩过坑才定下来的（见下面每一条的注释）。
///
/// ## 三条纪律
///
///  1. **加权平均成本**：同一只股票多次买入，成本按成交量加权，
///     而不是简单平均。分批建仓时简单平均会算出错误的成本。
///  2. **减仓不动成本均价，但已实现盈亏累加**：这是「做 T 到底赚没赚」
///     唯一算得清的口径。如果减仓时也摊薄成本，做 T 的收益会消失在成本里，
///     用户永远看不到自己这轮 T 是赚是亏。
///  3. **清仓不删记录**：卖光后移到 `closed`，保留成本、清仓价、持有天数、
///     已实现盈亏。没有这个，复盘胜率就是空中楼阁。
///
/// ## 落盘
///
/// `support/stock/ledger.json`，原子写（临时文件 + rename），并发写用
/// [nextTmpSeq] 保证 tmp 名唯一——照搬 `watchlist_store.dart` 的做法。
/// 文件读坏时**报错而不是静默覆盖**：台账是用户真实持仓，静默清空等于丢账。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'numbers.dart';

/// 一笔持仓。
class Position {
  Position({
    required this.code,
    required this.name,
    required this.cost,
    required this.quantity,
    required this.openedAt,
    this.lastPrice,
    this.realizedPnl = 0,
    this.soldQuantity = 0,
    this.totalInvested,
    this.totalRecovered = 0,
    this.note,
  });

  /// 6 位代码，带前导零（`000001` 不是 `1`）。
  final String code;
  String name;

  /// 加权平均成本（元/股）。
  double cost;

  /// 当前持股数（股）。
  int quantity;

  /// 建仓时间（ISO8601）。
  final String openedAt;

  /// 最近一次刷新拿到的现价。null 表示还没刷新过。
  double? lastPrice;

  /// 已实现盈亏（做 T 卖出的部分累加在这里，元）。
  ///
  /// **减仓时成本均价不动**，这一笔的盈亏只累加到这里。
  /// 这样「低价买回」之后，这轮 T 赚没赚一眼可见。
  double realizedPnl;

  /// 累计卖出股数（用于清仓时算总卖出）。
  int soldQuantity;

  /// 这一轮累计**投入现金**（每次买入的金额之和，元）。
  ///
  /// ★ 为什么需要它：清仓收益率的正确基数是「真金白银投进去多少」，
  ///   而不是「加权成本 × 总股数」。分批建仓后再做 T，两者会分叉——
  ///   实测一轮 1000@10 + 1000@12 + 500@10（做T买回）的总投入是 27000，
  ///   而加权成本 10.75 × 2500 股 = 26875，用后者算收益率会偏高 0.02 个点。
  ///   单笔交易看不出来，复盘几十笔之后胜率就会被系统性拉高。
  double? totalInvested;

  /// 这一轮累计**收回现金**（每次卖出的金额之和，元）。
  double totalRecovered;

  final String? note;

  /// 浮动盈亏（元）。没有现价时为 null——**不要**用成本价顶替，那会显示成 0 盈亏。
  double? get unrealizedPnl {
    final p = lastPrice;
    if (p == null) return null;
    return (p - cost) * quantity;
  }

  /// 浮动盈亏率（%）。
  double? get unrealizedPct {
    final p = lastPrice;
    if (p == null || cost <= 0) return null;
    return (p - cost) / cost * 100;
  }

  /// 市值（元）。
  double? get marketValue {
    final p = lastPrice;
    if (p == null) return null;
    return p * quantity;
  }

  Map<String, dynamic> toJson() => {
    'code': code,
    'name': name,
    'cost': r2(cost),
    'quantity': quantity,
    'opened_at': openedAt,
    if (lastPrice != null) 'last_price': r2(lastPrice),
    if (realizedPnl != 0) 'realized_pnl': r2(realizedPnl),
    if (soldQuantity != 0) 'sold_quantity': soldQuantity,
    if (totalInvested != null) 'total_invested': r2(totalInvested),
    if (totalRecovered != 0) 'total_recovered': r2(totalRecovered),
    if (note != null) 'note': note,
  };

  static Position? fromJson(Object? j) {
    if (j is! Map) return null;
    final m = j.cast<String, dynamic>();
    final code = '${m['code'] ?? ''}'.trim();
    if (code.isEmpty) return null;
    final qty = m['quantity'];
    if (qty is! int || qty <= 0) return null;
    final cost = m['cost'];
    if (cost is! num || cost <= 0) return null;
    double? d(Object? v) => v is num ? v.toDouble() : null;
    return Position(
      code: code,
      name: '${m['name'] ?? code}',
      cost: cost.toDouble(),
      quantity: qty,
      openedAt: '${m['opened_at'] ?? ''}',
      lastPrice: d(m['last_price']),
      realizedPnl: d(m['realized_pnl']) ?? 0,
      soldQuantity: m['sold_quantity'] is int ? m['sold_quantity'] as int : 0,
      totalInvested: d(m['total_invested']),
      totalRecovered: d(m['total_recovered']) ?? 0,
      note: m['note'] is String ? m['note'] as String : null,
    );
  }
}

/// 一笔已清仓记录。
class ClosedPosition {
  ClosedPosition({
    required this.code,
    required this.name,
    required this.cost,
    required this.quantity,
    required this.closePrice,
    required this.realizedPnl,
    required this.realizedPct,
    required this.openedAt,
    required this.closedAt,
    required this.holdDays,
    this.realizedFromT = 0,
  });

  final String code;
  final String name;

  /// 加权平均成本。
  final double cost;

  /// 这一轮累计卖出的股数。
  final int quantity;

  /// 清仓价。
  final double closePrice;

  /// 已实现盈亏（含做 T 累加的部分）。
  final double realizedPnl;

  /// 盈亏率（%），以成本为基数。
  final double realizedPct;

  final String openedAt;
  final String closedAt;

  /// 持有天数，至少 1。
  final int holdDays;

  /// 其中来自做 T 的部分。
  final double realizedFromT;

  Map<String, dynamic> toJson() => {
    'code': code,
    'name': name,
    'cost': r2(cost),
    'quantity': quantity,
    'close_price': r2(closePrice),
    'realized_pnl': r2(realizedPnl),
    'realized_pct': r2(realizedPct),
    'opened_at': openedAt,
    'closed_at': closedAt,
    'hold_days': holdDays,
    if (realizedFromT != 0) 'realized_from_t': r2(realizedFromT),
  };

  static ClosedPosition? fromJson(Object? j) {
    if (j is! Map) return null;
    final m = j.cast<String, dynamic>();
    final code = '${m['code'] ?? ''}'.trim();
    if (code.isEmpty) return null;
    double d(Object? v) => v is num ? v.toDouble() : 0;
    return ClosedPosition(
      code: code,
      name: '${m['name'] ?? code}',
      cost: d(m['cost']),
      quantity: m['quantity'] is int ? m['quantity'] as int : 0,
      closePrice: d(m['close_price']),
      realizedPnl: d(m['realized_pnl']),
      realizedPct: d(m['realized_pct']),
      openedAt: '${m['opened_at'] ?? ''}',
      closedAt: '${m['closed_at'] ?? ''}',
      holdDays: m['hold_days'] is int ? m['hold_days'] as int : 1,
      realizedFromT: d(m['realized_from_t']),
    );
  }
}

/// 台账操作的结果。失败时带中文原因，让模型能如实转述。
class LedgerResult {
  const LedgerResult({required this.ok, this.error, this.data});

  final bool ok;
  final String? error;
  final Map<String, dynamic>? data;

  static LedgerResult fail(String why) => LedgerResult(ok: false, error: why);

  Map<String, dynamic> toJson() => {
    if (!ok) 'error': error,
    if (ok && data != null) ...data!,
  };
}

/// 持仓台账。
class StockLedger {
  StockLedger._();

  static final StockLedger instance = StockLedger._();

  static const _fileName = 'ledger.json';
  static const _version = 1;

  List<Position> _positions = [];
  List<ClosedPosition> _closed = [];
  bool _loaded = false;

  /// 串行化写入：并发调用（AI 建仓 + 界面加仓）不能互相覆盖。
  Future<void> _queue = Future<void>.value();

  List<Position> get positions => List.unmodifiable(_positions);
  List<ClosedPosition> get closed => List.unmodifiable(_closed);
  bool get loaded => _loaded;

  /// 台账文件路径。**延迟求值**：`AppPaths.support` 是 late 变量，
  /// 在 `AppPaths.init()` 之前访问会抛 LateInitializationError。
  File _file() => File('${_supportPath()}/stock/$_fileName');

  static String _supportPath() => _supportDir();

  /// 由外部注入 support 目录，避免本文件直接依赖 `core/paths.dart`
  /// （那个文件 import 了 path_provider，纯 Dart 单测跑不起来）。
  static String Function() _supportDir = () => '.';

  /// 接上 support 目录。启动时由 `main.dart` 调用一次。
  static void setSupportDir(String Function() f) => _supportDir = f;

  /// 读台账。读坏了**抛异常**而不是当成空——台账丢了不能假装没事。
  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    final f = _file();
    if (!await f.exists()) {
      _positions = [];
      _closed = [];
      _loaded = true;
      return;
    }
    final raw = await f.readAsString();
    if (raw.trim().isEmpty) {
      _positions = [];
      _closed = [];
      _loaded = true;
      return;
    }
    final j = jsonDecode(raw);
    if (j is! Map) {
      throw const FormatException('台账文件格式不对（顶层不是对象），已停止写入以免覆盖你的持仓');
    }
    final m = j.cast<String, dynamic>();
    final v = m['version'];
    if (v is int && v > _version) {
      throw FormatException('台账文件版本 $v 比当前程序新（当前 $_version），请升级 App 后再操作');
    }
    final pos = m['positions'];
    final cls = m['closed'];
    _positions = [
      if (pos is List)
        for (final e in pos)
          if (Position.fromJson(e) case final p?) p,
    ];
    _closed = [
      if (cls is List)
        for (final e in cls)
          if (ClosedPosition.fromJson(e) case final c?) c,
    ];
    _loaded = true;
  }

  /// 原子写盘。失败抛异常（调用方负责转成用户能看的话）。
  Future<void> _persist() async {
    final f = _file();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.${nextTmpSeq()}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'version': _version,
        'updated_at': DateTime.now().toIso8601String(),
        'positions': [for (final p in _positions) p.toJson()],
        'closed': [for (final c in _closed) c.toJson()],
      }),
      flush: true,
    );
    await tmp.rename(f.path);
  }

  /// 串行执行一次写操作。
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

  /// 建仓或加仓。同一代码按成交量加权平均成本合并。
  ///
  /// [price] 是每股成交价，[quantity] 是正整数股数。
  Future<LedgerResult> open({
    required String code,
    required double price,
    required int quantity,
    String? name,
    String? note,
  }) {
    return _serial(() async {
      final bad = _validate(code, price, quantity);
      if (bad != null) return LedgerResult.fail(bad);
      await load();
      final idx = _positions.indexWhere((p) => p.code == code);
      final now = DateTime.now().toIso8601String();
      if (idx >= 0) {
        final old = _positions[idx];
        // ★ 先把旧值取出来，再改写。顺序反了会让「旧台账没有 total_invested
        //   时的兜底」用上已改写的新成本，兜底值直接错掉。
        final oldCost = old.cost;
        final oldQty = old.quantity;
        final oldInvested = old.totalInvested ?? oldCost * oldQty;
        // ★ 加权平均：新成本 = (旧成本×旧股数 + 新价×新股数) / 总股数
        final totalQty = oldQty + quantity;
        old.cost = (oldCost * oldQty + price * quantity) / totalQty;
        old.quantity = totalQty;
        old.totalInvested = oldInvested + price * quantity;
        if (name != null && name.isNotEmpty) old.name = name;
        await _persist();
        return LedgerResult(
          ok: true,
          data: {
            'action': '加仓',
            'code': code,
            'name': old.name,
            'cost': r2(old.cost),
            'quantity': old.quantity,
            'weighted': true,
          },
        );
      }
      _positions.add(
        Position(
          code: code,
          name: name?.isNotEmpty == true ? name! : code,
          cost: price,
          quantity: quantity,
          openedAt: now,
          lastPrice: price,
          totalInvested: price * quantity,
          note: note,
        ),
      );
      await _persist();
      return LedgerResult(
        ok: true,
        data: {
          'action': '建仓',
          'code': code,
          'name': name ?? code,
          'cost': r2(price),
          'quantity': quantity,
        },
      );
    });
  }

  /// 减仓。**成本均价不动**，这一笔的已实现盈亏累加到持仓上。
  Future<LedgerResult> reduce({
    required String code,
    required double price,
    required int quantity,
  }) {
    return _serial(() async {
      final bad = _validate(code, price, quantity);
      if (bad != null) return LedgerResult.fail(bad);
      await load();
      final idx = _positions.indexWhere((p) => p.code == code);
      if (idx < 0) return LedgerResult.fail('台账里没有 $code，无法减仓');
      final p = _positions[idx];
      if (quantity > p.quantity) {
        return LedgerResult.fail('减仓 $quantity 股超过持有 ${p.quantity} 股');
      }
      // ★ 这一笔的盈亏：卖出价 - 成本，乘以卖出股数
      final realized = (price - p.cost) * quantity;
      p.realizedPnl += realized;
      p.soldQuantity += quantity;
      p.totalRecovered += price * quantity;
      p.quantity -= quantity;

      if (p.quantity == 0) {
        // 卖光：写一条清仓记录，保留这一轮的全部已实现盈亏
        _closed.add(_closeOf(p, price));
        _positions.removeAt(idx);
        await _persist();
        return LedgerResult(
          ok: true,
          data: {
            'action': '清仓',
            'code': code,
            'name': p.name,
            'close_price': r2(price),
            'realized_pnl': r2(p.realizedPnl),
          },
        );
      }
      await _persist();
      return LedgerResult(
        ok: true,
        data: {
          'action': '减仓',
          'code': code,
          'name': p.name,
          'cost_unchanged': r2(p.cost),
          'quantity': p.quantity,
          'this_trade_pnl': r2(realized),
          'realized_pnl_total': r2(p.realizedPnl),
        },
      );
    });
  }

  /// 清仓。收益 = (清仓价 - 成本) × 股数 + 之前做 T 的已实现盈亏。
  Future<LedgerResult> close({
    required String code,
    required double closePrice,
  }) {
    return _serial(() async {
      if (closePrice <= 0) return LedgerResult.fail('清仓价必须大于 0');
      await load();
      final idx = _positions.indexWhere((p) => p.code == code);
      if (idx < 0) return LedgerResult.fail('台账里没有 $code，无法清仓');
      final p = _positions[idx];
      final rec = _closeOf(p, closePrice);
      _closed.add(rec);
      _positions.removeAt(idx);
      await _persist();
      return LedgerResult(
        ok: true,
        data: {
          'action': '清仓',
          'code': code,
          'name': p.name,
          'close_price': r2(closePrice),
          'realized_pnl': r2(rec.realizedPnl),
          'realized_pct': r2(rec.realizedPct),
          'hold_days': rec.holdDays,
        },
      );
    });
  }

  /// 修正成本价与股数（输错时用）。不动已实现盈亏。
  Future<LedgerResult> edit({
    required String code,
    double? cost,
    int? quantity,
  }) {
    return _serial(() async {
      await load();
      final idx = _positions.indexWhere((p) => p.code == code);
      if (idx < 0) return LedgerResult.fail('台账里没有 $code');
      final p = _positions[idx];
      if (cost != null && cost > 0) p.cost = cost;
      if (quantity != null && quantity > 0) p.quantity = quantity;
      await _persist();
      return LedgerResult(
        ok: true,
        data: {
          'action': '修改',
          'code': code,
          'cost': r2(p.cost),
          'quantity': p.quantity,
        },
      );
    });
  }

  /// 移除一条持仓（不记入历史，纯删错账）。
  Future<LedgerResult> remove(String code) {
    return _serial(() async {
      await load();
      final before = _positions.length;
      _positions.removeWhere((p) => p.code == code);
      if (_positions.length == before) return LedgerResult.fail('台账里没有 $code');
      await _persist();
      return LedgerResult(ok: true, data: {'action': '删除', 'code': code});
    });
  }

  /// 刷新现价并重算盈亏。[prices] 是「代码 → 现价」。
  ///
  /// 只更新已存在的持仓；不传现价的保留旧值（不写 0，不凭空建仓）。
  Future<void> refreshPrices(Map<String, double> prices) {
    return _serial(() async {
      await load();
      var changed = false;
      for (final p in _positions) {
        final v = prices[p.code];
        if (v != null && v > 0) {
          p.lastPrice = v;
          changed = true;
        }
      }
      if (changed) await _persist();
    });
  }

  /// 组合汇总。
  Map<String, dynamic> summary() {
    var totalCost = 0.0;
    var totalValue = 0.0;
    var totalUnrealized = 0.0;
    var totalRealized = 0.0;
    var priced = 0;
    for (final p in _positions) {
      totalCost += p.cost * p.quantity;
      totalRealized += p.realizedPnl;
      final mv = p.marketValue;
      if (mv != null) {
        totalValue += mv;
        priced++;
        totalUnrealized += p.unrealizedPnl ?? 0;
      } else {
        // 没现价的按成本计市值，避免汇总出现「少了一只」的错觉
        totalValue += p.cost * p.quantity;
      }
    }
    // 最大单一持仓占比
    double? maxWeight;
    if (totalValue > 0) {
      var maxMv = 0.0;
      for (final p in _positions) {
        final mv = p.marketValue ?? p.cost * p.quantity;
        if (mv > maxMv) maxMv = mv;
      }
      maxWeight = maxMv / totalValue * 100;
    }
    final unrealizedPct = totalCost > 0
        ? totalUnrealized / totalCost * 100
        : null;
    return {
      'count': _positions.length,
      'priced': priced,
      'total_cost': r2(totalCost),
      'total_value': r2(totalValue),
      'unrealized_pnl': r2(totalUnrealized),
      'unrealized_pct': r2(unrealizedPct),
      'realized_pnl': r2(totalRealized),
      if (maxWeight != null) 'max_weight_pct': r2(maxWeight),
      // 有持仓但一只都没现价时明确说出来，别让模型把 0 当真实盈亏
      if (_positions.isNotEmpty && priced == 0)
        'note': '所有持仓都还没有现价，浮盈为 0 只是因为没刷新，不代表不赚不亏',
    };
  }

  /// 复盘：已清仓记录的胜率、平均收益、平均持有天数。
  Map<String, dynamic> review() {
    if (_closed.isEmpty) {
      return {'closed_count': 0, 'note': '还没有已清仓的记录，无法复盘'};
    }
    final wins = _closed.where((c) => c.realizedPnl > 0).length;
    final totalPnl = _closed.fold<double>(0, (a, c) => a + c.realizedPnl);
    final totalDays = _closed.fold<int>(0, (a, c) => a + c.holdDays);
    final avgPct =
        _closed.fold<double>(0, (a, c) => a + c.realizedPct) / _closed.length;
    final best = _closed.reduce(
      (a, b) => a.realizedPct >= b.realizedPct ? a : b,
    );
    final worst = _closed.reduce(
      (a, b) => a.realizedPct <= b.realizedPct ? a : b,
    );
    return {
      'closed_count': _closed.length,
      'win_rate_pct': r2(wins / _closed.length * 100),
      'total_realized_pnl': r2(totalPnl),
      'avg_pnl_pct': r2(avgPct),
      'avg_hold_days': r2(totalDays / _closed.length),
      'best': {
        'code': best.code,
        'name': best.name,
        'pct': r2(best.realizedPct),
      },
      'worst': {
        'code': worst.code,
        'name': worst.name,
        'pct': r2(worst.realizedPct),
      },
      if (_closed.length < 10)
        'note': '样本只有 ${_closed.length} 笔，胜率还不具备统计意义（至少 10 笔）',
    };
  }

  /// 把一只持仓转成清仓记录。
  ClosedPosition _closeOf(Position p, double closePrice) {
    // 这一轮总盈亏 = 剩余股的盈亏 + 之前做 T 的已实现盈亏
    final remainPnl = (closePrice - p.cost) * p.quantity;
    final total = remainPnl + p.realizedPnl;
    // ★ 收益率的基数是**实际投入现金**，不是「加权成本 × 总股数」。
    //   分批建仓 + 做 T 之后两者会分叉（见 Position.totalInvested 的注释），
    //   用加权成本当基数会把胜率系统性算高。
    final invested =
        p.totalInvested ?? (p.cost * (p.quantity + p.soldQuantity));
    final pct = invested > 0 ? total / invested * 100 : 0.0;
    final opened = DateTime.tryParse(p.openedAt);
    final days = opened == null ? 1 : DateTime.now().difference(opened).inDays;
    return ClosedPosition(
      code: p.code,
      name: p.name,
      cost: p.cost,
      quantity: p.quantity + p.soldQuantity,
      closePrice: closePrice,
      realizedPnl: total,
      realizedPct: pct,
      openedAt: p.openedAt,
      closedAt: DateTime.now().toIso8601String(),
      holdDays: days < 1 ? 1 : days,
      realizedFromT: p.realizedPnl,
    );
  }

  /// 校验代码、价格、股数。返回 null 表示通过。
  static String? _validate(String code, double price, int quantity) {
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      return '股票代码必须是 6 位数字（带前导零，如 000001），收到「$code」';
    }
    if (!price.isFinite || price <= 0) return '价格必须大于 0';
    if (quantity <= 0) return '股数必须是正整数';
    return null;
  }

  /// 清空台账（设置页「清空持仓」用）。调用方必须先跟用户确认。
  Future<void> clearAll() {
    return _serial(() async {
      _positions = [];
      _closed = [];
      _loaded = true;
      await _persist();
    });
  }
}
