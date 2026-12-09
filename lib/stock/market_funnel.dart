/// 全市场两阶段漏斗：把「5900 只」收敛到「值得看的那几只」。
///
/// ## 为什么必须分两阶段
///
/// 缠论要 640 根日线才能收敛（见 `chanlun-limits.dart` 的实测），而全市场
/// 5900 只逐个拉 640 根 = 5900 次请求，按每次 0.3 秒算也要 30 分钟，
/// 还会被上游限流。所以不能「全市场都跑缠论」。
///
/// 但反过来说，只用均线/涨幅筛也不行——那就退化成插件生态里那种
/// 「技术指标打分器」，丢掉这个项目唯一的结构优势。
///
/// 正确的做法是**两阶段**：
///
/// ```
/// 阶段一（便宜）：一次批量快照，5900 只全拿，用截面指标粗筛到几十只
/// 阶段二（昂贵）：只对这几十只拉 640 根日线，跑公式/缠论
/// ```
///
/// 阶段一用腾讯批量行情：实测 100 只 0.29 秒，59 批约 18 秒，一次能拿全
/// 涨跌幅/换手/量比/市值/PE。**不碰东财 `push2`**——`em_gate.dart` 里记着
/// 它成功率只有 3/10，全市场扫描用它会一直重试。
///
/// ## 三条纪律
///
///  1. **阶段一只用快照里真有的字段。** 换手率、量比这些腾讯给，ROE、营收
///     这些它不给。用快照算不出来的条件（比如「净利同比 > 20%」）必须放到
///     阶段二，不能在阶段一假装能算——那会让筛选结果静默漏掉一半标的。
///  2. **粗筛阈值必须能让用户看见。** 返回里带每一级的淘汰计数
///     （`funnel` 字段），用户能核对「5900 → 800 → 60」是怎么来的。
///     不透明的筛选等于黑箱。
///  3. **阶段二失败不影响阶段一结果。** 单只拉不到 K 线就标 `error`，
///     其余照常返回。全市场扫描最忌讳「一只失败全盘皆输」。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gbk_codec/gbk_codec.dart';

import 'chanlun.dart';
import 'data_quality.dart';
import 'numbers.dart';
import 'tdx_formula.dart';

/// 阶段一的粗筛条件。全部基于**批量快照就能拿到的字段**。
class ScreenFilter {
  const ScreenFilter({
    this.minChangePct,
    this.maxChangePct,
    this.minTurnover,
    this.maxTurnover,
    this.minAmountYi,
    this.minMarketCapYi,
    this.maxMarketCapYi,
    this.minPe,
    this.maxPe,
    this.excludeSt = true,
    this.excludeStar = false,
    this.excludeGem = false,
    this.excludeNew = true,
    this.boards,
  });

  /// 涨跌幅区间（%）。
  final double? minChangePct;
  final double? maxChangePct;

  /// 换手率区间（%）。
  final double? minTurnover;
  final double? maxTurnover;

  /// 最小成交额（亿元）。成交额太小的票流动性差，缠论信号也难执行。
  final double? minAmountYi;

  /// 流通市值区间（亿元）。
  final double? minMarketCapYi;
  final double? maxMarketCapYi;

  /// 市盈率区间。负数（亏损）会被 `minPe` 排除。
  final double? minPe;
  final double? maxPe;

  /// 排除 ST / *ST。
  final bool excludeSt;

  /// 排除科创板（688/689）。
  final bool excludeStar;

  /// 排除创业板（300/301）。
  final bool excludeGem;

  /// 排除上市首日新股（名称以 N 开头、或 C 开头的新股）。
  ///
  /// 新股没有足够历史 K 线，缠论跑出来的是假结构。
  final bool excludeNew;

  /// 只要这些板块，如 `['主板']`。null 表示不限。
  final List<String>? boards;

  /// 用户是否**主动设了**任何数值条件。
  ///
  /// 只看数值区间和板块，不看 [excludeSt] 这类排除开关——那些是默认行为，
  /// 不是用户表达出来的筛选意图。界面上「条件为空」时应当用默认档，
  /// 而不是因为「默认排除了 ST」就认为用户设了条件。
  bool get hasUserCondition =>
      minChangePct != null ||
      maxChangePct != null ||
      minTurnover != null ||
      maxTurnover != null ||
      minAmountYi != null ||
      minMarketCapYi != null ||
      maxMarketCapYi != null ||
      minPe != null ||
      maxPe != null ||
      boards != null;

