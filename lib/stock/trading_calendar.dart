/// 交易日历：判断「今天是不是交易日」「现在是不是交易时段」。
///
/// ## 解决什么问题
///
/// 在此之前，全项目判断「今天」「已收盘」「昨日」全靠 `DateTime.now()` 和
/// 硬编码的 15:00（见 `data_quality.dart` 的 `barClock`），而那里明写着
/// 「没有交易日历，所以不区分节假日」。后果是一串连锁错误：
///
///  - 国庆假期里打开 App，「今日涨跌」「今日成交额」全是节前最后一天的数字
///  - 周六早上问「今天怎么样」，模型会认真分析一份周五的行情并称其为今天
///  - 预警如果在节假日评估，条件可能恒真（报价停在上一交易日），每天误报一次
///
/// ## 三条纪律
///
///  1. **不内置节假日表。** 内置表一定会过期，而过期的表比没有表更糟——
///     它会让程序「自信地」把交易日判成休市。改用行情反推：指数日线里
///     有的日期就是交易日，这是**事实**，不是日历推算。
///  2. **用市场本地日，不用本地日。** 判断「这份报价是不是今天的」时，
///     必须拿报价自带的时间戳去比，而不是拿手机的 `DateTime.now()`。
///     否则美股在北京时间 0 点后会被判成「隔夜」，节假日也会误判。
///  3. **判不出来就说不知道。** 没有行情、时间戳格式不认识时返回
///     [SessionState.unknown]，绝不默认成「开盘中」。下游据此选择
///     「不下结论」，而不是拿一份可能过期的数据硬算。
///
/// ## 为什么这里没有 import stock_source
///
/// 取数层一进来，这个文件就没法脱离 Flutter/网络单测了。所以交易日集合
/// 通过 [TradingCalendar.setDayLoader] 注入，和项目里 `setStockFormulaLoader`
/// 是同一个套路：**逻辑留在纯函数里，取数在启动时接上**。
/// 未接上时 [TradingCalendar.tradingDays] 返回 null（不知道），不是空集合。
library;

import 'data_quality.dart';

/// 交易时段状态。
enum SessionState {
  /// 交易日、盘中（9:30–11:30 / 13:00–15:00）。
  open('盘中'),

  /// 交易日、午间休市（11:30–13:00）。
  lunchBreak('午休'),

  /// 交易日、开盘前（9:15 集合竞价起算）。
  preOpen('盘前'),

  /// 交易日、已收盘（15:00 之后）。
  closed('已收盘'),

  /// 非交易日（周末或节假日）。
  nonTradingDay('休市'),

  /// 判不出来：没有行情、或时间戳不认识。
  unknown('未知');

  const SessionState(this.label);

  final String label;

  /// 是否处在「报价会变」的时段。休市与未知都不算。
  bool get isLive =>
      this == SessionState.open || this == SessionState.lunchBreak;
}

/// 一个市场的交易时段配置。
///
/// 只做 A 股，但把时段做成数据而不是散在 if 里，方便以后加港股/美股。
class MarketSession {
  const MarketSession({
    required this.id,
    required this.label,
    required this.morningStart,
    required this.morningEnd,
    required this.afternoonStart,
    required this.afternoonEnd,
  });

  /// 市场标识。
  final String id;
  final String label;

  /// 上午时段（分钟数，从 0 点起算）。
  final int morningStart;
  final int morningEnd;

  /// 下午时段。
  final int afternoonStart;
  final int afternoonEnd;

  /// A 股：9:30–11:30 / 13:00–15:00。
  static const aShare = MarketSession(
    id: 'cn',
    label: 'A股',
    morningStart: 9 * 60 + 30,
    morningEnd: 11 * 60 + 30,
    afternoonStart: 13 * 60,
    afternoonEnd: 15 * 60,
  );

  /// 集合竞价开始的时刻（9:15），盘前判定用。
  static const int callAuctionStart = 9 * 60 + 15;
}

/// 某一天/某一刻的市场状态判定结果。
class DaySession {
  const DaySession({
    required this.state,
    required this.marketDate,
    this.reason,
  });

  final SessionState state;

  /// 判定所依据的「市场本地日」（`yyyy-MM-dd`）。未知时为空串。
  final String marketDate;

  /// 判定依据，给人看的一句话。判不出来时必须写明为什么。
  final String? reason;

  bool get isTradingDay =>
      state == SessionState.open ||
      state == SessionState.lunchBreak ||
      state == SessionState.preOpen ||
      state == SessionState.closed;

  Map<String, dynamic> toJson() => {
    'state': state.name,
    'label': state.label,
    'market_date': marketDate,
    'is_trading_day': isTradingDay,
    if (reason != null) 'reason': reason,
  };
}

/// 交易日集合的取数函数：给定指数代码，返回它日线里出现过的日期（`yyyy-MM-dd`）。
///
/// 用 `Future<List<String>?> Function(String)` 而不是直接 import 数据层，
/// 是为了让本文件能被纯 Dart 单测覆盖（见 `test/trading_calendar_test.dart`）。
typedef TradingDayLoader = Future<List<String>?> Function(String index);

