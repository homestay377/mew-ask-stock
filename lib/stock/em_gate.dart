/// 东方财富请求的统一调度入口。
///
/// ## 为什么按 host 分桶，而不是「一个东财一个队列」
///
/// 2026-12-04 实测（本机直连，各 8~10 次）：
///
/// | host | 成功率 | 成功时中位延迟 |
/// |---|---|---|
/// | `datacenter-web.eastmoney.com` | 10/10 | 877 ms |
/// | `emweb.securities.eastmoney.com` | 10/10 | 222 ms |
/// | `push2ex.eastmoney.com` | 7/8 | — |
/// | `push2.eastmoney.com` | 3/10 ~ 4/8 | 3.4 ~ 6.9 s |
///
/// `push2` 的失败形态是 `SSL: UNEXPECTED_EOF_WHILE_READING` 与
/// `RemoteDisconnected`，不是 HTTP 429；而且**间隔越大反而越差**
/// （0.38s 间隔 2/8，0.70s 间隔 0/8），说明是连接层在抖，不是速率阈值。
///
/// 结论：用一个全局 360ms 间隔给所有东财请求限速，等于让最稳的 host
/// 陪最抖的 host 一起排队。按 host 分桶，各给各的间隔与并发。
///
/// ## 与旧实现的关系
///
/// `core/net.dart` 里的 [EastmoneyGate] 保留为薄壳（测试与老调用点不破），
/// 但真正的排队、重试、熔断判定全部落到这里。`market_source` /
/// `news_source` / `company_profile` / `mainline` 里各自维护的串行器
/// 已删除——它们互不知情，等于「每个模块各自限速 + 一个全局限速」，
/// 全局速率从来就不存在。
///
/// ## 纪律
///
/// - 只排队**东财域名**，腾讯 / 新浪 / 同花顺 / AI provider 一律直通
/// - 单次请求最多重试 1 次，且只在网络类错误上重试；限流错误**绝不重试**
/// - 熔断状态复用 [DataSourceHealth]，不另起一套计数
/// - 每次尝试写一行 JSONL（是否重试、耗时、结局），可供事后核对
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/paths.dart';
import 'source_health.dart';

/// 一个 host 的调度策略。
class EmHostPolicy {
  const EmHostPolicy({required this.host, required this.gap, this.maxConcurrent = 1, this.retryNetworkOnce = true});

  /// 精确匹配的 host（不含端口）。
  final String host;

  /// 两次请求之间的最小间隔。从 2026-12-04 实测的「成功率」而不是
  /// 理想间隔反推：这里刻意不写成一个能安慰人的小数字。
  final Duration gap;

  /// 同一 host 的并发上限。
  ///
  /// **当前不生效**：排队器只按 [gap] 发号，真正的并发控制交给「间隔」本身——
  /// 东财所有接口间隔都 ≥250ms，已经天然串行。保留这个字段是为了以后
  /// 单独放宽某个 host（比如给 `push2his` 开 2 并发）时有地方写。
  /// 不删，是为了让策略表读起来是完整的；也不假装它在起作用。
  final int maxConcurrent;

  /// 网络类失败（SocketException / SSL EOF / RemoteDisconnected）是否重试一次。
  final bool retryNetworkOnce;
}

/// 一次性调度结果，给调用方决定怎么解释失败。
class EmGateResult<T> {
  const EmGateResult({required this.value, required this.attempts, required this.error});

  final T? value;

  /// 实际发出的请求次数（1 或 2）。
  final int attempts;

  /// 最终失败原因；成功时为 null。
  final String? error;

  bool get ok => error == null;
}

/// 给设置页用的最小统计。
class EmHostStats {
  EmHostStats(this.host);

  final String host;

  int total = 0;
  int success = 0;
  int failures = 0;
  DateTime? lastOkAt;
  String? lastError;

  double get successRate => total == 0 ? 0 : success / total;
}

/// 全局调度器。
///
/// 用法：
/// ```dart
/// final r = await EmGate.run(
///   Uri.parse('https://push2.eastmoney.com/api/...'),
///   () => bodyThatThrowsOnFailure(),
/// );
/// if (!r.ok) return (items: const [], error: r.error);
/// final data = r.value!;
/// ```
///
/// [EmGate.run] 只负责**什么时候发**和**要不要再发一次**；
/// 业务错误（返回空数组、字段缺失）仍然由调用方自己判定并转成 error，
/// 因为「空」和「失败」是两件事，不能在这里混为一谈。
class EmGate {
  EmGate._();

