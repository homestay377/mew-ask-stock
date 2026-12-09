/// 行情数据层：A 股 / 港股 / 美股指数 / 伦敦金银。
///
/// 口径与接口选择依据 `docs/data-sources.md`（本机实测，不是照搬旧笔记）：
///  - K 线走腾讯 `fqkline`（日/周/月）和 `mkline`（分钟），UTF-8，稳定
///  - 分钟线必须用 `ifzq.gtimg.cn`，`web.ifzq` 会 302 到 `web3` 然后超时
///  - 实时快照是 **GBK**，必须 `gbk_bytes.decode`
///  - 东财 `push2` 会超时，实时改用 `push2delay`；K 线用 `push2his`
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gbk_codec/gbk_codec.dart';

import '../core/net.dart';
import 'chanlun.dart';
import 'clean_bars.dart';
import 'source_health.dart';
import 'data_quality.dart';
import 'minute.dart';
import 'numbers.dart';
import 'stock_fundamental.dart';
import 'stock_search.dart';

/// 取数失败。消息面向用户，不要暴露堆栈。
class StockDataError implements Exception {
  StockDataError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一个周期的 K 线集合。
class KlineSeries {
  KlineSeries({
    required this.symbol,
    required this.name,
    required this.period,
    required this.bars,
    this.source = 'tencent',
    this.fallbackReason,
    DateTime? fetchedAt,
    this.fromCache = false,
    this.cacheAge,
  }) : fetchedAt = fetchedAt ?? DateTime.now();

  final String symbol;
  final String name;

  /// `day` / `week` / `month` / `m60` / `m30` / `m15` / `m5`
  final String period;
  final List<Bar> bars;

  /// 数据来源：`tencent`（前复权）、`sina`（不复权，备源）、`eastmoney`（前复权）。
  /// 备源时除权日附近会有跳空，缠论可能因此多出假信号，值得在摘要里提一句。
  final String source;

  /// 走备源时的降级原因（主源报了什么错）。主源成功时为 null。
  /// 这不是给人看的报错弹窗，是给分析层判断「要不要打折」的依据。
  final String? fallbackReason;

  /// 这批数据**真正从网络拉到的时刻**。缓存命中时不会被改写成读缓存的时刻，
  /// 否则「数据有多旧」就永远看不出来了。
  final DateTime fetchedAt;

  /// true = 来自内存/磁盘缓存，不是刚刚拉的。
  final bool fromCache;

  /// 缓存命中时的数据年龄；直接从网络拿的是 null。
  final Duration? cacheAge;

  bool get isFallback => source != 'tencent';

  /// 复权口径。**不同口径的序列不能直接拼接**——不复权的序列在除权日会有跳空。
  String get adjust => switch (source) {
    'sina' => '不复权',
    _ => '前复权',
  };

  /// 数据质量体检，惰性算一次（O(n)，640 根也就几十微秒）。
  KlineQuality get quality => _quality ??= assessBars(bars, period);
  KlineQuality? _quality;

  /// 最后一根 K 线的时间状态（收没收盘、多旧）。
  BarClock get clock => barClock(period, bars.isEmpty ? '' : bars.last.t);

  /// 缓存命中时用它打标，fetchedAt 原样保留。
  KlineSeries asCached(Duration age) => KlineSeries(
    symbol: symbol,
    name: name,
    period: period,
    bars: bars,
    source: source,
    fallbackReason: fallbackReason,
    fetchedAt: fetchedAt,
    fromCache: true,
    cacheAge: age,
  );

  /// 给降级结果补上原因，其它原样。
  KlineSeries withFallback(String? reason) => KlineSeries(
    symbol: symbol,
    name: name,
    period: period,
    bars: bars,
    source: source,
    fallbackReason: reason,
    fetchedAt: fetchedAt,
    fromCache: fromCache,
    cacheAge: cacheAge,
  );

  /// 一句话描述数据来历，摘要里直接用。
  /// 例：`腾讯 · 前复权 · 最后一根 2026-11-20 已收盘 · 拉取于 2 分钟前`
  String get provenance {
    final parts = <String>['$source · $adjust', clock.note];
    if (fromCache && cacheAge != null) {
      parts.add('读的是 ${humanAge(cacheAge!)}写入的缓存，不是刚拉的');
    } else {
      parts.add('拉取于 ${humanAge(DateTime.now().difference(fetchedAt))}');
    }
    if (fallbackReason != null) {
      parts.add('主源失败已降级：$fallbackReason');
    }
    return parts.join(' · ');
  }

  /// 存盘用：bars 压成数组，比对象省一半以上体积。
  /// `fetchedAt` 必须存：不然冷启动读缓存时，分不清这是刚拉的还是三天前的。
  Map<String, dynamic> toDisk() => {
    'symbol': symbol,
    'name': name,
    'period': period,
    'source': source,
    'fetchedAt': fetchedAt.toUtc().toIso8601String(),
    if (fallbackReason != null) 'fallbackReason': fallbackReason,
    'bars': [
      for (final b in bars) [b.t, b.o, b.h, b.l, b.c, b.v, b.amount],
    ],
  };

  static KlineSeries? fromDisk(Map<String, dynamic> j) {
    final rows = j['bars'];
    if (rows is! List || rows.isEmpty) return null;
    final bars = <Bar>[];
    for (final r in rows) {
      if (r is! List || r.length < 6) continue;
      // 第 7 位是成交额；老缓存只有 6 位，读出来是 0（= 未提供），
      // 不能当成「成交额为 0」——量价判断会因此退回成交量口径。
      double? d(Object? v) => v is num ? v.toDouble() : double.tryParse('$v');
      final o = d(r[1]);
      final h = d(r[2]);
      final l = d(r[3]);
      final c = d(r[4]);
      if (o == null || h == null || l == null || c == null) continue;
      final amt = r.length > 6 ? (d(r[6]) ?? 0.0) : 0.0;
      bars.add(Bar(o, h, l, c, v: d(r[5]) ?? 0, t: '${r[0]}', amount: amt));
    }
    if (bars.isEmpty) return null;
    return KlineSeries(
      symbol: '${j['symbol'] ?? ''}',
      name: '${j['name'] ?? ''}',
      period: '${j['period'] ?? 'day'}',
      bars: bars,
      source: '${j['source'] ?? 'tencent'}',
      fallbackReason: j['fallbackReason']?.toString(),
      // 老缓存没有这个字段 → null，读出来会标成「拉取时间未知」
      fetchedAt: DateTime.tryParse('${j['fetchedAt'] ?? ''}'),
    );
  }

  int get length => bars.length;
  Bar get last => bars.last;
  Bar get first => bars.first;

  /// 最新收盘价。
  double get close => bars.isEmpty ? 0 : bars.last.c;
}

/// 实时快照。
class Quote {
  Quote({
    required this.symbol,
    required this.name,
    required this.price,
    required this.prevClose,
    required this.open,
    required this.high,
    required this.low,
    required this.volume,
    this.amount,
    this.time,
    this.pe,
    this.pb,
    this.turnover,
    this.floatCap,
    this.totalCap,
    this.fallbackReason,
    this.source = 'tencent',
  });

  final String symbol;
  final String name;
  final double price;
  final double prevClose;
  final double open;
  final double high;
  final double low;
  final double volume;
  final double? amount;
  final String? time;

  /// 估值（腾讯快照里有，东财备源拿不到时为 null）。
  final double? pe;
  final double? pb;

  /// 主源失败时的降级原因（腾讯 → 新浪 → 东财）。
  ///
  /// 东财是**延迟行情**，字段一样但时效不同；不标出来模型会把延迟价当实时价用。
  final String? fallbackReason;

  /// 数据来自哪个源：`tencent` / `sina` / `eastmoney`。
  ///
  /// 这个字段的意义不是「记录日志」，而是让上层能给「字段缺失」做正确归因：
  /// 新浪快照根本没有 PE/PB，降级到新浪时估值必然为 null，
  /// 这时候说「该标的不适用」是错的，应该说「当前源没有这个字段」。
  final String source;

  /// 给人看的源名称。
  String get sourceLabel => switch (source) {
    'sina' => '新浪',
    'eastmoney' => '东财',
    _ => '腾讯',
  };

  /// 换手率（%）
  final double? turnover;

