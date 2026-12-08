/// 预警循环：把 [AlertEngine] 的判定真正跑起来。
///
/// ## 为什么需要单独一层
///
/// `stock_alert.dart` 里只有纯逻辑（给定行情和日期，返回该触发哪些规则）。
/// 但它不会自己跑——没有循环、没有取数、没有送达。这一层负责把三者接起来：
///
/// ```
/// 定时器 → 判断是否交易时段 → 取数 → 评估 → 送达 → 记账
/// ```
///
/// ## 四条纪律（每条都对应一个真实会踩的坑）
///
///  1. **退避，不是固定间隔。** 没有任何规则、总开关关闭、全市场休市时，
///     循环退避到 60 秒一次，**一次上游请求都不打**。否则一只股票都没有的用户
///     也会每 10 秒打一次腾讯接口，白白消耗限流额度。
///  2. **送达后才记账。** 评估出命中不写状态，真正弹了通知才写。
///     评估了但没送达（页面关了、通知被系统拦），写进去就等于今天再也不提醒。
///  3. **休市直接跳过。** 用 [TradingCalendar] 判断，且要求
///     「报价日 == 市场本地当日」——休市时报价停在上一个交易日，条件可能恒真。
///  4. **异常不杀死循环。** 单次取数失败只记日志继续下一轮，
///     不能让一次网络抖动把整个预警停掉。
library;

import 'dart:async';

import 'stock_alert.dart';
import 'stock_ledger.dart';
import 'trading_calendar.dart';

/// 预警循环的运行时状态，给界面展示用。
class AlertRunnerStatus {
  AlertRunnerStatus({
    this.running = false,
    this.lastTickAt,
    this.lastHitCount = 0,
    this.lastError,
    this.nextTickIn,
  });

  final bool running;
  final DateTime? lastTickAt;
  final int lastHitCount;
  final String? lastError;
  final Duration? nextTickIn;

  Map<String, dynamic> toJson() => {
    'running': running,
    if (lastTickAt != null) 'last_tick_at': lastTickAt!.toIso8601String(),
    'last_hit_count': lastHitCount,
    if (lastError != null) 'last_error': lastError,
    if (nextTickIn != null) 'next_tick_in_sec': nextTickIn!.inSeconds,
  };
}

/// 送达函数：把一批命中交给上层（通知栏 / 页面弹窗）。
///
/// 返回 true 表示真的送达了，这时才会记账。返回 false 或抛异常都不记账，
/// 下一轮会重试——宁可重复提醒，也不要静默丢掉一次该提醒的事。
typedef AlertDeliver = Future<bool> Function(List<AlertHit> hits);

/// 取数函数：给定代码，返回一条判定用的行情快照；取不到返回 null。
///
/// 和 [TradingCalendar.setDayLoader] 是同一个套路——**逻辑留在纯函数里，
/// 取数在启动时接上**。不直接 import `stock_source`，这个文件才能被纯 Dart 单测覆盖。
typedef AlertQuoteLoader = Future<AlertQuote?> Function(String code);

/// 预警循环。
class AlertRunner {
  AlertRunner._();

  static final AlertRunner instance = AlertRunner._();

  Timer? _timer;
  bool _ticking = false;
  AlertRunnerStatus _status = AlertRunnerStatus();

  /// 送达回调。由 UI 层在启动时接上。
  AlertDeliver? _deliver;

  /// 取数回调。启动时由 `main.dart` 接上真实实现；单测里可注入假数据。
  AlertQuoteLoader? _loadQuote;

  /// 时段回调。默认走 [TradingCalendar.nowSession]；单测里可注入固定时段，
  /// 否则测试结果会随「跑测试时是几点」变化（晚上跑必挂）。
  Future<DaySession> Function()? _session;

  /// 接上取数函数。
  void setQuoteLoader(AlertQuoteLoader? fn) => _loadQuote = fn;

  /// 接上时段判定。传 null 恢复默认（按真实时钟）。
  void setSessionLoader(Future<DaySession> Function()? fn) => _session = fn;

  AlertRunnerStatus get status => _status;

  /// 接上送达函数。
  void setDeliver(AlertDeliver? fn) => _deliver = fn;

  /// 交易时段的轮询间隔。
  static const activeInterval = Duration(seconds: 30);

  /// 退避间隔：没有规则 / 休市 / 总开关关闭时用这个。
  static const idleInterval = Duration(seconds: 60);

  /// 启动循环。[deliver] 不传时沿用之前 setDeliver 接上的。
  void start({AlertDeliver? deliver}) {
    if (deliver != null) _deliver = deliver;
    if (_timer != null) return; // 已经在跑
    _status = AlertRunnerStatus(running: true);
    _schedule(activeInterval);
  }

  /// 停止循环（App 进后台或用户关掉预警时）。
  void stop() {
    _timer?.cancel();
    _timer = null;
    _status = AlertRunnerStatus(
      running: false,
      lastTickAt: _status.lastTickAt,
      lastHitCount: _status.lastHitCount,
    );
  }