  Map<String, dynamic> toJson() => {
    if (minChangePct != null) 'min_change_pct': minChangePct,
    if (maxChangePct != null) 'max_change_pct': maxChangePct,
    if (minTurnover != null) 'min_turnover': minTurnover,
    if (maxTurnover != null) 'max_turnover': maxTurnover,
    if (minAmountYi != null) 'min_amount_yi': minAmountYi,
    if (minMarketCapYi != null) 'min_market_cap_yi': minMarketCapYi,
    if (maxMarketCapYi != null) 'max_market_cap_yi': maxMarketCapYi,
    if (minPe != null) 'min_pe': minPe,
    if (maxPe != null) 'max_pe': maxPe,
    'exclude_st': excludeSt,
    'exclude_star': excludeStar,
    'exclude_gem': excludeGem,
    'exclude_new': excludeNew,
    if (boards != null) 'boards': boards,
  };
}

/// 一只股票的全市场快照行（阶段一的产出）。
class SnapshotRow {
  const SnapshotRow({
    required this.code,
    required this.name,
    required this.price,
    required this.changePct,
    required this.prevClose,
    this.open,
    this.high,
    this.low,
    this.turnover,
    this.volumeRatio,
    this.amountYi,
    this.floatCapYi,
    this.totalCapYi,
    this.pe,
    this.pb,
    this.quoteTime,
  });

  /// 6 位代码。
  final String code;
  final String name;
  final double price;

  /// 涨跌幅（%）。
  final double changePct;

  /// 昨收。
  final double prevClose;

  final double? open;
  final double? high;
  final double? low;

  /// 换手率（%）。
  final double? turnover;

  /// 量比。腾讯字段 49 在部分标的为空，为空时为 null。
  final double? volumeRatio;

  /// 成交额（亿元）。
  final double? amountYi;

  /// 流通市值 / 总市值（亿元）。
  final double? floatCapYi;
  final double? totalCapYi;

  /// 市盈率（TTM）/ 市净率。
  final double? pe;
  final double? pb;

  /// 行情时间戳（原始字符串）。
  final String? quoteTime;

  /// 板块归属。
  String get board {
    if (code.startsWith('688') || code.startsWith('689')) return '科创板';
    if (code.startsWith('300') || code.startsWith('301')) return '创业板';
    if (code.startsWith('43') ||
        code.startsWith('83') ||
        code.startsWith('87') ||
        code.startsWith('92')) {
      return '北交所';
    }
    if (code.startsWith('60')) return '主板';
    if (code.startsWith('00')) return '主板';
    return '其他';
  }

  bool get isSt => name.contains('ST') || name.contains('退');

  /// 新股：名称以 N（上市首日）或 C（上市次日到第 5 日）开头。
  bool get isNew => name.startsWith('N') || name.startsWith('C');

  Map<String, dynamic> toJson() => {
    'code': code,
    'name': name,
    'price': r2(price),
    'change_pct': r2(changePct),
    'board': board,
    if (turnover != null) 'turnover': r2(turnover),
    if (volumeRatio != null) 'volume_ratio': r2(volumeRatio),
    if (amountYi != null) 'amount_yi': r2(amountYi),
    if (floatCapYi != null) 'float_cap_yi': r2(floatCapYi),
    if (pe != null) 'pe': r2(pe),
    if (pb != null) 'pb': r2(pb),
  };
}

/// 漏斗每一级的计数，用来核对筛选过程。
class FunnelStage {
  const FunnelStage(this.label, this.count, {this.dropped});

  final String label;
  final int count;
  final int? dropped;

  Map<String, dynamic> toJson() => {
    'stage': label,
    'count': count,
    if (dropped != null) 'dropped': dropped,
  };
}

/// 阶段一的筛选结果。
class ScreenResult {
  const ScreenResult({
    required this.rows,
    required this.totalScanned,
    required this.funnel,
    this.errors = const [],
    this.cached = false,
  });

  /// 通过粗筛的标的（已按用户指定的排序字段排好）。
  final List<SnapshotRow> rows;

  /// 实际扫到的标的数（不含无效代码）。
  final int totalScanned;

  /// 每一级的计数。
  final List<FunnelStage> funnel;

  /// 取数过程中的错误。
  final List<String> errors;

  final bool cached;

  Map<String, dynamic> toJson() => {
    'scanned': totalScanned,
    'passed': rows.length,
    'funnel': [for (final f in funnel) f.toJson()],
    if (errors.isNotEmpty) 'errors': errors,
    if (cached) 'cached': true,
  };
}

/// 阶段二的单只结果。
class DeepRow {
  DeepRow({
    required this.row,
    this.metrics = const {},
    this.signals = const [],
    this.error,
    this.bars,
  });

  final SnapshotRow row;

  /// 公式算出来的指标（变量名 → 最后一个值）。
  final Map<String, double?> metrics;

  /// 命中的信号名。
  final List<String> signals;

  /// 失败原因（拉不到 K 线 / 公式报错）。
  final String? error;

  /// 实际用了多少根 K 线。
  final int? bars;

  Map<String, dynamic> toJson() => {
    ...row.toJson(),
    if (metrics.isNotEmpty) 'metrics': metrics,
    if (signals.isNotEmpty) 'signals': signals,
    if (bars != null) 'bars': bars,
    if (error != null) 'error': error,
  };
}