  /// 流通市值 / 总市值，单位「亿」。
  final double? floatCap;
  final double? totalCap;

  double get change => price - prevClose;
  double get changePct => prevClose == 0 ? 0 : (price - prevClose) / prevClose * 100;

  /// 只改来源标记，其余字段原样带上。
  Quote withFallback(String reason) => Quote(
    symbol: symbol,
    name: name,
    price: price,
    prevClose: prevClose,
    open: open,
    high: high,
    low: low,
    volume: volume,
    amount: amount,
    time: time,
    pe: pe,
    pb: pb,
    turnover: turnover,
    floatCap: floatCap,
    totalCap: totalCap,
    fallbackReason: reason,
    source: source,
  );

  /// 这份快照是不是延迟行情（东财备源）。
  bool get delayed => fallbackReason != null;
}

/// 数据源优先级以下表为准：`docs/data-source-priority.md`
/// 简版：腾讯（不封 IP） → 新浪 → 东财（**会封 IP**，只用于它独有的数据）。

const _ua = 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

/// 缠论取数建议根数：实测 400 根起结果收敛，腾讯日线最多约 640 根。
const int chanBarCount = 640;

/// 全局共享的数据源。
///
/// 面板、联动的搜索、AI 工具都走这一个实例——缓存和 TCP 连接才能真正复用。
StockSource? _shared;

/// 取全局数据源。
StockSource get sharedStockSource => _shared ??= StockSource();

/// A 股 / 指数 / 境外品种的行情访问。
class StockSource {
  StockSource({HttpClient? client})
    : _client = client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 10));

  final HttpClient _client;

  Future<void> close() {
    _client.close(force: true);
    return Future.value();
  }

  // ---------------------------------------------------------------- HTTP

  /// 整个请求（建连 + 读响应）的总超时。
  ///
  /// 原来只有 `req.close()` 那一步有 12 秒超时，**建连阶段完全没有保护**。
  /// DNS 解析卡住或 TCP 握手挂起时，`.timeout()` 还没开始计时，
  /// 请求会一直挂着——这是「莫名其妙转圈」的来源之一。
  ///
  /// 现在整条链包一个 15 秒总超时，比读超时留 3 秒余量给建连。
  static const _requestTimeout = Duration(seconds: 15);

  Future<Uint8List> _bytes(String url, {String? referer}) async {
    try {
      // 这一层用的是 dart:io HttpClient，绕开了 Net.sendRequest，
      // 所以东财请求要在这里单独过一次同一个全局闸门。腾讯/新浪不受影响。
      await EastmoneyGate.waitIfNeeded(Uri.parse(url));
      final resp = await _client
          .getUrl(Uri.parse(url))
          .then((req) {
            req.headers.set(HttpHeaders.userAgentHeader, _ua);
            req.headers.set(HttpHeaders.acceptHeader, '*/*');
            if (referer != null) req.headers.set(HttpHeaders.refererHeader, referer);
            return req.close();
          })
          .timeout(_requestTimeout);
      final builder = await resp.fold<BytesBuilder>(BytesBuilder(), (b, d) => b..add(d));
      if (resp.statusCode != 200) {
        throw StockDataError('接口返回 HTTP ${resp.statusCode}');
      }
      return builder.takeBytes();
    } on StockDataError {
      rethrow;
    } catch (e) {
      throw StockDataError('网络请求失败：$e');
    }
  }

  Future<String> _text(String url, {String? referer}) async {
    final b = await _bytes(url, referer: referer);
    return utf8.decode(b, allowMalformed: true);
  }

  /// 腾讯 / 新浪的实时接口返回 GBK。注意用 `gbk_bytes.decode`，
  /// `gbk.decode` 实测会输出乱码。
  Future<String> _gbkText(String url, {String? referer}) async {
    final b = await _bytes(url, referer: referer);
    return gbk_bytes.decode(b);
  }

  // ------------------------------------------------------------ 代码规范化

  /// 把用户输入（`300274` / `sz300274`）规范成腾讯用的 `sz300274`。
  ///
  /// **按代码段判市场，不按首位数字猜。** 旧实现按首位猜，实测在这些段上全错：
  ///  - `920xxx` 北交所新段 → 旧实现给 sh/sz，腾讯返回空
  ///  - `110/111/113/118/132` 沪市可转债 → 旧实现给 sz，名称丢失
  ///  - `51x/56x/58x` 沪市 ETF → 旧实现给 sz，名称丢失
  ///  - `000688` 科创50指数 → 旧实现给 sz，取到「国城矿业」
  ///
  /// 判定顺序：指数白名单 → 北交所 → 可转债 → 沪市 → 深市。
  /// 白名单必须最先判：同一个 6 位数字在沪深两边可能都存在。
  String normalize(String input) {
    final s = input.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    if (s.isEmpty) throw StockDataError('股票代码不能为空');

    // 已带前缀：前缀与代码段矛盾时以代码段为准，避免上游错误传染
    final m = RegExp(r'^(sh|sz|bj)(\d{6})$').firstMatch(s);
    if (m != null) {
      final six = m.group(2)!;
      return '${_marketOf(six, declared: m.group(1)!).prefix}$six';
    }

    // 境外品种原样透传：腾讯用 usAAPL / hk00700 这类代码
    final us = RegExp(r'^(us|hk)([a-z]+\.?[a-z]*|\d{4,5})$').firstMatch(s);
    if (us != null) return s;

    if (RegExp(r'^\d{6}$').hasMatch(s)) {
      return '${_marketOf(s).prefix}$s';
    }

    throw StockDataError('无法识别的代码「$input」，请用 6 位数字或 sh/sz/bj 前缀');
  }

  /// 指数白名单：这些代码在沪深两边都可能存在，必须显式指定市场。
  /// 不做白名单就会出现「000688 → 国城矿业」这种事。
  ///
  /// `000001` 刻意**不**放进白名单：它既是上证指数也是平安银行，
  /// 用户输入 000001 时几乎都是指平安银行。要上证指数请写「上证指数」或 sh000001。
  static const _indexSh = <String>{'000010', '000016', '000300', '000688', '000852', '000905', '000906', '000985'};

  /// 判定 6 位代码属于哪个市场。
  ///
  /// [declared] 是调用方给的前缀，只在判不出来时兜底。
  static ({String prefix, String label}) _marketOf(String six, {String? declared}) {
    // 1) 指数白名单优先级最高
    if (_indexSh.contains(six)) return (prefix: 'sh', label: '指数');
    if (six.startsWith('399')) return (prefix: 'sz', label: '指数');

    // 2) 北交所：4xx/8xx 老段，920xxx 新段（东财有完整 K 线）
    if (six.startsWith('4') || six.startsWith('8') || six.startsWith('920')) {
      return (prefix: 'bj', label: '北交所');
    }

    // 3) 可转债：沪 110/111/113/118/132，深 123/127/128
    if (RegExp(r'^1(1[0138]|32)').hasMatch(six)) return (prefix: 'sh', label: '沪市可转债');
    if (RegExp(r'^12[378]').hasMatch(six)) return (prefix: 'sz', label: '深市可转债');

    // 4) 沪市：6xx 股票、900 B股、5xx 基金
    if (six.startsWith('6') || six.startsWith('900') || six.startsWith('5')) {
      return (prefix: 'sh', label: '沪市');
    }

    // 5) 深市：0xx/2xx/3xx 股票，15x/16x/18x 基金
    if (six.startsWith('0') || six.startsWith('2') || six.startsWith('3')) {
      return (prefix: 'sz', label: '深市');
    }
    if (RegExp(r'^1[5-8]').hasMatch(six)) return (prefix: 'sz', label: '深市基金');

    // 6) 判不出来：用调用方给的前缀，没有就报错，不猜
    if (declared != null) return (prefix: declared, label: '未知');
    throw StockDataError('无法判断「$six」属于哪个市场，请显式加 sh/sz/bj 前缀');
  }

  // ------------------------------------------------------------- K 线

  static const _periodMap = <String, String>{
    'day': 'day',
    'd': 'day',
    '日': 'day',
    '日线': 'day',
    'week': 'week',
    'w': 'week',
    '周': 'week',
    '周线': 'week',
    'month': 'month',
    'm': 'month',
    '月': 'month',
    '月线': 'month',
    'm60': 'm60',
    '60': 'm60',
    '60min': 'm60',
    'm30': 'm30',
    '30': 'm30',
    '30min': 'm30',
    'm15': 'm15',
    '15': 'm15',
    '15min': 'm15',
    'm5': 'm5',
    '5': 'm5',
    '5min': 'm5',
  };

  /// 把用户写法映射成标准周期名。
  static String normalizePeriod(String p) {
    final key = p.trim().toLowerCase();
    final v = _periodMap[key];
    if (v == null) {
      throw StockDataError('不支持的周期「$p」，可用：日线/周线/月线/60/30/15/5 分钟');
    }
    return v;
  }

  /// 拉 K 线。腾讯为主源（前复权），失败自动降级到新浪。
  ///
  /// [count] 默认 640（缠论建议值）。分钟线单次上限较低，会自动取实际返回。
  ///
  /// **为什么需要降级**：腾讯的 `web.ifzq` 域名曾经对 K 线接口返回 501
  /// （WAF 拦截），整个面板就刷不出图。多挂一个源，单点故障不至于全停。
  Future<KlineSeries> kline(String symbol, {String period = 'day', int count = chanBarCount}) async {
    final code = normalize(symbol);
    final p = normalizePeriod(period);

    // 三级降级：腾讯（前复权，最快最稳）→ 新浪（不复权）→ 东财（前复权，连接不稳）
    //
    // ★ 每个源都过一层健康检查：连续失败 3 次的源会熔断 60 秒，
    //   期间直接跳过，不再白等 12 秒超时。腾讯挂了的场景下，
    //   批量扫 20 只股票从 4 分钟降到几十秒。
    final errors = <String>[];
    final sources = <(String, Future<KlineSeries> Function())>[
      ('tencent', () => _klineTencent(code, p, count)),
      ('sina', () => _klineSina(code, p, count)),
      ('eastmoney', () => _klineEastmoney(code, p, count)),
    ];
    for (final (name, fetcher) in sources) {
      // 熔断中：直接跳过，但要在 errors 里留痕（不然模型不知道为什么降级）
      if (!DataSourceHealth.isAvailable(name, 'kline')) {
        final remain = DataSourceHealth.cooldownRemaining(name, 'kline');
        errors.add('$name 熔断中（剩 ${remain}s）');
        continue;
      }
      try {
        final raw = await _retryOnce(fetcher);
        DataSourceHealth.recordSuccess(name, 'kline');
        // ★ 统一净化：三个源各自只挡「明显非法」，挡不住重复/倒序/OHLC 不自洽。
        //   在这里兜一次，下游（缠论、指标、摘要）拿到的就一定是干净序列。
        final cleaned = _clean(raw, p);
        // 降级成功也要留痕：主源挂了这件事必须传到分析层，
        // 不然模型会把「新浪不复权数据」当成腾讯的连续序列来解读。
        return errors.isEmpty ? cleaned : cleaned.withFallback(errors.join('；'));
      } catch (e) {
        DataSourceHealth.recordFailure(name, 'kline', e);
        errors.add('$e');
      }
    }
    throw StockDataError('行情源都失败了：${errors.join('；')}');
  }

  /// 对一批 K 线做统一净化，结果换掉 bars，其余元信息原样保留。
  ///
  /// 净化掉的根数记在 `fallbackReason` 之外的地方没有意义——
  /// 用户要看的是结论，不是「丢了几根」。这里只保证数据干净。
  static KlineSeries _clean(KlineSeries s, String period) {
    final r = cleanBars(s.bars, period: period);
    if (!r.changed) return s;
    // 净化后一根不剩：说明源给的全是废数据，让上层走降级
    if (r.bars.isEmpty) throw StockDataError('${s.symbol} 的 K 线净化后为空');
    return KlineSeries(
      symbol: s.symbol,
      name: s.name,
      period: s.period,
      bars: r.bars,
      source: s.source,
      fallbackReason: s.fallbackReason,
      fetchedAt: s.fetchedAt,
      fromCache: s.fromCache,
      cacheAge: s.cacheAge,
    );
  }

  /// 同一个源内先重试一次再降级。
  ///
  /// 原来一次失败就直接跳到下一个源：网络抖一下，腾讯（前复权）就掉到
  /// 新浪（不复权），整个分析口径跟着变。多等 250ms 往往就回来了。
  Future<KlineSeries> _retryOnce(Future<KlineSeries> Function() fetcher) async {
    Object? last;
    for (var i = 0; i <= sourceRetries; i++) {
      try {
        return await fetcher();
      } catch (e) {
        last = e;
        // ★ 按错误类型决定要不要重试，不是「一律重试」。
        //
        //   旧逻辑只挡了「不支持/非法/无法识别」，403 限流照样重试一次——
        //   越重试封得越狠，这是自杀。现在限流立刻放弃，让降级链往下走。
        final kind = classifyError(e);
        if (!kind.retryable) break;
        if (i < sourceRetries) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
    }
    throw last ?? StockDataError('未知错误');
  }

  /// 每个源额外重试的次数。
  static const sourceRetries = 1;

  // ------------------------------------------------------------ 东财（第三源）

  /// 东财 klt 参数。日/周/月是 101/102/103，分钟直接用数字。
  static const _emKlt = <String, int>{'day': 101, 'week': 102, 'month': 103, 'm60': 60, 'm30': 30, 'm15': 15, 'm5': 5};

  /// 东财 K 线（**前复权**，fqt=1）。
  ///
  /// 字段顺序与腾讯一致：`日期,开,收,高,低,量`，量单位也是「手」。
  /// 连接不太稳定（实测有约 1/3 概率连不上），所以排在最后。
  Future<KlineSeries> _klineEastmoney(String code, String p, int count) async {
    final klt = _emKlt[p];
    if (klt == null) throw StockDataError('东财源不支持周期 $p');

    // secid：沪市前缀 1，深市/北交所前缀 0
    final market = code.startsWith('sh') ? '1' : '0';
    final num = code.substring(2);
    final url =
        'https://push2his.eastmoney.com/api/qt/stock/kline/get'
        '?secid=$market.$num&fields1=f1,f2&fields2=f51,f52,f53,f54,f55,f56,f57'
        '&klt=$klt&fqt=1&end=20500101&lmt=$count';

    final body = await _text(url, referer: 'https://quote.eastmoney.com/');
    final root = jsonDecode(body);
    final data = root is Map ? root['data'] : null;
    if (data is! Map) throw StockDataError('东财没有返回数据');

    final name = data['name']?.toString() ?? code;
    final rows = data['klines'];
    if (rows is! List || rows.isEmpty) throw StockDataError('东财没有 K 线数据');

    final bars = <Bar>[];
    for (final r in rows) {
      if (r is! String) continue;
      final f = r.split(',');
      if (f.length < 6) continue;
      final o = _d(f[1]);
      final c = _d(f[2]);
      final h = _d(f[3]);
      final l = _d(f[4]);
      final v = _d(f[5]);
      // f57 = 成交额（元）。东财是唯一带成交额的 K 线源。
      final amt = f.length > 6 ? (_d(f[6]) ?? 0.0) : 0.0;
      if (o == null || c == null || h == null || l == null) continue;
      // ★ 必须丢掉负价/零价：前复权会把早期价格算成负数
      //   （实测 sh600036 周线 1245 根里 605 根负价），
      //   负价上算出来的笔和中枢没有意义。腾讯那边一直有这层过滤，东财漏了。
      if (o <= 0 || c <= 0 || h <= 0 || l <= 0) continue;
      bars.add(Bar(o, h, l, c, v: v ?? 0, t: f[0], amount: amt));
    }
    if (bars.isEmpty) throw StockDataError('东财 K 线解析后为空');

    return KlineSeries(symbol: code, name: name, period: p, bars: bars, source: 'eastmoney');
  }

  // ------------------------------------------------------------ 腾讯（主源）

  Future<KlineSeries> _klineTencent(String code, String p, int count) async {
    // ★ 不能用 startsWith('m')：month 也以 m 开头，会被误判为分钟线走 mkline 接口。
    final isMinute = RegExp(r'^m\d+$').hasMatch(p);

    final String url;
    if (isMinute) {
      // 分钟线：必须 ifzq.gtimg.cn（web.ifzq 会 302 到 web3 超时）
      url = 'https://ifzq.gtimg.cn/appstock/app/kline/mkline?param=$code,$p,,,$count';
    } else {
      // 日/周/月线：param=code,period,,,count,qfq（4 个逗号是正确格式）
      // ★ 必须用 ifzq.gtimg.cn：web.ifzq 那个域名已经被腾讯 WAF 拦成 501 了
      url = 'https://ifzq.gtimg.cn/appstock/app/fqkline/get?param=$code,$p,,,$count,qfq';
    }

    // 腾讯接口偶发返回 param error / 空 data（抖动），重试一次再判失败。
    String body = '';
    dynamic root;
    for (var attempt = 0; attempt < 2; attempt++) {
      body = await _text(url);
      root = jsonDecode(body);
      if (root is Map && root['code'] == 0 && root['data'] is Map) break;
      if (attempt == 0) await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    if (root is! Map || root['code'] != 0) {
      throw StockDataError('接口返回异常：${body.length > 120 ? body.substring(0, 120) : body}');
    }

    final data = root['data'];
    if (data is! Map) throw StockDataError('返回里没有 data 字段');
    final node = data[code];
    if (node is! Map) throw StockDataError('没有找到 $code 的行情数据');

    // 字段名可能是 qfqday / day / qfqweek / week / m60 ...
    List<dynamic>? rows;
    for (final key in ['qfq$p', p, 'qfq${p}day', '${p}day']) {
      final v = node[key];
      if (v is List && v.isNotEmpty) {
        rows = v;
        break;
      }
    }
    if (rows == null) {
      // 分钟线可能在别的键下，兜底扫描
      for (final e in node.entries) {
        final v = e.value;
        if (v is List && v.isNotEmpty && v.first is List && (v.first as List).length >= 5) {
          rows = v;
          break;
        }
      }
    }
    if (rows == null || rows.isEmpty) {
      throw StockDataError('$code 没有 $p 的 K 线数据');
    }

    final bars = <Bar>[];
    for (final r in rows) {
      if (r is! List || r.length < 5) continue;
      final t = r[0].toString();
      final o = _d(r[1]);
      final c = _d(r[2]);
      final h = _d(r[3]);
      final l = _d(r[4]);
      final v = r.length > 5 ? _d(r[5]) : 0.0;
      // 腾讯 ifzq 的 K 线只有 6 个字段（日期+OHLC+量），没有成交额。
      // 这里留 0（= 未提供），下游必须判 amount > 0 才知道能不能用。
      if (o == null || c == null || h == null || l == null) continue;
      // ★ 前复权会把早期价格算成负数：实测 sh600036 周线 2014-05-30 是 -6.051
      //   （累计分红超过当时股价）。负价格上算出来的笔和中枢没有意义，
      //   而且 assessBars 会把它报成「OHLC 不自洽」。直接丢掉这一段。
      if (o <= 0 || c <= 0 || h <= 0 || l <= 0) continue;
      bars.add(Bar(o, h, l, c, v: v ?? 0, t: t));
    }
    if (bars.isEmpty) throw StockDataError('$code 的 K 线解析后为空');

    final name = _nameFromNode(node.cast<String, dynamic>()) ?? code;
    return KlineSeries(symbol: code, name: name, period: p, bars: bars);
  }

  // ------------------------------------------------------------ 新浪（备源）

  /// 新浪 scale 参数：日 240 / 周 1200 / 月 7200，分钟直接用 5/15/30/60。
  static const _sinaScale = <String, int>{
    'day': 240,
    'week': 1200,
    'month': 7200,
    'm60': 60,
    'm30': 30,
    'm15': 15,
    'm5': 5,
  };

  /// 新浪 K 线（**不复权**）。
  ///
  /// 作为热备：字段名是显式的，不依赖 qfqday/day 这类命名猜测；
  /// 代价是不复权，除权日附近会有跳空，缠论可能因此多出假信号。
  /// 只在腾讯失败时使用，结果会在 `KlineSeries.source` 上标注。
  Future<KlineSeries> _klineSina(String code, String p, int count) async {
    final scale = _sinaScale[p];
    if (scale == null) throw StockDataError('新浪源不支持周期 $p');

    final url =
        'https://money.finance.sina.com.cn/quotes_service/api/json_v2.php/'
        'CN_MarketData.getKLineData?symbol=$code&scale=$scale&ma=no&datalen=$count';
    final body = await _text(url, referer: 'https://finance.sina.com.cn/');
    final trimmed = body.trim();
    if (trimmed.isEmpty || trimmed == 'null') {
      throw StockDataError('新浪返回空数据');
    }

    final list = jsonDecode(trimmed);
    if (list is! List || list.isEmpty) throw StockDataError('新浪返回格式异常');

    final bars = <Bar>[];
    for (final e in list) {
      if (e is! Map) continue;
      final t = e['day']?.toString() ?? '';
      final o = _d(e['open']);
      final h = _d(e['high']);
      final l = _d(e['low']);
      final c = _d(e['close']);
      // 新浪的量是「股」，腾讯是「手」，统一除以 100 好让指标口径一致
      final v = (_d(e['volume']) ?? 0) / 100;
      // 新浪 getKLineData 不返回成交额，留 0（= 未提供）。
      if (o == null || h == null || l == null || c == null) continue;
      // ★ 同样必须丢掉负价/零价：停牌日会给 0，前复权早期会给负数，
      //   两者进指标都会让 high<low 或除零，直接把整列算废。
      if (o <= 0 || h <= 0 || l <= 0 || c <= 0) continue;
      bars.add(Bar(o, h, l, c, v: v, t: t));
    }
    if (bars.isEmpty) throw StockDataError('新浪 K 线解析后为空');

    return KlineSeries(symbol: code, name: code, period: p, bars: bars, source: 'sina');
  }

  String? _nameFromNode(Map<String, dynamic> node) {
    final qt = node['qt'];
    if (qt is Map) {
      for (final v in qt.values) {
        if (v is List && v.length > 1) return v[1]?.toString();
      }
    }
    return null;
  }

  /// 宽容的数字解析。
  ///
  /// ★ 必须挡住 NaN / Infinity：`double.tryParse('NaN')` 是会成功的，
  ///   接口偶尔真会吐 "NaN" 这种值，一旦流进计算就会污染整列指标
  ///   （NaN 会顺着加减乘除传染，最后整个面板算不出东西）。
  static double? _d(Object? v) {
    if (v == null) return null;
    final d = v is num ? v.toDouble() : double.tryParse(v.toString());
    if (d == null) return null;
    return d.isFinite ? d : null;
  }

  // ------------------------------------------------------------ 实时快照

  /// 实时快照。优先级与 K 线保持一致：**腾讯 → 新浪 → 东财**。
  ///
  /// 原来只有腾讯 → 东财两级，而东财是延迟行情、且在封 IP 风险表里排最末——
  /// 等于把最不稳的源当成了唯一的备选。新浪快照是实时的，插在中间。
  ///
  /// 降级成功会写 [Quote.fallbackReason]：模型据此判断这是不是延迟价。
  /// 快照。腾讯 → 新浪 → 东财，逐级降级。
  ///
  /// ## 与旧版的差别：字段级补全，不是整条换源
  ///
  /// 旧逻辑是「腾讯失败 → 整条用新浪」。但新浪快照只有 34 个字段，
  /// **根本没有 PE/PB/换手/市值**——降级一次，估值全变 null，
  /// 摘要只能说「估值拿不到」，归因还错写成「该标的不适用」。
  ///
  /// 现在：主源给价格量能，缺的估值字段单独找东财补。
  /// 每个字段都用最合适的源，而不是一个源包打天下。
  ///
  /// 字段级补全只在**主源成功但字段为 null** 时才触发，
  /// 主源整条失败时仍然走原来的整条降级。
  Future<Quote> quote(String symbol) async {
    final code = normalize(symbol);
    final errors = <String>[];

    // 记录主源拿到的结果，后面补全时用
    Quote? primary;

    final sources = <(String, Future<Quote> Function())>[
      ('tencent', () => _quoteTencent(code)),
      ('sina', () => _quoteSina(code)),
      ('eastmoney', () => _quoteEastmoney(code)),
    ];

    for (final (name, fetcher) in sources) {
      if (!DataSourceHealth.isAvailable(name, 'quote')) {
        final remain = DataSourceHealth.cooldownRemaining(name, 'quote');
        errors.add('$name 熔断中（剩 ${remain}s）');
        continue;
      }
      try {
        final q = await _retryOnceQuote(fetcher);
        DataSourceHealth.recordSuccess(name, 'quote');
        primary = q;
        break;
      } catch (e) {
        DataSourceHealth.recordFailure(name, 'quote', e);
        errors.add('$e');
      }
    }

    if (primary == null) {
      throw StockDataError('快照源都失败了：${errors.join('；')}');
    }

    // ---------- 字段级补全 ----------
    // 主源缺哪些字段，就去找有这些字段的源补。
    // 只有「缺估值类字段」才补——价格量能这些核心字段缺了说明主源本身有问题。
    var result = primary;
    if (_needsValuation(result)) {
      final filled = await _supplementValuation(code, result);
      if (filled != null) result = filled;
    }

    if (errors.isEmpty) return result;
    return result.withFallback(errors.join('；'));
  }

  /// 估值类字段是否缺失。缺任意一个就要补。
  static bool _needsValuation(Quote q) => q.pe == null || q.pb == null || q.turnover == null || q.totalCap == null;

  /// 用东财补估值字段。
  ///
  /// 腾讯有全部估值字段但偶发为 0（ETF/指数）；新浪完全没有；
  /// 东财 push2 有 PE/PB/换手/市值，是补全的最佳来源。
  ///
  /// 返回补全后的 Quote；拿不到返回 null（保持原样）。
  Future<Quote?> _supplementValuation(String code, Quote primary) async {
    // 东财自己就是主源时不用补——它缺就是真没有
    if (primary.source == 'eastmoney') return null;
    if (!DataSourceHealth.isAvailable('eastmoney', 'quote')) return null;
    try {
      final em = await _quoteEastmoney(code);
      DataSourceHealth.recordSuccess('eastmoney', 'quote');
      // 只补空字段，已有的不动
      return Quote(
        symbol: primary.symbol,
        name: primary.name,
        price: primary.price,
        prevClose: primary.prevClose,
        open: primary.open,
        high: primary.high,
        low: primary.low,
        volume: primary.volume,
        amount: primary.amount,
        time: primary.time,
        pe: primary.pe ?? em.pe,
        pb: primary.pb ?? em.pb,
        turnover: primary.turnover ?? em.turnover,
        floatCap: primary.floatCap ?? em.floatCap,
        totalCap: primary.totalCap ?? em.totalCap,
        fallbackReason: primary.fallbackReason,
        source: primary.source,
      );
    } catch (_) {
      return null;
    }
  }

  /// 同源重试一次再降级（与 K 线一致）。
  Future<Quote> _retryOnceQuote(Future<Quote> Function() fetcher) async {
    Object? last;
    for (var i = 0; i <= sourceRetries; i++) {
      try {
        return await fetcher();
      } catch (e) {
        last = e;
        // 与 _retryOnce 同理：限流不重试，只有网络断和超时才值得再来一次
        final kind = classifyError(e);
        if (!kind.retryable) break;
        if (i < sourceRetries) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
    }
    throw last ?? StockDataError('未知错误');
  }

  /// 新浪实时快照（GBK）。
  ///
  /// 字段顺序：名称,今开,昨收,现价,最高,最低,买一,卖一,成交量(股),成交额(元),…
  /// 第 30 位是日期、31 位是时间。
  Future<Quote> _quoteSina(String code) async {
    final body = await _gbkText('https://hq.sinajs.cn/list=$code', referer: 'https://finance.sina.com.cn/');
    final m = RegExp(r'="([^"]*)"').firstMatch(body);
    final raw = m?.group(1) ?? '';
    final f = raw.split(',');
    if (f.length < 32 || f[0].isEmpty) throw StockDataError('新浪快照返回为空');
    double num_(int i) => double.tryParse(f[i]) ?? 0;
    return Quote(
      symbol: code,
      name: f[0],
      open: num_(1),
      prevClose: num_(2),
      price: num_(3),
      high: num_(4),
      low: num_(5),
      // ★ 新浪 g[8] 单位就是「股」，原样保留。
      //   旧代码在这里 `/100`，导致降级到新浪时量能缩小 100 倍（实测 sh600519：
      //   3980835 股被算成 39808 手，而腾讯给的是 3980800 股）。
      //   现在三个源统一成「股」。
      volume: num_(8),
      amount: num_(9) == 0 ? null : num_(9),
      time: f.length > 31 ? '${f[30]} ${f[31]}' : null,
      source: 'sina',
    );
  }

  Future<Quote> _quoteTencent(String code) async {
    final body = await _gbkText('https://qt.gtimg.cn/q=$code');
    final m = RegExp(r'="([^"]*)"').firstMatch(body);
    if (m == null) throw StockDataError('腾讯快照格式异常');
    final f = m.group(1)!.split('~');
    if (f.length < 40) throw StockDataError('腾讯快照字段不足');

    // 字段索引是实测出来的，不要凭印象改：
    //   [38] 换手率%  [39] 市盈率TTM  [44] 流通市值(亿)  [45] 总市值(亿)  [46] 市净率
    //
    // 估值这几个字段，0 要当成「没有」：ETF/指数的 PB 接口给的是 0.00，
    // 显示成 0 倍市盈率会误导（金融上不存在 0 倍）。
    double? ratio(int i) {
      final v = i < f.length ? _d(f[i]) : null;
      return (v == null || v == 0) ? null : v;
    }

    return Quote(
      symbol: code,
      name: f[1],
      price: _d(f[3]) ?? 0,
      prevClose: _d(f[4]) ?? 0,
      open: _d(f[5]) ?? 0,
      high: _d(f[33]) ?? 0,
      low: _d(f[34]) ?? 0,
      // ★ 三个源统一口径：volume 是「股」，amount 是「元」，市值是「亿」。
      //   腾讯 f[6] 手 → 股；f[37] 万元 → 元。
      volume: (_d(f[6]) ?? 0) * 100,
      amount: (_d(f[37]) ?? 0) * 10000,
      time: f[30],
      pe: ratio(39),
      pb: ratio(46),
      turnover: ratio(38),
      floatCap: ratio(44),
      totalCap: ratio(45),
    );
  }

  Future<Quote> _quoteEastmoney(String code) async {
    // 东财 secid：沪市前缀 1，深市/北交所前缀 0
    final market = code.startsWith('sh') ? '1' : '0';
    final num = code.substring(2);
    // ★ 用 push2 而不是 push2delay：实测 push2 完全可用且是实时行情，
    //   旧代码用延迟源，等于把延迟价当实时价讲给用户。
    //   字段补齐 PE/PB/换手/市值，让降级到东财时估值不丢。
    final body = await _text(
      'https://push2.eastmoney.com/api/qt/stock/get'
      '?secid=$market.$num'
      '&fields=f43,f44,f45,f46,f47,f48,f57,f58,f60,f116,f117,f162,f167,f168',
    );
    final root = jsonDecode(body);
    final data = root is Map ? root['data'] : null;
    if (data is! Map) throw StockDataError('东财快照没有数据');

    double px(Object? v) {
      final d = _d(v) ?? 0;
      return d / 100; // 东财价格字段单位是「分」
    }

    /// 东财的比率字段（PE/PB/换手）都放大了 100 倍。
    /// 0 当成「没有」：ETF/指数接口给 0.00，显示成 0 倍会误导。
    double? ratio(Object? v) {
      final d = _d(v);
      if (d == null || d == 0) return null;
      return d / 100;
    }

    final totalCap = _d(data['f116']);
    final floatCap = _d(data['f117']);

    return Quote(
      symbol: code,
      name: data['f58']?.toString() ?? code,
      price: px(data['f43']),
      prevClose: px(data['f60']),
      open: px(data['f46']),
      high: px(data['f44']),
      low: px(data['f45']),
      // ★ f47 单位是「手」，×100 统一成「股」，和腾讯/新浪一致。
      volume: (_d(data['f47']) ?? 0) * 100,
      // f48 单位是「元」，原样。
      amount: _d(data['f48']),
      pe: ratio(data['f162']),
      pb: ratio(data['f167']),
      turnover: ratio(data['f168']),
      // 东财市值单位是「元」，Quote 的口径是「亿」，转一下。
      floatCap: (floatCap == null || floatCap <= 0) ? null : floatCap / 1e8,
      totalCap: (totalCap == null || totalCap <= 0) ? null : totalCap / 1e8,
      source: 'eastmoney',
    );
  }

  // ------------------------------------------------------------ 搜索

  /// 股票联想搜索。只返回可画 K 线的 A 股。
  Future<List<StockHit>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final url = 'https://smartbox.gtimg.cn/s3/?v=2&q=${Uri.encodeQueryComponent(kw)}&t=all';
    final body = await _text(url, referer: 'https://gu.qq.com/');
    return parseSearchResponse(body);
  }

  // ------------------------------------------------------------ 分时

  /// 当天分时。必须带 `Referer: https://gu.qq.com/`。
  Future<MinuteSeries> minute(String symbol) async {
    final code = normalize(symbol);
    final url = 'https://ifzq.gtimg.cn/appstock/app/minute/query?code=$code';
    final body = await _text(url, referer: 'https://gu.qq.com/');
    final root = jsonDecode(body);
    if (root is! Map || root['code'] != 0) {
      throw StockDataError('分时接口返回异常');
    }
    final data = root['data'];
    if (data is! Map) throw StockDataError('分时返回里没有 data');
    final node = data[code];
    if (node is! Map) throw StockDataError('没有 $code 的分时数据');

    var name = code;
    final qt = node['qt'];
    if (qt is Map) {
      for (final v in qt.values) {
        if (v is List && v.length > 1) {
          name = v[1]?.toString() ?? code;
          break;
        }
      }
    }

    final inner = node['data'];
    if (inner is! Map) throw StockDataError('分时数据格式异常');
    final date = inner['date']?.toString() ?? '';
    final rows = inner['data'];
    if (rows is! List || rows.isEmpty) throw StockDataError('分时数据为空');

    final points = <MinutePoint>[];
    for (final r in rows) {
      if (r is! String) continue;
      final f = r.split(' ');
      if (f.length < 3) continue;
      final price = double.tryParse(f[1]);
      if (price == null) continue;
      points.add(MinutePoint(f[0], price, double.tryParse(f[2]) ?? 0, f.length > 3 ? (double.tryParse(f[3]) ?? 0) : 0));
    }
    if (points.isEmpty) throw StockDataError('分时数据解析后为空');

    // 昨收：优先用快照里的前收，拿不到就用分时第一根的价格兜底。
    // 快照走 quoteCache（60 秒），避免每次切到分时都多打一次请求。
    var prevClose = points.first.price;
    try {
      final q = await quoteCached(code);
      if (q.prevClose > 0) prevClose = q.prevClose;
    } catch (_) {
      // 拿不到就用首根，至少 0 轴位置不会崩
    }

    return MinuteSeries(symbol: code, name: name, date: date, points: points, prevClose: prevClose);
  }

  // ------------------------------------------------------------ 缓存

  static const _freshMs = 60000;
  static const _minuteFreshMs = 15000;
  static const _maxCache = 12;

  final Map<String, _CacheEntry> _cache = {};

  /// 三级缓存取 K 线：内存 → 磁盘 → 网络。
  ///
  /// 行为：
  ///  - 内存 1 分钟内新鲜 → 直接返回，不发请求
  ///  - 内存有旧值 / 磁盘有缓存 → **立刻返回旧数据**，同时后台刷新，
  ///    刷新完通过 [onRefresh] 推给界面。冷启动时用户先看到上次的图，
  ///    不用对着空屏等网络。
  ///  - 都没有 → 走网络（含三级降级），结果写内存和磁盘
  Future<KlineSeries> klineCached(
    String symbol, {
    String period = 'day',
    int count = chanBarCount,
    void Function(KlineSeries fresh)? onRefresh,
    void Function(String error)? onRefreshFailed,
  }) async {
    final code = normalize(symbol);
    final key = '$code|$period|$count';

    // 1) 内存命中且新鲜
    final hit = _cache[key];
    if (hit != null) {
      final age = _dataAge(hit.series!, hit.at);
      if (age.inMilliseconds < _freshMs) return hit.series!.asCached(age);
      // 2) 内存有旧值：先给旧的，后台刷新
      _refreshInBackground(key, code, period, count, onRefresh, onRefreshFailed);
      return hit.series!.asCached(age);
    }

    // 3) 磁盘缓存：先给旧的，后台刷新
    final disk = await _readDisk(code, period, count);
    if (disk != null) {
      _cache[key] = _CacheEntry(disk, DateTime.now());
      _refreshInBackground(key, code, period, count, onRefresh, onRefreshFailed);
      // 数据年龄按 **拉取时间** 算，不是按读盘时间算——
      // 否则冷启动读三天前的缓存也会显示成「刚更新」。
      return disk.asCached(_dataAge(disk, DateTime.now()));
    }

    // 4) 走网络
    final fresh = await kline(code, period: period, count: count);
    _put(key, fresh);
    unawaited(_writeDisk(code, period, count, fresh));
    return fresh;
  }

  /// 最近一次后台刷新失败的原因。null = 没失败过（或还没刷新过）。
  /// 界面读它来区分「实时数据」和「陈旧缓存」，不要自己猜。
  String? lastRefreshError;

  /// 数据年龄：以真实拉取时间为准，取不到就退回缓存写入时间。
  Duration _dataAge(KlineSeries s, DateTime fallbackAt) {
    final d = DateTime.now().difference(s.fetchedAt);
    if (d.isNegative || d.inDays > 3650) return DateTime.now().difference(fallbackAt);
    return d;
  }

  /// 后台刷新，不阻塞调用方。失败时记下原因（旧数据仍然可用），
  /// 但不把旧数据伪装成新的——[KlineSeries.fromCache] 已经标明它是缓存。
  void _refreshInBackground(
    String key,
    String code,
    String period,
    int count,
    void Function(KlineSeries)? onRefresh,
    void Function(String error)? onRefreshFailed,
  ) {
    unawaited(
      kline(code, period: period, count: count)
          .then((s) {
            _put(key, s);
            lastRefreshError = null;
            unawaited(_writeDisk(code, period, count, s));
            onRefresh?.call(s);
          })
          .catchError((Object e) {
            lastRefreshError = '$e';
            onRefreshFailed?.call('$e');
          }),
    );
  }

  // ------------------------------------------------------------ 磁盘缓存

  static const _diskMaxFiles = 40;

  /// 磁盘缓存的根目录。
  ///
  /// 默认 null = 不启用磁盘缓存。App 启动时设为 `AppPaths.support`，
  /// 这样这个文件不依赖 Flutter，纯 Dart 环境（测试、脚本）也能直接跑。
  static Directory? diskRoot;

  Directory? get _cacheDir {
    final root = diskRoot;
    return root == null ? null : Directory('${root.path}/stock_cache');
  }

  File? _diskFile(String code, String period, int count) {
    final dir = _cacheDir;
    return dir == null ? null : File('${dir.path}/${code}_${period}_$count.json');
  }

  Future<KlineSeries?> _readDisk(String code, String period, int count) async {
    try {
      final f = _diskFile(code, period, count);
      if (f == null || !await f.exists()) return null;
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return null;
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      return KlineSeries.fromDisk(j.cast<String, dynamic>());
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeDisk(String code, String period, int count, KlineSeries s) async {
    try {
      final dir = _cacheDir;
      final f = _diskFile(code, period, count);
      if (dir == null || f == null) return;
      if (!await dir.exists()) await dir.create(recursive: true);
      // ★ tmp 名必须唯一：同一文件的两次并发写（比如后台刷新 + 前台保存）
      //   如果共用一个 .tmp，会互相覆盖，rename 时还可能拿到半个文件。
      final tmp = File('${f.path}.${nextTmpSeq()}.tmp');
      await tmp.writeAsString(jsonEncode(s.toDisk()), flush: true);
      await tmp.rename(f.path);
      unawaited(_pruneDisk(dir));
    } catch (_) {
      // 存不下来只影响下次冷启动，本次仍然可用
    }
  }

  /// 控制缓存文件数量，删最旧的。
  Future<void> _pruneDisk(Directory dir) async {
    try {
      final files = <(File, DateTime)>[];
      await for (final e in dir.list()) {
        if (e is! File || !e.path.endsWith('.json')) continue;
        final st = await e.stat();
        files.add((e, st.modified));
      }
      if (files.length <= _diskMaxFiles) return;
      files.sort((a, b) => a.$2.compareTo(b.$2));
      for (var i = 0; i < files.length - _diskMaxFiles; i++) {
        await files[i].$1.delete();
      }
    } catch (_) {}
  }

  /// 清空磁盘缓存（设置页「清理缓存」用）。
  Future<void> clearDiskCache() async {
    try {
      final dir = _cacheDir;
      if (dir != null && await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  void _put(String key, KlineSeries s) {
    if (_cache.length >= _maxCache) {
      // 简单淘汰：删掉最早的
      String? oldestKey;
      DateTime? oldest;
      for (final e in _cache.entries) {
        if (oldest == null || e.value.at.isBefore(oldest)) {
          oldest = e.value.at;
          oldestKey = e.key;
        }
      }
      if (oldestKey != null) _cache.remove(oldestKey);
    }
    _cache[key] = _CacheEntry(s, DateTime.now());
  }

  final Map<String, _QuoteEntry> _quoteCache = {};

  final Map<String, _MinuteEntry> _minuteCache = {};

  /// 带缓存的分时。分时窗口收紧到 15 秒（盘中变化快）。
  ///
  /// 分三层：
  ///  1. 内存（15 秒）——盘中同一个标的反复刷
  ///  2. **磁盘（同一交易日）**——切走再回来、重启 App 都不用重拉
  ///  3. 网络
  ///
  /// ## 为什么磁盘缓存要按交易日失效
  ///
  /// 分时是「当天」的数据，隔天完全无效。所以缓存文件里记着数据日期，
  /// 读的时候比对**行情自带的日期**而不是文件修改时间——
  /// 文件修改时间会被系统时区、备份恢复之类的事情搞乱。
  ///
  /// 读坏了就当没有：分时是展示层，坏缓存不该让看图失败。
  Future<MinuteSeries> minuteCached(String symbol) {
    final key = normalize(symbol);
    final hit = _minuteCache[key];
    if (hit != null &&
        DateTime.now().difference(hit.at).inMilliseconds < _minuteFreshMs) {
      return Future.value(hit.series);
    }
    // 内存没有 → 看磁盘（同一交易日才有意义）
    return _minuteFromDisk(key).then((disk) {
      if (disk != null) {
        _minuteCache[key] = _MinuteEntry(disk, DateTime.now());
        return disk;
      }
      return minute(key).then((m) {
        _minuteCache[key] = _MinuteEntry(m, DateTime.now());
        unawaited(_minuteToDisk(key, m));
        return m;
      });
    });
  }

  /// 分时磁盘缓存的文件路径。
  static File? _minuteFile(String code) {
    final root = diskRoot;
    if (root == null) return null;
    // 代码里可能带 sh/sz 前缀，文件名直接用规范化后的代码
    return File('${root.path}/stock/minute_${code.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}.json');
  }

  /// 从磁盘读分时。[code] 是已规范化的代码。
  Future<MinuteSeries?> _minuteFromDisk(String code) async {
    try {
      final f = _minuteFile(code);
      if (f == null || !await f.exists()) return null;
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return null;
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      if (j['v'] != 1) return null;
      final date = '${j['date'] ?? ''}';
      if (date.isEmpty) return null;

      // ★ 只有「今天是这个交易日」才用。隔天的分时是废数据。
      final today = _todayCompact();
      if (date != today) return null;

      final name = '${j['name'] ?? code}';
      final prevClose = (j['prev_close'] is num) ? (j['prev_close'] as num).toDouble() : 0.0;
      final rawPoints = j['points'];
      if (rawPoints is! List || rawPoints.isEmpty) return null;
      final points = <MinutePoint>[];
      for (final e in rawPoints) {
        if (e is! List || e.length < 4) continue;
        points.add(
          MinutePoint(
            '${e[0]}',
            (e[1] as num).toDouble(),
            (e[2] as num).toDouble(),
            (e[3] as num).toDouble(),
          ),
        );
      }
      if (points.isEmpty) return null;
      return MinuteSeries(symbol: code, name: name, date: date, points: points, prevClose: prevClose);
    } catch (_) {
      // 读坏了就当没有：分时是展示层，坏缓存不该让看图失败
      return null;
    }
  }

  /// 写分时到磁盘。写失败静默。
  Future<void> _minuteToDisk(String code, MinuteSeries m) async {
    try {
      final f = _minuteFile(code);
      if (f == null) return;
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.${nextTmpSeq()}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'v': 1,
          'date': m.date,
          'name': m.name,
          'prev_close': m.prevClose,
          'points': [
            for (final p in m.points) [p.time, p.price, p.volume, p.amount],
          ],
        }),
        flush: true,
      );
      await tmp.rename(f.path);
    } catch (_) {
      // 忽略：缓存写失败不影响本次展示
    }
  }

  /// `yyyyMMdd`（北京时间）。
  static String _todayCompact() {
    final now = nowCst();
    final mo = now.month < 10 ? '0${now.month}' : '${now.month}';
    final d = now.day < 10 ? '0${now.day}' : '${now.day}';
    return '${now.year}$mo$d';
  }

  /// 带缓存的实时快照。行情卡与分时共用，避免重复请求。
  Future<Quote> quoteCached(String symbol) {
    final key = normalize(symbol);
    final hit = _quoteCache[key];
    if (hit != null && DateTime.now().difference(hit.at).inMilliseconds < _freshMs) {
      return Future.value(hit.quote);
    }
    return quote(key).then((q) {
      _quoteCache[key] = _QuoteEntry(q, DateTime.now());
      return q;
    });
  }

  /// 缓存是否已过期到需要后台刷新（10 分钟内不算过期）。
  int get minuteFreshMs => _minuteFreshMs;

  // ------------------------------------------------------------ 基本面

  /// 东财 secid：沪市前缀 1，深市/北交所前缀 0。
  /// 东财 datacenter 的 SECUCODE：`300274.SZ` / `600519.SH` / `430047.BJ`。
  ///
  /// ★ 必须用 SECUCODE 而不是 SECURITY_CODE：后者不带市场，
  ///   `000001` 会同时匹配到上证指数和平安银行，指数被查出一堆财报数据。
  /// 东财 datacenter 过滤用的 SECURITY_CODE：**纯 6 位，不带市场后缀**。
  ///
  /// 不要用 SECUCODE（`600519.SH` 这种）：该字段的过滤在 2026-11 已失效，
  /// 传进去会返回 `{"code":9201,"返回数据为空"}`，导致财报和龙虎榜永远是空列表，
  /// 然后摘要把它说成「这只股票没有财报」——归因完全错了。
  static String _emSecurityCode(String code) => code.length >= 8 ? code.substring(2) : code;

  /// 取一只股票的估值、财报、龙虎榜。
  ///
  /// 三部分互相独立：某一部分失败不影响其他部分，失败原因记在 [Fundamental.note]。
  Future<Fundamental> fundamental(String symbol) async {
    final code = normalize(symbol);
    final results = await Future.wait([_valuation(code), _reports(code), _boards(code)]);
    final val = results[0] as Valuation?;
    final reports = results[1] as List<Report>;
    final boards = results[2] as List<BillBoard>;

    final notes = <String>[];
    if (val == null || val.isEmpty) {
      // ★ 归因要分清三种情况，旧代码一律写「该标的不适用」，是错的：
      //   1) 降级到了新浪/东财延迟源：新浪快照只有 34 个字段，根本没有 PE/PB，
      //      这是**源的限制**，不是标的问题。
      //   2) 腾讯成功但字段为 0：ETF/指数确实没有 PE/PB。
      //   3) 腾讯挂了：接口故障。
      final q = await _lastQuoteForNote(code);
      if (q != null && q.fallbackReason != null) {
        notes.add('估值取不到：主源失败已降级到 ${q.sourceLabel}，该源没有 PE/PB 字段（不代表该标的没有）');
      } else {
        notes.add('估值取不到：ETF/指数没有 PE/PB，或该标的停牌');
      }
    }
    // 区分「接口挂了」和「真没有」：原来两者都写成「没有财报数据」，
    // 东财字段一改就会把接口故障说成「ETF/指数没有财报」。
    if (reports.isEmpty) {
      final err = _lastReportsError;
      notes.add(err == null ? '没有财报数据（ETF、指数、或上市不足一期）' : '财报接口失败：$err');
    }
    if (boards.isEmpty) {
      final err = _lastBoardsError;
      notes.add(err == null ? '近期没有上龙虎榜记录' : '龙虎榜接口失败：$err');
    }

    // 名称优先用财报里的，其次估值接口
    var name = code;
    try {
      final q = await quoteCached(code);
      if (q.name.isNotEmpty && q.name != code) name = q.name;
    } catch (_) {}

    return Fundamental(
      symbol: code,
      name: name,
      valuation: val,
      reports: reports,
      boards: boards,
      note: notes.isEmpty ? null : notes.join('；'),
    );
  }

  /// 估值。
  ///
  /// **从腾讯快照取**，不用东财 push2：后者实测会返回 502（服务端故障），
  /// 而腾讯快照本来就带这些字段，且和东财的数值一致
  /// （对比 300274：PB 都是 2.95、总市值都是 1459.7 亿）。
  Future<Valuation?> _valuation(String code) async {
    try {
      final q = await quoteCached(code);
      if (q.pe == null && q.pb == null && q.totalCap == null && q.floatCap == null) {
        return null;
      }
      return Valuation(
        pe: q.pe,
        pb: q.pb,
        // 腾讯给的单位是「亿」，统一换算成「元」方便和其他数字一起格式化
        totalCap: q.totalCap == null ? null : q.totalCap! * 1e8,
        floatCap: q.floatCap == null ? null : q.floatCap! * 1e8,
        turnover: q.turnover,
      );
    } catch (_) {
      return null;
    }
  }

  /// 财报。只取报告期口径的字段。
  /// 最近一次拉财报失败的原因。null = 没失败（或还没拉过）。
  /// 用来把「接口挂了」和「这只标的本来就没有财报」区分开。
  String? _lastReportsError;

  /// 取最近一次快照来源，供归因使用。失败返回 null。
  Future<({String sourceLabel, String? fallbackReason})?> _lastQuoteForNote(String code) async {
    try {
      final q = await quoteCached(code);
      return (sourceLabel: q.sourceLabel, fallbackReason: q.fallbackReason);
    } catch (_) {
      return null;
    }
  }

  /// 最近一次拉龙虎榜失败的原因。
  String? _lastBoardsError;

  Future<List<Report>> _reports(String code) async {
    _lastReportsError = null;
    try {
      // ★ 三个实测到的坑（2026-11-29 验证）：
      //   1) filter 必须用 SECURITY_CODE，不能用 SECUCODE：
      //      SECUCODE 过滤返回 {"code":9201,"返回数据为空"}，财报永远空列表。
      //   2) filter 里的 = 和 " 不能被二次编码，否则东财解析不出来。
      //      所以这里手动拼串，不要用 Uri(queryParameters:)。
      //   3) 必须显式 sortColumns=REPORTDATE&sortTypes=-1。
      //      旧注释说「默认已倒序」是错的，实测返回 2025Q3 排在 2026Q3 前面，
      //      拿 rows.first 当最新一期会拿到一年前的数据。
      final body = await _text(
        'https://datacenter-web.eastmoney.com/api/data/v1/get'
        '?reportName=RPT_LICO_FN_CPD&columns=ALL'
        '&filter=(SECURITY_CODE="${_emSecurityCode(code)}")'
        '&sortColumns=REPORTDATE&sortTypes=-1&pageSize=4&pageNumber=1',
      );
      final root = jsonDecode(body);
      final result = root is Map ? root['result'] : null;
      final rows = result is Map ? result['data'] : null;
      if (rows is! List) return const [];

      final out = <Report>[];
      for (final r in rows) {
        if (r is! Map) continue;
        final date = r['REPORTDATE']?.toString() ?? '';
        if (date.isEmpty) continue;
        out.add(
          Report(
            period: date.length >= 10 ? date.substring(0, 10) : date,
            eps: _d(r['BASIC_EPS']),
            revenue: _d(r['TOTAL_OPERATE_INCOME']),
            revenueYoy: _d(r['YSTZ']),
            netProfit: _d(r['PARENT_NETPROFIT']),
            netProfitYoy: _d(r['SJLTZ']),
            grossMargin: _d(r['XSMLL']),
            roe: _d(r['WEIGHTAVG_ROE']),
            bps: _d(r['BPS']),
            cashPerShare: _d(r['MGJYXJJE']),
          ),
        );
      }
      return out;
    } catch (e) {
      // 不要静默：东财字段名一改，这里就返回空列表，模型会把它转述成
      // 「没有财报数据（ETF、指数、或上市不足一期）」——归因完全错了。
      _lastReportsError = '$e';
      return const [];
    }
  }

  /// 龙虎榜。
  Future<List<BillBoard>> _boards(String code) async {
    _lastBoardsError = null;
    try {
      // 同财报：SECUCODE 过滤已失效，必须用 SECURITY_CODE。
      final body = await _text(
        'https://datacenter-web.eastmoney.com/api/data/v1/get'
        '?reportName=RPT_DAILYBILLBOARD_DETAILSNEW&columns=ALL'
        '&filter=(SECURITY_CODE="${_emSecurityCode(code)}")'
        '&sortColumns=TRADE_DATE&sortTypes=-1&pageSize=5&pageNumber=1',
      );
      final root = jsonDecode(body);
      final result = root is Map ? root['result'] : null;
      final rows = result is Map ? result['data'] : null;
      if (rows is! List) return const [];

      final out = <BillBoard>[];
      for (final r in rows) {
        if (r is! Map) continue;
        final date = r['TRADE_DATE']?.toString() ?? '';
        if (date.isEmpty) continue;
        out.add(
          BillBoard(
            date: date.length >= 10 ? date.substring(0, 10) : date,
            close: _d(r['CLOSE_PRICE']),
            changePct: _d(r['CHANGE_RATE']),
            buyAmt: _d(r['BILLBOARD_BUY_AMT']),
            sellAmt: _d(r['BILLBOARD_SELL_AMT']),
            dealAmt: _d(r['BILLBOARD_DEAL_AMT']),
            ratio: _d(r['DEAL_AMOUNT_RATIO']),
            reason: r['EXPLANATION']?.toString(),
            explain: r['EXPLAIN']?.toString(),
            next1: _d(r['D1_CLOSE_ADJCHRATE']),
            next2: _d(r['D2_CLOSE_ADJCHRATE']),
            next5: _d(r['D5_CLOSE_ADJCHRATE']),
            next10: _d(r['D10_CLOSE_ADJCHRATE']),
          ),
        );
      }
      return out;
    } catch (e) {
      // 不要静默：东财字段名一改，这里就返回空列表，模型会把它转述成
      // 「没有财报数据（ETF、指数、或上市不足一期）」——归因完全错了。
      _lastBoardsError = '$e';
      return const [];
    }
  }

  // ------------------------------------------------------------ 多级别

  /// 并发拉多个级别，返回按固定顺序排列的结果（失败的有 error）。
  /// 并发拉多个级别。
  ///
  /// ★ 必须限并发。原来用 `Future.wait` 全打出去，5 个周期同时请求，
  ///   而每个 `kline()` 内部还有三级降级 × 2 次重试——
  ///   最坏情况 5 × 3 × 2 = 30 个请求同时打腾讯，非常容易被限流甚至封 IP。
  ///
  ///   现在限 3 并发。`scan_stocks` 早就用了 `mapLimit(6)`，这里之前漏了。
  Future<List<KlineSeries>> multiLevel(
    String symbol, {
    List<String> periods = const ['week', 'day', 'm60', 'm30', 'm15'],
    int count = chanBarCount,
  }) async {
    final results = await mapLimit<String, KlineSeries?>(periods, 3, (String p) async {
      try {
        return await kline(symbol, period: p, count: count);
      } catch (_) {
        return null;
      }
    });
    return [for (final r in results) ?r];
  }
}

class _CacheEntry {
  _CacheEntry(this.series, this.at);

  final KlineSeries? series;
  final DateTime at;
}

class _QuoteEntry {
  _QuoteEntry(this.quote, this.at);

  final Quote quote;
  final DateTime at;
}

class _MinuteEntry {
  _MinuteEntry(this.series, this.at);

  final MinuteSeries series;
  final DateTime at;
}