/// 交易日历。
///
/// 交易日集合来自**指数日线的日期序列**——行情里有的日期就是交易日。
/// 这样既不需要维护节假日表，也不会因为表过期而判错。
class TradingCalendar {
  TradingCalendar._();

  /// 取数函数。启动时由 `main.dart` 接上真实实现；单测里可以注入假数据。
  static TradingDayLoader? _loader;

  /// 接上取数函数。传 null 表示断开（单测里用来恢复初始状态）。
  static void setDayLoader(TradingDayLoader? loader) => _loader = loader;

  /// 交易日集合缓存（`yyyy-MM-dd` → true）。
  ///
  /// 一次拉 640 根 ≈ 两年半的交易日，够覆盖所有「最近 N 个交易日」类问题。
  static final Map<String, Set<String>> _daysByIndex = <String, Set<String>>{};
  static final Map<String, DateTime> _fetchedAt = <String, DateTime>{};

  /// 缓存有效期：12 小时。交易日集合一天最多变一次。
  static const _cacheTtl = Duration(hours: 12);

  /// 用哪只指数反推交易日。
  ///
  /// 选上证指数（`sh000001`）：A 股个股会停牌，指数不会，日期最全。
  static const String defaultIndex = 'sh000001';

  /// 是否交易日。
  ///
  /// [date] 为 `yyyy-MM-dd`。判不出来时返回 null——**不要**把它当成 false，
  /// 「不是交易日」和「不知道」是两件事。
  static Future<bool?> isTradingDay(
    String date, {
    String index = defaultIndex,
  }) async {
    final days = await tradingDays(index: index);
    if (days == null || days.isEmpty) return null;
    return days.contains(date);
  }

  /// 取交易日集合。取不到返回 null（不是空集合——空集合会被误读成「没有交易日」）。
  static Future<Set<String>?> tradingDays({String index = defaultIndex}) async {
    final hit = _daysByIndex[index];
    final at = _fetchedAt[index];
    if (hit != null &&
        at != null &&
        DateTime.now().difference(at) < _cacheTtl) {
      return hit;
    }
    final loader = _loader;
    if (loader == null) return hit;
    try {
      final raw = await loader(index);
      if (raw == null || raw.isEmpty) return hit;
      final days = raw.toSet();
      _daysByIndex[index] = days;
      _fetchedAt[index] = DateTime.now();
      return days;
    } catch (_) {
      // 取不到就用上次的缓存（哪怕过期），总比「不知道」强；没有缓存才返回 null。
      return hit;
    }
  }

  /// 判定「这份报价属于哪一天、当时市场是什么状态」。
  ///
  /// [quoteTime] 是行情自带的原始时间戳字符串。腾讯给 14 位
  /// `yyyyMMddHHmmss`，新浪给 `yyyy-MM-dd HH:mm:ss`，东财**不给**。
  /// 解析不出来时返回 [SessionState.unknown]，不猜。
  ///
  /// 这是全项目唯一正确的「今天」判定入口：拿报价自己的时间戳，
  /// 而不是拿手机的当前时间。休市时报价停在上一交易日，两者一比就露馅了。
  static Future<DaySession> sessionOfQuote(
    String? quoteTime, {
    MarketSession market = MarketSession.aShare,
  }) async {
    final t = parseQuoteTime(quoteTime);
    if (t == null) {
      return const DaySession(
        state: SessionState.unknown,
        marketDate: '',
        reason: '行情没有提供时间戳，判不出这是哪一天的数据',
      );
    }
    final date = fmtDate(t);
    final trading = await isTradingDay(date);
    if (trading == false) {
      // 报价日期本身不是交易日：这只能是坏数据，不是「休市」。
      return DaySession(
        state: SessionState.unknown,
        marketDate: date,
        reason: '$date 不在交易日序列里，行情时间戳可能有误',
      );
    }
    return DaySession(
      state: sessionStateAt(t, market),
      marketDate: date,
      reason: trading == null ? '交易日序列取不到，只按时间判定时段' : null,
    );
  }

  /// 纯时间判定：给定一个市场本地时刻，返回所处时段。
  ///
  /// 不看日历（不知道那天是不是节假日），只看钟点。要连日历一起判用
  /// [sessionOfQuote] 或 [nowSession]。
  ///
  /// ★ 区间是**半开**的 `[start, end)`：11:30 整算午休，15:00 整算已收盘。
  ///   这个边界不是细节——预警循环按「是否盘中」决定要不要评估，
  ///   如果把 15:00 算成盘中，收盘那一刻还会多跑一轮，拿收盘价去触发条件。
  static SessionState sessionStateAt(
    DateTime t, [
    MarketSession market = MarketSession.aShare,
  ]) {
    final m = t.hour * 60 + t.minute;
    if (m < market.morningStart) return SessionState.preOpen;
    if (m < market.morningEnd) return SessionState.open;
    if (m < market.afternoonStart) return SessionState.lunchBreak;
    if (m < market.afternoonEnd) return SessionState.open;
    return SessionState.closed;
  }