/// 全市场两阶段漏斗。
class MarketFunnel {
  MarketFunnel._();

  /// 腾讯批量行情的每批只数。
  ///
  /// 实测 100 只 0.29 秒、返回约 40KB。再大容易触发限流，收益也有限。
  static const batchSize = 100;

  /// 并发批数。
  ///
  /// 实测（1000 只 / 10 批）：
  ///  串行 2126ms → 并发 8 2092ms → 并发 12 **1458ms** → 并发 16 1454ms
  /// 12 是拐点，再往上没有收益（腾讯单连接的处理能力到顶了）。
  static const concurrency = 12;

  /// 每轮之间的间隔。并发 12 时给 60ms，避免瞬时压满。
  static const batchGap = Duration(milliseconds: 60);

  /// 快照缓存有效期：30 秒。盘中同一分钟内重复扫没必要重打 59 次。
  static const snapshotTtl = Duration(seconds: 30);

  static List<SnapshotRow>? _cache;
  static DateTime? _cacheAt;
  static List<String> _cacheErrors = const [];

  /// 磁盘缓存目录。启动时由 `main.dart` 接上；为 null 时只用内存缓存。
  ///
  /// 为什么要落盘：一次全市场扫描要 15 秒左右，用户「关掉再打开」
  /// 或切到别的会话再回来，都不该重扫一遍。落盘后冷启动也是秒开。
  static String? cacheDir;

  static File? _diskFile() {
    final d = cacheDir;
    if (d == null) return null;
    return File('$d/stock/market_snapshot.json');
  }

  /// 清缓存（测试与「强制刷新」用）。
  static void clearCache() {
    _cache = null;
    _cacheAt = null;
    _cacheErrors = const [];
    try {
      _diskFile()?.deleteSync();
    } catch (_) {}
  }

  /// 从磁盘读缓存。过期 / 解析失败 / 版本不符都返回 null。
  static List<SnapshotRow>? _readDisk(Duration ttl) {
    try {
      final f = _diskFile();
      if (f == null || !f.existsSync()) return null;
      final j = jsonDecode(f.readAsStringSync());
      if (j is! Map) return null;
      if (j['v'] != 1) return null;
      final at = j['at'];
      if (at is! int) return null;
      final age = DateTime.now().millisecondsSinceEpoch - at;
      if (age < 0 || age > ttl.inMilliseconds) return null;
      final list = j['rows'];
      if (list is! List || list.length < 500) return null;
      final out = <SnapshotRow>[];
      for (final e in list) {
        final r = _rowFromJson(e);
        if (r != null) out.add(r);
      }
      return out.isEmpty ? null : out;
    } catch (_) {
      return null;
    }
  }

  /// 写磁盘缓存。写失败静默——缓存只影响下次速度。
  static void _writeDisk(List<SnapshotRow> rows) {
    try {
      final f = _diskFile();
      if (f == null) return;
      f.parent.createSync(recursive: true);
      final tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(
        jsonEncode({
          'v': 1,
          'at': DateTime.now().millisecondsSinceEpoch,
          'rows': [for (final r in rows) r.toJson()],
        }),
        flush: true,
      );
      tmp.renameSync(f.path);
    } catch (_) {}
  }

  static SnapshotRow? _rowFromJson(Object? j) {
    if (j is! Map) return null;
    final m = j.cast<String, dynamic>();
    final code = '${m['code'] ?? ''}';
    final price = m['price'];
    if (!RegExp(r'^\d{6}$').hasMatch(code)) return null;
    if (price is! num || price <= 0) return null;
    double? d(Object? v) => v is num ? v.toDouble() : null;
    return SnapshotRow(
      code: code,
      name: '${m['name'] ?? ''}',
      price: price.toDouble(),
      changePct: d(m['change_pct']) ?? 0,
      prevClose: 0,
      turnover: d(m['turnover']),
      volumeRatio: d(m['volume_ratio']),
      amountYi: d(m['amount_yi']),
      floatCapYi: d(m['float_cap_yi']),
      pe: d(m['pe']),
      pb: d(m['pb']),
    );
  }

