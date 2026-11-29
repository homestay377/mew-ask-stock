/// 数据源健康度：熔断 + 错误分类。
///
/// ## 解决什么问题
///
/// 现在三级降级是「试一遍、失败、等超时、再试下一个」。腾讯挂了的时候，
/// 每只股票都要白等 12 秒超时。批量扫 20 只 = 4 分钟卡死。
///
/// 这一层做两件事：
///  1. **记录每个源的成功/失败**，连续失败到阈值就短期熔断，期间直接跳过
///  2. **区分错误类型**：网络断/限流才熔断；超时和「源不支持」不熔断
///
/// ## 为什么错误要分类
///
/// 旧代码 `_retryOnce` 是「不管什么错都重试一次」。对 403 限流重试等于自杀——
/// 越重试封得越狠。
///
/// 三类错误的处理完全不同：
///
/// | 类型 | 例子 | 处理 |
/// |---|---|---|
/// | 限流/封禁 | 403、429、「频率」「too many requests」 | **不重试**，立刻熔断 |
/// | 网络断 | connection aborted、remote end closed | 可重试一次，失败熔断 |
/// | 超时 | timeout、timed out | 可重试一次，**不熔断**（可能只是这次慢） |
/// | 源不支持 | 「不支持周期」「没有数据」「返回空」 | **不重试不熔断**（这是源的能力问题，不是故障） |
library;

/// 错误类别。
enum SourceErrorKind {
  /// 限流/封禁：403、429、频率限制。**不能重试**，越重试越糟。
  rateLimited('限流'),

  /// 网络层断开：连接被重置、被关闭。可以重试一次。
  network('网络断开'),

  /// 超时：可能只是这一次慢，不代表源挂了。
  timeout('超时'),

  /// 源不支持这个标的/周期（返回空、北交所无数据）。不是故障。
  unsupported('源不支持'),

  /// 数据格式变了（字段缺失、解析失败）。不是故障，但该源暂时没用。
  malformed('数据格式异常'),

  /// 其他未知错误。
  unknown('未知错误');

  const SourceErrorKind(this.label);
  final String label;

  /// 是否值得重试一次。
  ///
  /// 限流绝对不能重试——越重试封得越狠。源不支持重试也没用。
  bool get retryable => this == SourceErrorKind.network || this == SourceErrorKind.timeout;

  /// 失败是否该计入熔断。
  ///
  /// 超时不计：可能只是这次网络抖。源不支持不计：那是能力问题不是故障。
  bool get countsTowardCircuit =>
      this == SourceErrorKind.rateLimited || this == SourceErrorKind.network || this == SourceErrorKind.malformed;
}

/// 把异常文本分类。
///
/// 关键词来自实测：东财 403 会返回 HTML 错误页，腾讯 WAF 返回 501，
/// 新浪限流返回空字符串。
SourceErrorKind classifyError(Object error) {
  final msg = '$error'.toLowerCase();

  // 限流/封禁：优先级最高，因为它决定「要不要重试」
  const rateKeys = [
    '403',
    '429',
    'forbidden',
    'too many requests',
    'rate limit',
    'banned',
    'blocked',
    '频率',
    '限制',
    '风控',
    'waf',
  ];
  if (rateKeys.any(msg.contains)) return SourceErrorKind.rateLimited;

  // 超时必须排在网络前面判：Dart 的 TimeoutException 会包在
  // 「网络请求失败：TimeoutException ...」里，先匹配 network 会把超时误判成断网。
  // 两者处理不同——超时不熔断，断网要熔断。
  const timeoutKeys = ['timeout', 'timed out', '超时'];
  if (timeoutKeys.any(msg.contains)) return SourceErrorKind.timeout;

  // 源不支持：这些是「源的能力问题」，不是故障，不重试不熔断
  const unsupportedKeys = [
    '不支持',
    '无法识别',
    '没有数据',
    '没有 k 线',
    '没有k线',
    '的 k 线数据',
    '的k线数据',
    '没有 day',
    '没有 week',
    '没有 month',
    '返回为空',
    '返回空数据',
    '没有找到',
    '净化后为空',
  ];
  if (unsupportedKeys.any(msg.contains)) return SourceErrorKind.unsupported;

  // 网络断开
  const networkKeys = [
    'connection aborted',
    'connection broken',
    'connection reset',
    'connection closed',
    'remote end closed',
    'remotedisconnected',
    'socketexception',
    'handshakeexception',
    '网络请求失败',
  ];
  if (networkKeys.any(msg.contains)) return SourceErrorKind.network;

  // 格式异常
  const malformedKeys = ['格式异常', '解析', 'json', '字段不足', '字段缺失'];
  if (malformedKeys.any(msg.contains)) return SourceErrorKind.malformed;

  return SourceErrorKind.unknown;
}

