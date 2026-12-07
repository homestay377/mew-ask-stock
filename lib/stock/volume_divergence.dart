/// 量价背离：价格创新高/新低，但成交量没有同步跟上。
///
/// ## 为什么单独一个文件
///
/// 用户要的第一层分析里明确有「经典的量价背离」，但此前全仓库**没有这个计算**：
/// 「量价背离」四个字只出现在世界书的关键词列表和快捷短语的提问文本里，
/// 实际能拿到的最多只有 `candle_patterns` 里一个「今天量大于 5 日均量 1.3 倍」的
/// 布尔值。模型被问到时只能自己看 K 线估——那就是编。
///
/// 这里做的是**纯计算、可复算**的部分：给出两个峰值（或两个谷值）的
/// 价格与成交量，以及两者的比值关系。判不判「背离」是代码判的，
/// 但每个数字都能被用户拿 K 线自己核对。
///
/// ## 与缠论背驰的区别（不要混）
///
///  - **缠论背驰**（`chan_analysis.dart`）：比的是两段同向走势的 **MACD 柱面积**，
///    要求围绕同一中枢，是结构概念。
///  - **量价背离**（本文件）：比的是两个价格极值点上的 **成交量**，
///    不需要中枢，是量能概念。
///
/// 两者可以同时成立也可以只有一个成立，输出时分别标注，不要互相替代。
///
/// ## 判定口径（写死在这里，可复算）
///
///  顶背离：后一个价格高点更高，但该点的「量能基准」低于前一个高点
///  底背离：后一个价格低点更低，但该点的量能基准低于前一个低点
///
/// 「量能基准」用**该极值点前后各若干根的平均成交量**，不是单根量——
/// 单根量受单日异动影响太大，用前后窗口平均才反映「这一段有没有人接」。
library;

import 'chanlun.dart';
import 'data_quality.dart';

/// 量能口径。**必须如实标注**，不能拿成交量冒充成交额。
enum VolumeMetric {
  /// 成交额（元）。东财 K 线带这个字段。
  amount('成交额'),

  /// 成交量（股）。腾讯/新浪 K 线只有这个。
  volume('成交量');

  const VolumeMetric(this.label);
  final String label;
}

/// 背离方向。
enum VolumeDivergenceKind {
  /// 价格新高、量能未跟上。看跌含义（但只是提示，不是断言）。
  top('顶背离'),

  /// 价格新低、量能萎缩。看涨含义（同上）。
  bottom('底背离');

  const VolumeDivergenceKind(this.label);
  final String label;
}

/// 一次量价背离。
class VolumeDivergence {
  VolumeDivergence({
    required this.kind,
    required this.prevIdx,
    required this.curIdx,
    required this.prevPrice,
    required this.curPrice,
    required this.prevVolume,
    required this.curVolume,
    required this.priceChangePct,
    required this.volumeChangePct,
    required this.prevDate,
    required this.curDate,
    required this.metric,
  });

  final VolumeDivergenceKind kind;

  /// 前一个极值点的索引与价格。
  final int prevIdx;
  final double prevPrice;

  /// 后一个极值点的索引与价格。
  final int curIdx;
  final double curPrice;

  /// 两个极值点的「量能基准」（前后窗口平均量）。
  final double prevVolume;
  final double curVolume;

  /// 价格变化百分比。顶背离为正（更高），底背离为负（更低）。
  final double priceChangePct;

  /// 量能变化百分比。未跟上时为负。
  final double volumeChangePct;

  final String prevDate;
  final String curDate;

  /// 这次比较用的是成交额还是成交量。
  ///
  /// 三个源的 K 线口径不同（东财有成交额，腾讯/新浪没有），
  /// 引用结论时必须带上这个字段，否则用户不知道数字是哪种口径。
  final VolumeMetric metric;

  /// 背离强度：价格与量能变化方向相反的程度。
  ///
  /// 用 `|价格变化%| × |量能变化%|` 的几何平均再做归一，落在 0~1。
  /// 这个数**不是**胜率，只表示「价量反向有多明显」。越接近 1 越明显。
  double get strength {
    final p = priceChangePct.abs();
    final v = volumeChangePct.abs();
    if (p <= 0 || v <= 0) return 0;
    // 价格变动 10% + 量能变动 30% 就算很显著了，用这个量级做归一。
    final norm = (p / 10.0).clamp(0.0, 1.0) * (v / 30.0).clamp(0.0, 1.0);
    return double.parse(norm.toStringAsFixed(2));
  }

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'label': kind.label,
    'metric': metric.name,
    'metric_label': metric.label,
    'prev_date': prevDate,
    'prev_price': _r(prevPrice),
    'prev_volume': _r(prevVolume),
    'cur_date': curDate,
    'cur_price': _r(curPrice),
    'cur_volume': _r(curVolume),
    'price_change_pct': _r(priceChangePct),
    'volume_change_pct': _r(volumeChangePct),
    'strength': strength,
    'note': '量价背离是概率提示，不是断言；需结合结构与后续确认',
  };

  static double? _r(double v) => v.isFinite ? double.parse(v.toStringAsFixed(2)) : null;
}