  /// 阶段一：拉全市场快照并粗筛。
  ///
  /// [allCodes] 是全市场代码列表（6 位纯数字）。传 null 时用内置的代码段规则
  /// 生成（主板 + 创业板 + 科创板 + 北交所），这样不依赖任何额外的股票列表接口。
  static Future<ScreenResult> screen({
    ScreenFilter filter = const ScreenFilter(),
    List<String>? allCodes,
    bool forceRefresh = false,
  }) async {
    final rows = await snapshot(forceRefresh: forceRefresh);
    final funnel = <FunnelStage>[FunnelStage('全市场快照', rows.length)];

    var cur = rows;

    // 1) 板块 / ST / 新股
    final beforeBoard = cur.length;
    cur = [
      for (final r in cur)
        if (!(filter.excludeSt && r.isSt) &&
            !(filter.excludeStar && r.board == '科创板') &&
            !(filter.excludeGem && r.board == '创业板') &&
            !(filter.excludeNew && r.isNew) &&
            (filter.boards == null || filter.boards!.contains(r.board)))
          r,
    ];
    if (cur.length != beforeBoard) {
      funnel.add(
        FunnelStage('板块/ST/新股', cur.length, dropped: beforeBoard - cur.length),
      );
    }

    // 2) 涨跌幅
    if (filter.minChangePct != null || filter.maxChangePct != null) {
      final before = cur.length;
      cur = [
        for (final r in cur)
          if ((filter.minChangePct == null ||
                  r.changePct >= filter.minChangePct!) &&
              (filter.maxChangePct == null ||
                  r.changePct <= filter.maxChangePct!))
            r,
      ];
      funnel.add(FunnelStage('涨跌幅', cur.length, dropped: before - cur.length));
    }

    // 3) 换手率
    if (filter.minTurnover != null || filter.maxTurnover != null) {
      final before = cur.length;
      cur = [
        for (final r in cur)
          if (r.turnover != null &&
              (filter.minTurnover == null ||
                  r.turnover! >= filter.minTurnover!) &&
              (filter.maxTurnover == null ||
                  r.turnover! <= filter.maxTurnover!))
            r,
      ];
      funnel.add(FunnelStage('换手率', cur.length, dropped: before - cur.length));
    }

    // 4) 成交额
    if (filter.minAmountYi != null) {
      final before = cur.length;
      cur = [
        for (final r in cur)
          if (r.amountYi != null && r.amountYi! >= filter.minAmountYi!) r,
      ];
      funnel.add(FunnelStage('成交额', cur.length, dropped: before - cur.length));
    }

    // 5) 市值
    if (filter.minMarketCapYi != null || filter.maxMarketCapYi != null) {
      final before = cur.length;
      cur = [
        for (final r in cur)
          if (r.floatCapYi != null &&
              (filter.minMarketCapYi == null ||
                  r.floatCapYi! >= filter.minMarketCapYi!) &&
              (filter.maxMarketCapYi == null ||
                  r.floatCapYi! <= filter.maxMarketCapYi!))
            r,
      ];
      funnel.add(FunnelStage('市值', cur.length, dropped: before - cur.length));
    }

    // 6) PE
    if (filter.minPe != null || filter.maxPe != null) {
      final before = cur.length;
      cur = [
        for (final r in cur)
          if (r.pe != null &&
              (filter.minPe == null || r.pe! >= filter.minPe!) &&
              (filter.maxPe == null || r.pe! <= filter.maxPe!))
            r,
      ];
      funnel.add(FunnelStage('PE', cur.length, dropped: before - cur.length));
    }

    return ScreenResult(
      rows: cur,
      totalScanned: rows.length,
      funnel: funnel,
      errors: _cacheErrors,
      cached: !forceRefresh && _cache != null,
    );
  }