/// 单个源的健康状态。
class _SourceState {
  _SourceState();

  /// 连续失败次数（成功后清零）。
  int consecutiveFailures = 0;

  /// 熔断到期时间。null 或已过期 = 未熔断。
  DateTime? openUntil;

  /// 最近一次失败原因，给日志和降级说明用。
  String? lastError;

  /// 是否处于熔断期。
  ///
  /// **纯判断，不改状态。** 原来在 getter 里清 `openUntil`，
  /// 而 getter 会被多处调用，await 之间切换执行时容易互相干扰。
  /// 过期清理放到 [recordFailure] 和 [recordSuccess] 里做。
  bool get isOpen {
    final until = openUntil;
    if (until == null) return false;
    return DateTime.now().isBefore(until);
  }

  void recordSuccess() {
    consecutiveFailures = 0;
    openUntil = null;
    lastError = null;
  }

  void recordFailure(SourceErrorKind kind, String error) {
    lastError = error;
    if (!kind.countsTowardCircuit) return;

    // ★ 已经熔断中就什么都不做。
    //
    //   原来这里无条件 `consecutiveFailures++` 并重设 `openUntil`，
    //   导致熔断期间任何一个漏进来的失败都会把冷却时间推后——
    //   只要还有请求在打，熔断就永远不解除，等于永久熔断到 App 重启。
    //   现在熔断期间直接返回，让冷却自然到期。
    if (isOpen) return;

    // 冷却已过期但还留着旧值：先把计数清掉，重新从 1 开始数。
    final until = openUntil;
    if (until != null && !DateTime.now().isBefore(until)) {
      openUntil = null;
      consecutiveFailures = 0;
    }

    consecutiveFailures++;
    if (consecutiveFailures >= DataSourceHealth.failureThreshold) {
      // 指数退避：第一次熔断 60 秒，之后翻倍，最多 5 分钟。
      // 不做无限退避——源恢复了应该尽快用回来。
      final mult = 1 << (consecutiveFailures - DataSourceHealth.failureThreshold).clamp(0, 3);
      final seconds = (DataSourceHealth.baseCooldownSeconds * mult).clamp(
        DataSourceHealth.baseCooldownSeconds,
        DataSourceHealth.maxCooldownSeconds,
      );
      openUntil = DateTime.now().add(Duration(seconds: seconds));
    }
  }
}

/// 全局健康度表。按「源名 + 能力」区分，因为同一个源的 K 线和快照
/// 可能是不同的接口，一个挂了另一个未必挂。
class DataSourceHealth {
  DataSourceHealth._();

  /// 连续失败几次触发熔断。
  static const failureThreshold = 3;

  /// 首次熔断时长（秒）。
  static const baseCooldownSeconds = 60;

  /// 熔断时长上限（秒）。
  static const maxCooldownSeconds = 300;

  /// 健康状态表。
  ///
  /// 键形如 `tencent|kline`、`sina|quote`。键的数量是**固定的**：
  /// 3 个源 × 2 个能力 = 最多 6 个，不会随股票数量增长，所以不需要清理机制。
  /// 以后如果要按 symbol 分键，必须同时加 LRU 上限。
  static final Map<String, _SourceState> _states = {};

  static String _key(String source, String capability) => '$source|$capability';

  /// 这个源现在能不能用。熔断中就返回 false。
  static bool isAvailable(String source, String capability) {
    final st = _states[_key(source, capability)];
    if (st == null) return true;
    return !st.isOpen;
  }

  /// 熔断剩余秒数；未熔断返回 0。
  static int cooldownRemaining(String source, String capability) {
    final st = _states[_key(source, capability)];
    if (st == null) return 0;
    final until = st.openUntil;
    if (until == null) return 0;
    final d = until.difference(DateTime.now()).inSeconds;
    return d > 0 ? d : 0;
  }

  /// 最近一次失败原因。
  static String? lastError(String source, String capability) => _states[_key(source, capability)]?.lastError;

  static void recordSuccess(String source, String capability) {
    _states.putIfAbsent(_key(source, capability), _SourceState.new).recordSuccess();
  }

  static void recordFailure(String source, String capability, Object error) {
    final kind = classifyError(error);
    _states.putIfAbsent(_key(source, capability), _SourceState.new).recordFailure(kind, '$error');
  }

  /// 清空（测试和设置页「重置数据源状态」用）。
  static void reset() => _states.clear();

  /// 当前所有被熔断的源，给诊断用。
  static Map<String, int> get openSources {
    final out = <String, int>{};
    for (final e in _states.entries) {
      if (e.value.isOpen) {
        final until = e.value.openUntil;
        if (until != null) {
          final s = until.difference(DateTime.now()).inSeconds;
          if (s > 0) out[e.key] = s;
        }
      }
    }
    return out;
  }
}