  /// 每 host 的策略表。未列出的东财 host 走 [_defaultPolicy]。
  ///
  /// 间隔取值的依据是 2026-12-04 实测成功率，不是「看起来合理」：
  ///  - `push2` 最抖 → 给到 600ms，宁可慢也要尽量一次成
  ///  - `datacenter-web` / `emweb` 稳定 → 250ms，不拖慢基本面加载
  ///  - `push2ex` / `push2his` 居中 → 380ms
  static const _policies = <EmHostPolicy>[
    EmHostPolicy(host: 'datacenter-web.eastmoney.com', gap: Duration(milliseconds: 250)),
    EmHostPolicy(host: 'emweb.securities.eastmoney.com', gap: Duration(milliseconds: 250)),
    EmHostPolicy(host: 'push2his.eastmoney.com', gap: Duration(milliseconds: 380)),
    EmHostPolicy(host: 'push2ex.eastmoney.com', gap: Duration(milliseconds: 380)),
    EmHostPolicy(host: 'np-listapi.eastmoney.com', gap: Duration(milliseconds: 380)),
    EmHostPolicy(host: 'np-anotice-stock.eastmoney.com', gap: Duration(milliseconds: 380)),
    EmHostPolicy(host: 'datacenter.eastmoney.com', gap: Duration(milliseconds: 380)),
    EmHostPolicy(host: 'reportapi.eastmoney.com', gap: Duration(milliseconds: 380)),
    EmHostPolicy(host: 'emappdata.eastmoney.com', gap: Duration(milliseconds: 380)),
    // 最抖的一个，单独放宽
    EmHostPolicy(host: 'push2.eastmoney.com', gap: Duration(milliseconds: 600)),
  ];

  /// 未登记的东财子域用这个。
  static const _defaultPolicy = EmHostPolicy(host: '*', gap: Duration(milliseconds: 450));

  /// 重试前的退避。
  static const _retryBackoff = Duration(milliseconds: 800);

  static final Map<String, _HostQueue> _queues = {};

  /// 调度器自己的计数器（不是业务源的计数器），用于设置页展示。
  static final Map<String, EmHostStats> _stats = {};

  static bool isEastmoneyHost(String host) {
    final h = host.toLowerCase();
    return h == 'eastmoney.com' || h.endsWith('.eastmoney.com');
  }

  static EmHostPolicy policyFor(String host) {
    for (final p in _policies) {
      if (p.host == host) return p;
    }
    return _defaultPolicy;
  }

  /// 非东财 host 立即返回；东财 host 按策略排队。
  static Future<void> waitIfNeeded(Uri url) {
    if (!isEastmoneyHost(url.host)) return Future.value();
    return _queueFor(url.host).acquire();
  }

  static _HostQueue _queueFor(String host) => _queues.putIfAbsent(host, () => _HostQueue(policyFor(host)));

  /// 在调度器里执行 [body]。
  ///
  /// [capability] 用于熔断分键，形如 `kline` / `quote` / `f10` / `msg`。
  /// 传入 null 时不参与熔断判定（调用方自己管）。
  static Future<EmGateResult<T>> run<T>(
    Uri url,
    Future<T> Function() body, {
    String? capability,
    bool retry = true,
  }) async {
    final host = url.host;
    final policy = policyFor(host);
    final srcKey = sourceKeyOf(host);
    final capKey = capability ?? 'default';

    if (!isEastmoneyHost(host)) {
      final value = await body();
      return EmGateResult(value: value, attempts: 1, error: null);
    }

    // 熔断提前返回：不排队、不发请求，直接告诉调用方原因。
    if (!DataSourceHealth.isAvailable(srcKey, capKey)) {
      final cd = DataSourceHealth.cooldownRemaining(srcKey, capKey);
      _record(host, attempt: 0, ms: 0, outcome: 'circuit', kind: 'circuit');
      return EmGateResult(value: null, attempts: 0, error: '熔断中（${cd}s），稍后重试');
    }

    final maxAttempts = retry && policy.retryNetworkOnce ? 2 : 1;
    String? lastError;
    SourceErrorKind lastKind = SourceErrorKind.unknown;
    var attempts = 0;

    for (var i = 0; i < maxAttempts; i++) {
      final sw = Stopwatch()..start();
      try {
        final value = await _queueFor(host).run(() => body());
        attempts++;
        _record(host, attempt: attempts, ms: sw.elapsedMilliseconds, outcome: 'ok', kind: null);
        DataSourceHealth.recordSuccess(srcKey, capKey);
        _bump(host, ok: true);
        return EmGateResult(value: value, attempts: attempts, error: null);
      } catch (e) {
        attempts++;
        lastError = '$e';
        lastKind = classifyError(e);
        _record(host, attempt: attempts, ms: sw.elapsedMilliseconds, outcome: 'fail', kind: lastKind.name);
        // 限流 / 源不支持 / 格式异常：重试没有意义，直接退出循环。
        if (!lastKind.retryable || i + 1 >= maxAttempts) break;
        await Future<void>.delayed(_retryBackoff);
      }
    }

    DataSourceHealth.recordFailure(srcKey, capKey, lastError ?? '未知错误');
    _bump(host, ok: false);
    return EmGateResult(value: null, attempts: attempts, error: lastError);
  }