  /// 拉全市场快照（带缓存）。
  static Future<List<SnapshotRow>> snapshot({bool forceRefresh = false}) async {
    final at = _cacheAt;
    final hit = _cache;
    if (!forceRefresh &&
        hit != null &&
        at != null &&
        DateTime.now().difference(at) < snapshotTtl) {
      return hit;
    }
    // 内存没有就找磁盘：冷启动也能秒开
    if (!forceRefresh) {
      final disk = _readDisk(snapshotTtl);
      if (disk != null) {
        _cache = disk;
        _cacheAt = DateTime.now();
        return disk;
      }
    }
    final codes = _allCodes();
    final out = <SnapshotRow>[];
    final errors = <String>[];
    // 切成批次
    final batches = <List<String>>[];
    for (var i = 0; i < codes.length; i += batchSize) {
      batches.add(codes.sublist(i, (i + batchSize).clamp(0, codes.length)));
    }

    // 并发抓取：每轮 [concurrency] 批并发，轮间留 [batchGap]。
    //
    // ★ 为什么不是全并发：62 批一次性打出去，腾讯会开始丢连接
    //   （实测拿到 875/1000 条）。按 12 批一轮既有速度又稳。
    //   单个 HttpClient 复用连接，比每批新建快得多。
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      for (var i = 0; i < batches.length; i += concurrency) {
        final chunk = batches.sublist(
          i,
          (i + concurrency).clamp(0, batches.length),
        );
        final results = await Future.wait(
          chunk.map(
            (b) => _fetchBatch(client, b).catchError((Object e) {
              errors.add('批 ${batches.indexOf(b) + 1} 失败：$e');
              return const <SnapshotRow>[];
            }),
          ),
        );
        for (final r in results) {
          out.addAll(r);
        }
        if (i + concurrency < batches.length) {
          await Future<void>.delayed(batchGap);
        }
      }
    } finally {
      client.close(force: true);
    }
    // 只缓存「成功拿到相当数量」的结果：全失败时不能把空列表缓存 30 秒，
    // 否则用户点一次刷新失败，接下来半分钟都是空的。
    if (out.length > 500) {
      _cache = out;
      _cacheAt = DateTime.now();
      _cacheErrors = errors;
      _writeDisk(out);
    }
    return out;
  }

  /// 取一批行情。
  static Future<List<SnapshotRow>> _fetchBatch(
    HttpClient client,
    List<String> codes,
  ) async {
    final q = codes.map(_prefixed).join(',');
    final req = await client.getUrl(Uri.parse('https://qt.gtimg.cn/q=$q'));
    req.headers.set(
      'User-Agent',
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36',
    );
    req.headers.set('Referer', 'https://gu.qq.com/');
    final resp = await req.close();
    if (resp.statusCode != 200) throw StateError('HTTP ${resp.statusCode}');
    final bytes = await resp.fold<BytesBuilder>(
      BytesBuilder(),
      (b, d) => b..add(d),
    );
    // ★ 腾讯实时接口返回 **GBK**。必须用 gbk_bytes.decode：
    //   utf8.decode 会抛 Missing extension byte，而 String.fromCharCodes
    //   会把「贵州茅台」解成乱码（实测 5744/6186 只名字全废）。
    //   注意 gbk.decode 也不行——项目里 data-sources.md 记着实测输出仍是乱码。
    final text = gbk_bytes.decode(bytes.takeBytes());
    return _parseBatch(text);
  }

  static List<SnapshotRow> _parseBatch(String text) {
    final out = <SnapshotRow>[];
    for (final line in text.split('\n')) {
      final eq = line.indexOf('="');
      if (eq < 0) continue;
      final end = line.lastIndexOf('"');
      if (end <= eq + 2) continue;
      final f = line.substring(eq + 2, end).split('~');
      if (f.length < 40) continue;
      final code = f[2].trim();
      if (!RegExp(r'^\d{6}$').hasMatch(code)) continue;
      final price = _d(f[3]);
      if (price == null || price <= 0) continue; // 停牌 / 无报价
      final prev = _d(f[4]) ?? 0;

      out.add(
        SnapshotRow(
          code: code,
          name: _fixName(f[1]),
          price: price,
          changePct: _d(f[32]) ?? (prev > 0 ? (price - prev) / prev * 100 : 0),
          prevClose: prev,
          open: _d(f[5]),
          high: _d(f[33]),
          low: _d(f[34]),
          turnover: _ratio(f[38]),
          volumeRatio: _ratio(f[49]),
          // 腾讯 f[37] 单位是万元
          amountYi: _d(f[37]) == null ? null : _d(f[37])! / 10000,
          floatCapYi: _ratio(f[44]),
          totalCapYi: _ratio(f[45]),
          pe: _ratio(f[39]),
          pb: _ratio(f[46]),
          quoteTime: f[30],
        ),
      );
    }
    return out;
  }

  /// 名称清洗：去掉首尾空白与不可见字符。
  ///
  /// 解码已经是 GBK，不会再有乱码；这里只处理腾讯偶尔带的空格。
  static String _fixName(String raw) =>
      raw.replaceAll(RegExp(r'[\s\u00a0]+'), '').trim();

  static String _prefixed(String code) {
    if (code.startsWith('6')) return 'sh$code';
    if (code.startsWith('0') || code.startsWith('3')) return 'sz$code';
    if (code.startsWith('4') || code.startsWith('8') || code.startsWith('9')) {
      return 'bj$code';
    }
    return 'sh$code';
  }

  /// 内置的全市场代码段。
  ///
  /// 不依赖额外的「股票列表」接口——那样多一次请求、多一个失败点。
  /// 无效代码（没上市、已退市）会被腾讯返回空行，自动过滤掉。
  ///
  /// 覆盖：
  ///  - 沪市主板 600000–605999
  ///  - 科创板   688000–689999
  ///  - 深市主板 000001–003999
  ///  - 创业板   300000–301999
  ///  - 北交所   430000–439999 / 830000–839999 / 870000–879999 / 920000–929999
  static List<String> _allCodes() {
    final out = <String>[];
    void range(int from, int to) {
      for (var i = from; i <= to; i++) {
        out.add(i.toString().padLeft(6, '0'));
      }
    }

    range(600000, 605999);
    range(688000, 689999);
    range(1, 3999);
    range(300000, 301999);
    range(430000, 439999);
    range(830000, 839999);
    range(870000, 879999);
    range(920000, 929999);
    return out;
  }

  static double? _d(String? s) => parseNum(s);

  /// 比率为 0 时当成「没有」：ETF / 指数的 PE、PB 接口给 0.00，
  /// 显示成「0 倍市盈率」会误导（金融上不存在 0 倍）。
  static double? _ratio(String? s) => parseRatio(s);
}