/// 扫描入口。
class VolumeDivergenceScanner {
  const VolumeDivergenceScanner._();

  /// 极值点的量能基准取前后各多少根。
  ///
  /// 前后各 2 根、共 5 根（含自身）：太少会被单日异动带偏，
  /// 太多会把「这一段整体缩量」抹平。5 根是日线上的常用短窗口。
  static const volumeWindow = 2;

  /// 两个极值点之间至少隔多少根，避免把同一个顶的相邻两根当成两个顶。
  static const minGap = 8;

  /// 只看最近多少根内的背离。更早的对「现在」没有意义。
  static const lookback = 120;

  /// 价格上「后一个更高/更低」的容差：必须真的创出新高/新低才算。
  ///
  /// 用 0 而不是 2%：量价背离的经典定义就是「创新高但量不配合」，
  /// 允许容差会让「没创新高」也被算成背离。
  static const priceTolerance = 0.0;

  /// 扫最近 [lookback] 根，返回按时间正序的背离（最多 [maxCount] 条）。
  ///
  /// [bars] 必须与图表同一批数据——索引要能对回用户看到的图。
  static List<VolumeDivergence> scan(List<Bar> bars, {int maxCount = 4}) {
    if (bars.length < 30) return const [];

    final n = bars.length;
    final from = n - lookback < 1 ? 1 : n - lookback;

    // 先找局部极值（前后各 [pivotWindow] 根内的最高/最低）
    const pivotWindow = 3;
    final highs = <int>[];
    final lows = <int>[];
    for (var i = from; i < n - 1; i++) {
      if (!_isPivotHigh(bars, i, pivotWindow)) continue;
      if (!_isPivotLow(bars, i, pivotWindow)) {
        // 只是高点
      }
      highs.add(i);
    }
    for (var i = from; i < n - 1; i++) {
      if (!_isPivotLow(bars, i, pivotWindow)) continue;
      lows.add(i);
    }

    // 口径在 scan 入口定一次，整批用同一个，避免同一份结果里混两种口径。
    final metric = _metricOf(bars);

    final out = <VolumeDivergence>[];

    // ---- 顶背离：两个高点，后面的更高但量能更低 ----
    for (var k = 1; k < highs.length; k++) {
      final prev = highs[k - 1];
      final cur = highs[k];
      if (cur - prev < minGap) continue;

      final pp = bars[prev].h;
      final cp = bars[cur].h;
      if (cp <= pp + priceTolerance) continue;

      final pv = _volumeBase(bars, prev, metric);
      final cv = _volumeBase(bars, cur, metric);
      if (pv <= 0 || cv <= 0) continue;
      if (cv >= pv) continue; // 量能跟上了，不是背离

      out.add(
        VolumeDivergence(
          kind: VolumeDivergenceKind.top,
          prevIdx: prev,
          curIdx: cur,
          prevPrice: pp,
          curPrice: cp,
          prevVolume: pv,
          curVolume: cv,
          priceChangePct: (cp - pp) / pp * 100,
          volumeChangePct: (cv - pv) / pv * 100,
          prevDate: _date(bars[prev]),
          curDate: _date(bars[cur]),
          metric: metric,
        ),
      );
    }

    // ---- 底背离：两个低点，后面的更低但量能更低 ----
    for (var k = 1; k < lows.length; k++) {
      final prev = lows[k - 1];
      final cur = lows[k];
      if (cur - prev < minGap) continue;

      final pp = bars[prev].l;
      final cp = bars[cur].l;
      if (cp >= pp - priceTolerance) continue;

      final pv = _volumeBase(bars, prev, metric);
      final cv = _volumeBase(bars, cur, metric);
      if (pv <= 0 || cv <= 0) continue;
      if (cv >= pv) continue;

      out.add(
        VolumeDivergence(
          kind: VolumeDivergenceKind.bottom,
          prevIdx: prev,
          curIdx: cur,
          prevPrice: pp,
          curPrice: cp,
          prevVolume: pv,
          curVolume: cv,
          priceChangePct: (cp - pp) / pp * 100,
          volumeChangePct: (cv - pv) / pv * 100,
          prevDate: _date(bars[prev]),
          curDate: _date(bars[cur]),
          metric: metric,
        ),
      );
    }

    // 只留最近 [maxCount] 条（按当前点索引排序，越近越相关）
    out.sort((a, b) => a.curIdx.compareTo(b.curIdx));
    if (out.length > maxCount) return out.sublist(out.length - maxCount);
    return out;
  }