  /// 东财 host → DataSourceHealth 的源名。
  ///
  /// 这里**刻意做映射**而不是直接用 host：设置页要显示「东财·快照」这种
  /// 人看得懂的名字，而且以后换域名时不用改历史记录。
  static String sourceKeyOf(String host) {
    if (host == 'push2.eastmoney.com') return 'eastmoney_push2';
    if (host == 'push2his.eastmoney.com') return 'eastmoney_push2his';
    if (host == 'push2ex.eastmoney.com') return 'eastmoney_push2ex';
    if (host == 'datacenter-web.eastmoney.com') return 'eastmoney_datacenter';
    if (host == 'emweb.securities.eastmoney.com') return 'eastmoney_f10';
    if (host.startsWith('np-')) return 'eastmoney_news';
    return 'eastmoney';
  }

  // ------------------------------------------------------------ 统计 / 日志

  static void _bump(String host, {required bool ok}) {
    final s = _stats.putIfAbsent(host, () => EmHostStats(host));
    s.total++;
    if (ok) {
      s.success++;
      s.lastOkAt = DateTime.now();
      s.lastError = null;
    } else {
      s.failures++;
    }
  }

  /// 给设置页读的快照，按尝试次数降序。
  static List<EmHostStats> stats() {
    final out = _stats.values.toList()..sort((a, b) => b.total.compareTo(a.total));
    return out;
  }

  /// 每次尝试写一行 JSONL，设置页与事后核对都靠它。
  static void _record(
    String host, {
    required int attempt,
    required int ms,
    required String outcome,
    required String? kind,
  }) {
    try {
      final f = File('${AppPaths.support.path}/em_gate_log.jsonl');
      final line = jsonEncode({
        'ts': DateTime.now().toIso8601String(),
        'host': host,
        'attempt': attempt,
        'ms': ms,
        'outcome': outcome,
        'kind': ?kind,
      });
      f.writeAsStringSync('$line\n', mode: FileMode.append, flush: false);
    } catch (_) {
      // 写日志失败不能影响取数：这条路本来就是诊断用的。
    }
  }

  /// 测试用：清空队列与统计。
  static void reset() {
    _queues.clear();
    _stats.clear();
  }
}

/// 单 host 的排队器：串行 + 最小间隔。
///
/// ## 为什么不用 `_tail = _tail.then(...)` 那种链式写法
///
/// 第一版就是这么写的，结果 CI 上「同一 host 的请求之间有最小间隔」这个用例
/// 直接 30 秒超时。原因是链式写法把「排队」和「等上一个完成」绑在一起：
/// 三个并发请求会串成 A→B→C，B 在等 A 的 `then` 回调，而 A 的间隔等待
/// 又排在 C 后面，互相等，整条链永远走不完。
///
/// 这里换成**显式的互斥锁 + 时间戳**：锁只用来算「下一个允许发出的时刻」，
/// 持有时间是一微秒级，真正的等待在锁外面做。并发到达时它们会拿到递增的
/// 发射时刻，各自睡到点再发，互不阻塞。
class _HostQueue {
  _HostQueue(this.policy);

  final EmHostPolicy policy;

  /// 下一个允许发出的时刻。null = 从没发过。
  DateTime? _nextAllowed;

  /// 保护 [_nextAllowed] 的短锁。只做读改写，不 await 任何 IO。
  Future<void> _lock = Future.value();

  Future<DateTime> _takeSlot() {
    final prev = _lock;
    final done = Completer<void>();
    _lock = done.future;
    return prev.then((_) {
      final now = DateTime.now();
      final base = _nextAllowed;
      final at = (base == null || base.isBefore(now)) ? now : base;
      _nextAllowed = at.add(policy.gap);
      done.complete();
      return at;
    });
  }

  Future<void> acquire() async {
    final slot = await _takeSlot();
    final wait = slot.difference(DateTime.now());
    if (wait > Duration.zero) {
      await Future<void>.delayed(wait);
    }
  }

  Future<T> run<T>(Future<T> Function() body) async {
    await acquire();
    return body();
  }
}