// ---------------------------------------------------------------------------
// 阶段二：对粗筛结果拉 K 线跑公式
// ---------------------------------------------------------------------------

/// 阶段二的执行器。
///
/// 为什么单独一个类而不是塞进 [MarketFunnel]：阶段一要能脱离 K 线跑
/// （快照够用），阶段二必须联网拉 K 线。分开之后单测可以只测阶段一。
class DeepScanner {
  DeepScanner._();

  /// 一次最多深扫多少只。
  ///
  /// 640 根日线 × 每只约 0.3 秒，50 只 ≈ 15 秒。再多用户就等不起了。
  /// 超出的部分不是静默丢弃——返回里会写明「还有 N 只未深扫」。
  static const maxDeep = 50;

  /// 深扫并发。K 线接口比批量行情敏感，给 4。
  static const deepConcurrency = 4;

  /// 深扫拉多少根日线。
  ///
  /// **不是 640**。640 是缠论的口径（BARSLAST/SUMBACK 依赖左侧历史，
  /// 见 chanlun.dart 顶部），而选股公式最长只用到 MA60 —— 250 根绰绰有余。
  ///
  /// 实测同一只股票：
  ///   640 根 → 1.42s / 44KB
  ///   250 根 → 0.72s / 19KB
  /// 50 只深扫从 18 秒降到 9 秒。
  ///
  /// ★ 只有「跑公式选股」用这个值。要分析缠论结构必须用 640 根
  ///   （`chanBarCount`），两者不能混。
  static const screenBarCount = 250;

  /// 对 [rows] 逐只拉日线并跑公式。
  ///
  /// [formula] 是通达信公式原文。为空时只拉 K 线不算指标（用于「先看看
  /// 这批票的缠论结构」这类场景）。
  ///
  /// [loader] 是取 K 线的函数，签名 `(code) => bars`。注入而不是直接 import
  /// `stock_source`，这样本文件能被纯 Dart 单测覆盖。
  static Future<List<DeepRow>> scan({
    required List<SnapshotRow> rows,
    String? formula,
    required Future<List<Bar>?> Function(String code) loader,
    int limit = maxDeep,
  }) async {
    final targets = rows.take(limit).toList();
    final out = <DeepRow>[];
    for (var i = 0; i < targets.length; i += deepConcurrency) {
      final chunk = targets.sublist(
        i,
        (i + deepConcurrency).clamp(0, targets.length),
      );
      final results = await Future.wait(
        chunk.map((r) => _one(r, formula, loader)),
      );
      out.addAll(results);
    }
    return out;
  }

  static Future<DeepRow> _one(
    SnapshotRow row,
    String? formula,
    Future<List<Bar>?> Function(String) loader,
  ) async {
    List<Bar>? bars;
    try {
      bars = await loader(row.code);
    } catch (e) {
      return DeepRow(row: row, error: '拉 K 线失败：$e');
    }
    if (bars == null || bars.isEmpty) {
      return DeepRow(row: row, error: '没有 K 线数据（可能停牌或新股）');
    }
    if (bars.length < 60) {
      // 60 根都不到，均线类指标全是噪声，缠论更不成立
      return DeepRow(
        row: row,
        error: 'K 线只有 ${bars.length} 根，不足以计算（至少要 60 根）',
        bars: bars.length,
      );
    }
    if (formula == null || formula.trim().isEmpty) {
      return DeepRow(row: row, bars: bars.length);
    }
    try {
      final result = runFormula(
        formula,
        barsToOhlcv(bars),
        symbol: row.code,
        name: row.name,
      );
      if (result.errors.isNotEmpty) {
        return DeepRow(
          row: row,
          bars: bars.length,
          error: '公式报错：${result.errors.first.message}',
        );
      }
      if (result.hasUnknownFunctions) {
        // 未实现的函数一律返回 NaN→0，跑出来的数看着正常但其实是 0。
        // 必须说出来，否则用户以为筛出来的是真信号。
        return DeepRow(
          row: row,
          bars: bars.length,
          error: '公式用了未实现的函数：${result.unknownFunctions.join('、')}',
        );
      }
      final metrics = <String, double?>{};
      final signals = <String>[];
      for (final e in result.data.entries) {
        // 跳过原始 OHLCV，只留公式自己定义的变量
        if (const {'O', 'H', 'L', 'C', 'V', 'AMT'}.contains(e.key)) continue;
        final series = e.value;
        if (series.isEmpty) continue;
        final last = series[series.length - 1];
        metrics[e.key] = last.isFinite
            ? double.parse(last.toStringAsFixed(4))
            : null;
        // 布尔型信号：末值为 1 视为命中
        if (last == 1.0) signals.add(e.key);
      }
      return DeepRow(
        row: row,
        metrics: metrics,
        signals: signals,
        bars: bars.length,
      );
    } catch (e) {
      return DeepRow(row: row, bars: bars.length, error: '公式执行异常：$e');
    }
  }
}