  /// 极值点前后 [volumeWindow] 根的平均量（含自身）。
  ///
  /// 用平均而不是单根：一字板、放量长阳这种单日异动会把单根量放大几倍，
  /// 用它做基准会把「其实在放量」判成「缩量」。
  static double _volumeBase(List<Bar> bars, int idx, VolumeMetric metric) {
    final from = idx - volumeWindow < 0 ? 0 : idx - volumeWindow;
    final to = idx + volumeWindow >= bars.length ? bars.length - 1 : idx + volumeWindow;
    var sum = 0.0;
    var cnt = 0;
    for (var i = from; i <= to; i++) {
      final v = metric == VolumeMetric.amount ? bars[i].amount : bars[i].v;
      if (!v.isFinite || v <= 0) continue;
      sum += v;
      cnt++;
    }
    return cnt == 0 ? 0 : sum / cnt;
  }

  /// 判断这批 K 线该用哪个口径。
  ///
  /// **成交额优先**：它不受股本变化影响（除权、增发会让成交量口径漂移），
  /// 高低价股之间也可比。只有全部 K 线都没有成交额时才退回成交量。
  ///
  /// 判据是「有没有足够多的根带成交额」，不是「最后一根有没有」——
  /// 缓存里可能混着老数据（老缓存没有 amount 字段）。
  static VolumeMetric _metricOf(List<Bar> bars) {
    var withAmount = 0;
    for (final b in bars) {
      if (b.amount > 0) withAmount++;
    }
    // 过半有成交额才用成交额：混着老数据时宁可退回成交量，也不要一半一半。
    return withAmount * 2 >= bars.length ? VolumeMetric.amount : VolumeMetric.volume;
  }

  static bool _isPivotHigh(List<Bar> bars, int i, int w) {
    final h = bars[i].h;
    for (var k = i - w; k <= i + w; k++) {
      if (k == i || k < 0 || k >= bars.length) continue;
      if (bars[k].h >= h) return false;
    }
    return true;
  }

  static bool _isPivotLow(List<Bar> bars, int i, int w) {
    final l = bars[i].l;
    for (var k = i - w; k <= i + w; k++) {
      if (k == i || k < 0 || k >= bars.length) continue;
      if (bars[k].l <= l) return false;
    }
    return true;
  }

  static String _date(Bar b) => barDateOf(b.t) ?? b.t;
}

/// 渲染成给模型读的一段文字。没有背离时返回空串（缺失即沉默）。
String renderVolumeDivergence(List<VolumeDivergence> list) {
  if (list.isEmpty) return '';
  final b = StringBuffer();
  // 口径必须写在标题上：成交额和成交量是两个东西，不能混着引用。
  final metric = list.first.metric;
  b.writeln('【量价背离 · 按${metric.label}】');
  for (final d in list) {
    final sign = d.volumeChangePct >= 0 ? '+' : '';
    b.writeln(
      '${d.kind.label}：${d.prevDate} ${_p(d.prevPrice)}'
      '（${metric.label} ${_fmtMetric(d.prevVolume, metric)}）'
      ' → ${d.curDate} ${_p(d.curPrice)}（${metric.label} ${_fmtMetric(d.curVolume, metric)}）',
    );
    b.writeln(
      '  价格 ${_pct(d.priceChangePct)}，${metric.label} $sign'
      '${d.volumeChangePct.toStringAsFixed(1)}%，'
      '显著度 ${(d.strength * 100).toStringAsFixed(0)}%',
    );
  }
  if (metric == VolumeMetric.volume) {
    b.writeln(
      '⚠ 本次用的是**成交量**（股），不是成交额：当前数据源不提供成交额。'
      '成交量受股本变化影响，除权/增发后会漂，跨期比较要打折看。',
    );
  }
  b.writeln('说明：量价背离是概率提示，需结合结构与后续放量确认；不构成买卖指令。');
  return b.toString().trimRight();
}

String _p(double v) => v.toStringAsFixed(2);
String _pct(double v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)}%';

/// 按口径格式化量能。
///
/// 成交额是「元」，习惯说「亿」；成交量是「股」，习惯说「万手」。
/// 混用会让「1.2 亿」到底是钱还是股说不清。
String _fmtMetric(double v, VolumeMetric metric) {
  if (!v.isFinite || v <= 0) return '—';
  if (metric == VolumeMetric.amount) {
    // 元 → 亿 / 万
    if (v >= 100000000) return '${(v / 100000000).toStringAsFixed(2)}亿';
    if (v >= 10000) return '${(v / 10000).toStringAsFixed(0)}万';
    return v.toStringAsFixed(0);
  }
  // 股 → 万手（1 手 = 100 股）
  final hands = v / 100;
  if (hands >= 10000) return '${(hands / 10000).toStringAsFixed(1)}万手';
  return '${hands.toStringAsFixed(0)}手';
}
