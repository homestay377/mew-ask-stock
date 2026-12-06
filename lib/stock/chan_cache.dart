/// 缠论结果的进程内共享缓存。
///
/// 为什么要有：面板（`ui/stock/stock_chart_panel.dart`）和 AI 工具
/// （`stock/stock_analyzer.dart`）原来各跑一遍 `Chanlun.analyze`。
/// 同一只股票、同一个周期、同一批 K 线，屏幕上画的中枢和模型说的是
/// **两次独立计算**的结果——只要有一处输入不同（公式缓存不同、bar 数不同），
/// 就会出现「图上是这个、话里是那个」，而且没有任何地方会报警。
///
/// 现在两边都从这里取：键是「代码|根数|最后一根时间戳|公式指纹|load|viewStart」，
/// 最后一根时间变了（新 K 线到）或公式变了就自然失效，不需要手动清理。
library;

import 'chan_runner.dart';
import 'chanlun.dart';

class _Entry {
  _Entry(this.result, this.at);

  final ChanResult result;
  final DateTime at;
}

final Map<String, _Entry> _cache = <String, _Entry>{};

/// 最多留几份。面板切股时最多同时用 2–3 只，加工具的多周期，20 足够。
const _maxEntries = 20;

/// 超过这个时间就重算（同一根 K 线内结果不会变，这里只是兜底内存增长）。
const _maxAge = Duration(minutes: 10);

/// 上一次算过的公式与其指纹。
///
/// 面板和工具通常传进来的是同一个 String 实例（`stockFormula()` 里缓存过），
/// 所以用 `identical` 就能挡掉绝大多数重复哈希。
String? _lastFormula;
String? _lastFormulaKey;

/// 公式文本的指纹：**整段** FNV-1a 32 位哈希。
///
/// 原来只看长度和前 64 个字符，问题很实在：这份公式 22KB，改中段的阈值
/// 或参数时长度和开头都不变，键完全一样——10 分钟内会直接命中旧结果，
/// 表现是「文档改了、图没变」，而且不报错、不留痕。
///
/// 改成整段哈希后成本是一次 22KB 线性扫描（微秒级），换来的是
/// 「公式变了，结果一定重算」。用 32 位而不是 64 位是为了在 Web 端
/// （int 退化成 double）也不丢精度，碰撞概率对「改公式」这个场景足够。
String _formulaKey(String formula) {
  final cachedKey = _lastFormulaKey;
  if (cachedKey != null && identical(_lastFormula, formula)) return cachedKey;
  var hash = 0x811c9dc5;
  for (var i = 0; i < formula.length; i++) {
    hash = ((hash ^ formula.codeUnitAt(i)) * 0x01000193) & 0xFFFFFFFF;
  }
  final key = '${formula.length}:${hash.toRadixString(16)}';
  _lastFormula = formula;
  _lastFormulaKey = key;
  return key;
}

/// 缓存键：代码|周期|根数|最后一根时间|公式指纹|load|viewStart。
///
/// 抽成公开函数是为了让异步路径能**先在主 isolate 查缓存、再决定要不要进后台**——
/// 否则每次都要为了「查有没有算过」白搬一趟 K 线。
String chanCacheKey(
  List<Bar> bars,
  String formula, {
  String period = '',
  int load = 0,
  int viewStart = 0,
  String? symbol,
}) {
  return [
    symbol ?? '',
    period,
    bars.length,
    // 原始时间戳比任何格式化都稳：最后一根变了（新 K 线到）键就变。
    bars.last.t,
    _formulaKey(formula),
    load,
    viewStart,
  ].join('|');
}

/// 按键取结果；过期视为未命中。
ChanResult? chanCacheLookup(String key) {
  final hit = _cache[key];
  if (hit == null) return null;
  if (DateTime.now().difference(hit.at) >= _maxAge) return null;
  return hit.result;
}

/// 按键写回结果，并做一次粗略淘汰。
void chanCacheStore(String key, ChanResult result) {
  _cache[key] = _Entry(result, DateTime.now());
  if (_cache.length > _maxEntries) {
    // 丢掉最旧的一批，不必精确 LRU：这里存的是纯计算结果，重算也就几百毫秒。
    final keys = _cache.keys.toList();
    for (var i = 0; i < _cache.length - _maxEntries; i++) {
      _cache.remove(keys[i]);
    }
  }
}

/// 取缠论结果；缓存命中就直接返回，不重复计算。
///
/// [bars] 只用于生成键和计算，调用方必须保证它是**同一批**数据——
/// 键里的最后一根时间就是干这个的。
ChanResult analyzeShared(
  List<Bar> bars,
  String formula, {

  /// ★ 周期必须进键：日线和周线可能都是 640 根、最后一根都是同一天，
  /// 不写周期就会互相命中——表现是「周线结论和日线逐位相同」。
  String period = '',
  int load = 0,
  int viewStart = 0,
  String? symbol,
  String? name,
}) {
  if (bars.isEmpty) {
    return Chanlun.analyze(bars, formula, load: load, viewStart: viewStart, symbol: symbol, name: name);
  }

  final key = chanCacheKey(bars, formula, period: period, load: load, viewStart: viewStart, symbol: symbol);
  final hit = chanCacheLookup(key);
  if (hit != null) return hit;

  final result = Chanlun.analyze(bars, formula, load: load, viewStart: viewStart, symbol: symbol, name: name);
  chanCacheStore(key, result);
  return result;
}

/// 异步版：缓存未命中时把公式计算放进后台 isolate，主线程不掉帧。
///
/// 与 [analyzeShared] 共用同一张缓存——面板用同步版算出来的结果，工具这里能直接命中，
/// 反之亦然，所以「图上画的」和「模型说的」仍然是同一份。
Future<ChanResult> analyzeSharedAsync(
  List<Bar> bars,
  String formula, {
  String period = '',
  int load = 0,
  int viewStart = 0,
  String? symbol,
  String? name,
}) async {
  if (bars.isEmpty) {
    return Chanlun.analyze(bars, formula, load: load, viewStart: viewStart, symbol: symbol, name: name);
  }
  final key = chanCacheKey(bars, formula, period: period, load: load, viewStart: viewStart, symbol: symbol);
  final hit = chanCacheLookup(key);
  if (hit != null) return hit;

  final result = await ChanRunner.chan(bars, formula, load: load, viewStart: viewStart, symbol: symbol, name: name);
  chanCacheStore(key, result);
  return result;
}

/// 清空缓存（测试用，或数据源整体刷新后）。
void clearChanCache() => _cache.clear();

/// 当前缓存条目数（诊断用）。
int get chanCacheSize => _cache.length;