/// 把 K 线序列转成公式解释器要的 Map。
///
/// 键用小写 `o/h/l/c/v`：`runFormula` 内部会转成大写并支持 `CLOSE` 等别名。
Map<String, Float64List> barsToOhlcv(List<Bar> bars) {
  final n = bars.length;
  final o = Float64List(n);
  final h = Float64List(n);
  final l = Float64List(n);
  final c = Float64List(n);
  final v = Float64List(n);
  for (var i = 0; i < n; i++) {
    final b = bars[i];
    o[i] = b.o;
    h[i] = b.h;
    l[i] = b.l;
    c[i] = b.c;
    v[i] = b.v;
  }
  return {'o': o, 'h': h, 'l': l, 'c': c, 'v': v};
}

// ---------------------------------------------------------------------------
// 快路径：常见查询不必扫全市场
// ---------------------------------------------------------------------------

/// 快路径：用专用接口拿「涨停池」，比全市场扫描快两个数量级。
///
/// ## 为什么值得单独做
///
/// 「今天有哪些涨停」是最常见的选股问题之一。走全市场扫描要
/// 62 批请求、15 秒；而东财涨停池**一次请求 0.17 秒**就返回全部涨停股，
/// 还自带连板数、换手、所属行业——这些全市场快照里没有。
///
/// 实测 2026-12-09：涨停池 26 只，0.17 秒。
///
/// ## 三条纪律
///
///  1. **只在能覆盖时才走快路径。** 用户加了「成交额 > 5 亿」这类条件时，
///     涨停池也能过滤（它带 amount），但「涨跌幅 -3% 到 3%」这种条件
///     涨停池天然不满足，必须走全市场。判定见 [canUseLimitUpPool]。
///  2. **失败就退回全市场**，不要让快路径变成新的单点故障。
///  3. **注明数据来源**，用户要知道这份结果是涨停池还是全市场扫出来的。
class FastPath {
  FastPath._();

  /// 东财涨停池接口。返回的字段：
  ///  `c` 代码 / `n` 名称 / `p` 价格×100 / `zdp` 涨跌幅 / `amount` 成交额(元)
  ///  `ltsz` 流通市值(元) / `hs` 换手率 / `lbc` 连板数 / `hybk` 行业
  static const _limitUpUrl = 'https://push2ex.eastmoney.com/getTopicZTPool';

  /// 能否用涨停池覆盖这个筛选。
  ///
  /// 判据：条件必须**只包含涨停股一定满足的**约束。
  /// 涨停股涨幅 ≥ 9.8%（ST 5%），所以：
  ///  - `minChangePct > 9.8` → 不满足（涨停也够不到）
  ///  - `maxChangePct < 9.8` → 不满足（涨停股全被排除）
  ///  - 其余区间条件（换手/成交额/市值）涨停池都带，可以本地过滤
  static bool canUseLimitUpPool(ScreenFilter f) {
    // 涨跌幅区间把涨停排除掉了，就不能用
    if (f.maxChangePct != null && f.maxChangePct! < 9.8) return false;
    if (f.minChangePct != null && f.minChangePct! > 9.8) return false;
    // 板块排除：涨停池不带板块字段，只能靠代码段本地判，这里保守起见
    // 只要用户排除了创业板/科创板，仍然可以（代码段能判），所以不排除
    return true;
  }