  bool get isRunning => _timer != null;

  void _schedule(Duration d) {
    _timer?.cancel();
    _status = AlertRunnerStatus(
      running: true,
      lastTickAt: _status.lastTickAt,
      lastHitCount: _status.lastHitCount,
      lastError: _status.lastError,
      nextTickIn: d,
    );
    _timer = Timer(d, () async {
      final next = await _tick();
      if (_timer != null || _status.running) _schedule(next);
    });
  }

  /// 跑一轮。返回下一轮应该等多久。
  ///
  /// 单独抽出来是为了能被测试直接调用（不依赖真实定时器）。
  Future<Duration> _tick() async {
    if (_ticking) return idleInterval; // 上一轮还没跑完，别叠加
    _ticking = true;
    try {
      final engine = AlertEngine.instance;
      await engine.load();

      // 纪律 1：没有规则直接退避，不打任何请求
      if (!engine.enabled || engine.rules.isEmpty) {
        _status = AlertRunnerStatus(
          running: _status.running,
          lastTickAt: DateTime.now(),
          lastHitCount: 0,
          nextTickIn: idleInterval,
        );
        return idleInterval;
      }

      // 纪律 3：休市直接跳过
      final sessionFn = _session;
      final now = sessionFn != null
          ? await sessionFn()
          : await TradingCalendar.nowSession();
      if (!now.state.isLive && now.state != SessionState.preOpen) {
        _status = AlertRunnerStatus(
          running: _status.running,
          lastTickAt: DateTime.now(),
          lastHitCount: 0,
          nextTickIn: idleInterval,
        );
        return idleInterval;
      }

      // 取数：按代码去重，一只失败不影响其他
      final codes = {for (final r in engine.rules) r.code}.toList();
      final ledger = StockLedger.instance;
      await ledger.load();
      final costByCode = {for (final p in ledger.positions) p.code: p.cost};

      final loader = _loadQuote;
      if (loader == null) {
        // 没接取数函数：说明启动流程还没走到，退避等下一轮
        _status = AlertRunnerStatus(
          running: _status.running,
          lastTickAt: DateTime.now(),
          lastHitCount: 0,
          lastError: '取数函数还没接上',
          nextTickIn: idleInterval,
        );
        return idleInterval;
      }

      final quotes = <AlertQuote>[];
      var lastDay = '';
      for (final code in codes) {
        try {
          final q = await loader(code);
          if (q == null || q.price <= 0) continue;
          // 成本从台账取：成本类规则要用它
          quotes.add(
            AlertQuote(
              code: q.code,
              name: q.name,
              price: q.price,
              prevClose: q.prevClose,
              quoteTime: q.quoteTime,
              cost: costByCode[q.code],
            ),
          );
          // 用**报价自带的时间戳**判定市场日，不用手机当前时间
          final t = parseQuoteTime(q.quoteTime);
          if (t != null) lastDay = fmtDate(t);
        } catch (_) {
          // 单只失败继续下一只
        }
      }

      if (quotes.isEmpty) {
        _status = AlertRunnerStatus(
          running: _status.running,
          lastTickAt: DateTime.now(),
          lastHitCount: 0,
          lastError: '行情全部取数失败',
          nextTickIn: idleInterval,
        );
        return idleInterval;
      }

      // 用报价日判定那天是不是交易日
      final isTrading = lastDay.isEmpty
          ? null
          : await TradingCalendar.isTradingDay(lastDay);

      final ev = engine.evaluate(
        quotes: quotes,
        marketDay: lastDay,
        isTradingDay: isTrading,
      );
      if (ev.hits.isEmpty) {
        _status = AlertRunnerStatus(
          running: _status.running,
          lastTickAt: DateTime.now(),
          lastHitCount: 0,
          nextTickIn: activeInterval,
        );
        return activeInterval;
      }

      // 纪律 2：送达成功才记账
      var delivered = false;
      final fn = _deliver;
      if (fn != null) {
        try {
          delivered = await fn(ev.hits);
        } catch (_) {
          delivered = false;
        }
      }
      if (delivered) {
        await engine.markHit(ev.hits, lastDay);
      }

      _status = AlertRunnerStatus(
        running: _status.running,
        lastTickAt: DateTime.now(),
        lastHitCount: ev.hits.length,
        nextTickIn: activeInterval,
      );
      return activeInterval;
    } catch (e) {
      // 纪律 4：异常不杀死循环
      _status = AlertRunnerStatus(
        running: _status.running,
        lastTickAt: DateTime.now(),
        lastHitCount: 0,
        lastError: '$e',
        nextTickIn: idleInterval,
      );
      return idleInterval;
    } finally {
      _ticking = false;
    }
  }

  /// 供测试与「手动刷新」按钮调用：立即跑一轮。
  Future<Duration> tickNow() => _tick();
}