  /// 判定「现在」的市场状态（按手机当前时间 + 交易日历）。
  ///
  /// 这是给界面用的（比如决定要不要启动预警循环），**不是**给数据用的。
  /// 判断一份行情是不是今天的，必须用 [sessionOfQuote]。
  static Future<DaySession> nowSession({
    MarketSession market = MarketSession.aShare,
  }) async {
    final now = nowCst();
    final date = fmtDate(now);
    final trading = await isTradingDay(date);
    if (trading == false) {
      return DaySession(
        state: SessionState.nonTradingDay,
        marketDate: date,
        reason: '$date 不是交易日（周末或节假日）',
      );
    }
    return DaySession(
      state: sessionStateAt(now, market),
      marketDate: date,
      reason: trading == null ? '交易日序列取不到，只按时间判定' : null,
    );
  }

  /// 最近一个已收盘交易日的日期（`yyyy-MM-dd`），判不出来返回 null。
  ///
  /// 口径：交易日里**严格早于今天**的最后一个；如果今天是交易日且已过 15:00，
  /// 那今天也算「已收盘」。盘中不返回今天——今天还没定型。
  static Future<String?> lastClosedDate({String index = defaultIndex}) async {
    final days = await tradingDays(index: index);
    if (days == null || days.isEmpty) return null;
    final now = nowCst();
    final today = fmtDate(now);
    final sorted = days.toList()..sort();
    final isTodayTrading = days.contains(today);
    final afterClose =
        now.hour * 60 + now.minute >= MarketSession.aShare.afternoonEnd;

    if (isTodayTrading && afterClose) return today;

    for (var i = sorted.length - 1; i >= 0; i--) {
      if (sorted[i].compareTo(today) < 0) return sorted[i];
    }
    return null;
  }

  /// 清掉缓存（设置页「重置缓存」用）。
  static void clearCache() {
    _daysByIndex.clear();
    _fetchedAt.clear();
  }
}

/// 解析行情时间戳，返回**市场本地**的朴素 DateTime。
///
/// 支持三种实际见过的格式：
///  - 腾讯快照：`20261208161447`（14 位 `yyyyMMddHHmmss`）
///  - 腾讯 K 线：`202612081614`（12 位 `yyyyMMddHHmm`）
///  - 新浪：`2026-12-08 16:14:47`
///
/// 解析不出来返回 null。**不要**用 `DateTime.parse` 兜底——它对
/// `20261208161447` 会抛异常，对不带时区的字符串又会按本地时区算，
/// 结果就是同一个时间戳在不同时区的手机上算出不同的日子。
DateTime? parseQuoteTime(String? raw) {
  final s = (raw ?? '').trim();
  if (s.isEmpty) return null;

  // 纯数字：12 位（到分）或 14 位（到秒）
  if (RegExp(r'^\d{12}$').hasMatch(s) || RegExp(r'^\d{14}$').hasMatch(s)) {
    final y = int.parse(s.substring(0, 4));
    final mo = int.parse(s.substring(4, 6));
    final d = int.parse(s.substring(6, 8));
    final h = int.parse(s.substring(8, 10));
    final mi = int.parse(s.substring(10, 12));
    if (!_validParts(y, mo, d, h, mi)) return null;
    return DateTime(y, mo, d, h, mi);
  }

  // 带分隔符：yyyy-MM-dd HH:mm[:ss] / yyyy/MM/dd HH:mm
  final m = RegExp(
    r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})[ T](\d{1,2}):(\d{2})(?::(\d{2}))?',
  ).firstMatch(s);
  if (m != null) {
    final y = int.parse(m.group(1)!);
    final mo = int.parse(m.group(2)!);
    final d = int.parse(m.group(3)!);
    final h = int.parse(m.group(4)!);
    final mi = int.parse(m.group(5)!);
    if (!_validParts(y, mo, d, h, mi)) return null;
    return DateTime(y, mo, d, h, mi);
  }

  // 只有日期：yyyy-MM-dd
  final dm = RegExp(r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$').firstMatch(s);
  if (dm != null) {
    final y = int.parse(dm.group(1)!);
    final mo = int.parse(dm.group(2)!);
    final d = int.parse(dm.group(3)!);
    if (!_validParts(y, mo, d, 0, 0)) return null;
    return DateTime(y, mo, d);
  }

  return null;
}

bool _validParts(int y, int mo, int d, int h, int mi) {
  if (y < 1990 || y > 2100) return false;
  if (mo < 1 || mo > 12) return false;
  if (d < 1 || d > 31) return false;
  if (h > 23 || mi > 59) return false;
  return true;
}

/// `yyyy-MM-dd`。
String fmtDate(DateTime d) {
  final mo = d.month < 10 ? '0${d.month}' : '${d.month}';
  final da = d.day < 10 ? '0${d.day}' : '${d.day}';
  return '${d.year}-$mo-$da';
}