  /// 拉涨停池并转成 [SnapshotRow]。
  ///
  /// [date] 为 `yyyyMMdd`；不传则用今天。
  static Future<List<SnapshotRow>?> limitUpPool({
    String? date,
    int limit = 200,
  }) async {
    final d = date ?? _todayCompact();
    final url = Uri.parse(
      '$_limitUpUrl?ut=7eea3edcaed734bea9cbfc24409ed989'
      '&dpt=wz.ztzt&Pageindex=0&pagesize=$limit&sort=fbt%3Aasc&date=$d',
    );
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(url);
      req.headers.set('User-Agent', 'Mozilla/5.0 (Linux; Android 13)');
      req.headers.set('Referer', 'https://quote.eastmoney.com/');
      final resp = await req.close();
      if (resp.statusCode != 200) return null;
      final body = await resp.transform(utf8.decoder).join();
      final j = jsonDecode(body);
      if (j is! Map) return null;
      final data = j['data'];
      if (data is! Map) return null;
      final pool = data['pool'];
      if (pool is! List) return null;

      final out = <SnapshotRow>[];
      for (final e in pool) {
        if (e is! Map) continue;
        final code = '${e['c'] ?? ''}'.trim();
        if (!RegExp(r'^\d{6}$').hasMatch(code)) continue;
        // 价格单位是「分」，成交额/市值是「元」
        final price = parseNum('${e['p']}');
        final amount = parseNum('${e['amount']}');
        final ltsz = parseNum('${e['ltsz']}');
        if (price == null || price <= 0) continue;
        out.add(
          SnapshotRow(
            code: code,
            name: '${e['n'] ?? code}',
            price: price / 100,
            changePct: parseNum('${e['zdp']}') ?? 0,
            prevClose: 0,
            turnover: parseNum('${e['hs']}'),
            amountYi: amount == null ? null : amount / 1e8,
            floatCapYi: ltsz == null ? null : ltsz / 1e8,
            // 连板数塞进量比字段是错的，这里不用它；
            // 需要连板数请用 market_overview 的 limit_up 模块。
          ),
        );
      }
      return out;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static String _todayCompact() {
    final now = nowCst();
    final m = now.month < 10 ? '0${now.month}' : '${now.month}';
    final d = now.day < 10 ? '0${now.day}' : '${now.day}';
    return '${now.year}$m$d';
  }
}

/// 宽容的数字解析：空、`-`、非有限值都返回 null。
double? parseNum(String? s) {
  if (s == null || s.isEmpty || s == '-') return null;
  final v = double.tryParse(s);
  if (v == null || !v.isFinite) return null;
  return v;
}

/// 比率为 0 时当成「没有」。
///
/// ETF / 指数的 PE、PB 接口给 0.00，显示成「0 倍市盈率」会误导
/// （金融上不存在 0 倍）。
double? parseRatio(String? s) {
  final v = parseNum(s);
  if (v == null || v == 0) return null;
  return v;
}

/// 对一批快照行应用 [ScreenFilter]。
///
/// 抽成公共函数是为了让**快路径和全市场扫描用同一套过滤逻辑**——
/// 两份实现迟早会漂移，出现「走快路径时条件没生效」这种最难查的 bug。
///
/// 判据：字段缺失时**不通过**（缺数据不能假装满足条件）。
/// 唯一的例外是 [ScreenFilter.excludeSt] 这类排除开关，它们只看已有信息。
List<SnapshotRow> applyScreenFilter(List<SnapshotRow> rows, ScreenFilter f) {
  return [
    for (final r in rows)
      if (_passesFilter(r, f)) r,
  ];
}

bool _passesFilter(SnapshotRow r, ScreenFilter f) {
  if (f.excludeSt && r.isSt) return false;
  if (f.excludeGem && r.board == '创业板') return false;
  if (f.excludeStar && r.board == '科创板') return false;
  if (f.excludeNew && r.isNew) return false;
  if (f.boards != null && !f.boards!.contains(r.board)) return false;

  if (f.minChangePct != null && r.changePct < f.minChangePct!) return false;
  if (f.maxChangePct != null && r.changePct > f.maxChangePct!) return false;
  if (f.minTurnover != null &&
      (r.turnover == null || r.turnover! < f.minTurnover!)) {
    return false;
  }
  if (f.maxTurnover != null &&
      (r.turnover == null || r.turnover! > f.maxTurnover!)) {
    return false;
  }
  if (f.minAmountYi != null &&
      (r.amountYi == null || r.amountYi! < f.minAmountYi!)) {
    return false;
  }
  if (f.minMarketCapYi != null &&
      (r.floatCapYi == null || r.floatCapYi! < f.minMarketCapYi!)) {
    return false;
  }
  if (f.maxMarketCapYi != null &&
      (r.floatCapYi == null || r.floatCapYi! > f.maxMarketCapYi!)) {
    return false;
  }
  if (f.minPe != null && (r.pe == null || r.pe! < f.minPe!)) return false;
  if (f.maxPe != null && (r.pe == null || r.pe! > f.maxPe!)) return false;
  return true;
}

/// 选股面板打开时该不该自动扫描。
///
/// 抽到逻辑层是为了能被纯 Dart 单测覆盖——这条规则有明确的产品理由，
/// 不该只写在 `initState` 的注释里：
///
/// **打开就扫，不让用户面对空列表。** 交互上用户想的是「今天有什么值得
/// 看的」，不是「我要配置一个筛选器」。让他先填条件再点运行，等于把
/// 配置负担甩给用户。
///
/// 三种情况不自动扫：
///  - 已有结果：从别的页切回来不该重扫（15 秒的等待不该重复付）
///  - 正在扫描：避免重复请求
///  - 上次失败：避免一进来就反复打网络，等用户手动点重试
bool shouldAutoScan({
  required bool hasResult,
  required bool running,
  required bool hadError,
}) {
  if (running) return false;
  if (hasResult) return false;
  if (hadError) return false;
  return true;
}
