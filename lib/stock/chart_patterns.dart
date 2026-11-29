/// 典型形态识别：双底/双顶、头肩、三角、箱体、旗形、缺口、圆弧。
///
/// ## 用什么做骨架
///
/// **不自己找转折点**——`chan.pens` 已经是公式算好的笔端点（X_70 底 / X_71 顶），
/// 再算一遍会得出第二个版本，图上和结论对不上。这里只在笔端点上做几何匹配。
///
/// ## 输出
///
/// 每个形态都带：
///  - `neckline`：颈线/边界价位（突破价）
///  - `key_low` / `key_high`：形态自身区间
///  - `target`：量度目标（形态高度投影）
///  - `state`：`形成中` / `已突破` / `已失效`
///
/// 状态不猜：突破要求**收盘价**越过颈线，失效要求收盘价反向越过形态极值。
library;

import 'chanlun.dart';

/// 形态方向。
enum PatternBias {
  bull('看涨'),
  bear('看跌'),
  neutral('中性');

  const PatternBias(this.label);
  final String label;
}

/// 一个典型形态。
class ChartPattern {
  ChartPattern({
    required this.name,
    required this.bias,
    required this.state,
    required this.startIdx,
    required this.endIdx,
    required this.startDate,
    required this.endDate,
    required this.neckline,
    required this.keyLow,
    required this.keyHigh,
    required this.target,
    required this.basis,
  });

  final String name;
  final PatternBias bias;

  /// `形成中` / `已突破` / `已失效`
  final String state;
  final int startIdx;
  final int endIdx;
  final String startDate;
  final String endDate;

  /// 颈线：向上突破 = 买点触发；向下破 = 卖点触发。
  final double neckline;
  final double keyLow;
  final double keyHigh;

  /// 量度目标（突破方向上的最小目标）。
  final double target;
  final String basis;

  Map<String, dynamic> toJson() => {
    'name': name,
    'bias': bias.name,
    'bias_label': bias.label,
    'state': state,
    'start_date': startDate,
    'end_date': endDate,
    'neckline': _r(neckline),
    'key_low': _r(keyLow),
    'key_high': _r(keyHigh),
    'target': _r(target),
    'basis': basis,
  };

  static double? _r(double v) => v.isFinite ? double.parse(v.toStringAsFixed(2)) : null;
}

/// 扫描入口。
class ChartPatterns {
  const ChartPatterns._();

  /// 容差：两个低点/高点相差多少算「同高」。2.5% 是经验值，
  /// 太严会把正常双底判丢，太松会把上升通道判成双顶。
  static const equalTol = 0.025;

  /// [bi] 为空时仍然识别缺口——缺口只用 K 线，不需要笔。
  ///
  /// 之前一刀切要求 `bi.length >= 4`，导致「次新股还没走出 4 笔」这种
  /// 完全正常的场景连缺口都不报。
  static List<ChartPattern> scan(List<Bar> bars, List<Bi> bi, {int maxCount = 6}) {
    if (bars.length < 20) return const [];
    final out = <ChartPattern>[];

    if (bi.length >= 4) {
      out.addAll(_doubleBottomTop(bars, bi));
      out.addAll(_headShoulders(bars, bi));
      out.addAll(_triangle(bars, bi));
      out.addAll(_box(bars, bi));
      out.addAll(_flag(bars, bi));
      out.addAll(_rounding(bars, bi));
    }
    out.addAll(_gaps(bars));

    // 失效的形态没有交易价值，直接不输出（缺失即沉默）。
    final live = out.where((p) => p.state != '已失效').toList()
      ..sort((a, b) => a.endIdx - b.endIdx);
    if (live.length > maxCount) return live.sublist(live.length - maxCount);
    return live;
  }

  // ------------------------------------------------------------ 双底 / 双顶

  static List<ChartPattern> _doubleBottomTop(List<Bar> bars, List<Bi> bi) {
    final out = <ChartPattern>[];
    final last = bars.last.c;

    // 取最近 4 个「底」笔端点，两两比较
    final bottoms = bi.where((b) => b.dir == 'down').toList();
    for (var i = 1; i < bottoms.length; i++) {
      final a = bottoms[i - 1];
      final b = bottoms[i];
      final diff = (a.toPrice - b.toPrice).abs() / (a.toPrice == 0 ? 1 : a.toPrice);
      if (diff > equalTol) continue;

      // 中间必须有一个反弹高点当颈线
      final mid = bi.where((x) => x.from >= a.to && x.to <= b.from && x.dir == 'up').toList();
      if (mid.isEmpty) continue;
      final neck = mid.map((x) => x.toPrice).reduce((x, y) => x > y ? x : y);

      final low = a.toPrice < b.toPrice ? a.toPrice : b.toPrice;
      final state = last > neck
          ? '已突破'
          : last < low * (1 - equalTol)
          ? '已失效'
          : '形成中';
      out.add(
        ChartPattern(
          name: '双底',
          bias: PatternBias.bull,
          state: state,
          startIdx: a.to,
          endIdx: b.to,
          startDate: _d(bars, a.to),
          endDate: _d(bars, b.to),
          neckline: neck,
          keyLow: low,
          keyHigh: neck,
          target: neck + (neck - low),
          basis: '两低 ${_p(a.toPrice)} / ${_p(b.toPrice)} 相差 ${(diff * 100).toStringAsFixed(1)}%，颈线 ${_p(neck)}',
        ),
      );
    }

    final tops = bi.where((b) => b.dir == 'up').toList();
    for (var i = 1; i < tops.length; i++) {
      final a = tops[i - 1];
      final b = tops[i];
      final diff = (a.toPrice - b.toPrice).abs() / (a.toPrice == 0 ? 1 : a.toPrice);
      if (diff > equalTol) continue;

      final mid = bi.where((x) => x.from >= a.to && x.to <= b.from && x.dir == 'down').toList();
      if (mid.isEmpty) continue;
      final neck = mid.map((x) => x.toPrice).reduce((x, y) => x < y ? x : y);

      final high = a.toPrice > b.toPrice ? a.toPrice : b.toPrice;
      final state = last < neck
          ? '已突破'
          : last > high * (1 + equalTol)
          ? '已失效'
          : '形成中';
      out.add(
        ChartPattern(
          name: '双顶',
          bias: PatternBias.bear,
          state: state,
          startIdx: a.to,
          endIdx: b.to,
          startDate: _d(bars, a.to),
          endDate: _d(bars, b.to),
          neckline: neck,
          keyLow: neck,
          keyHigh: high,
          target: neck - (high - neck),
          basis: '两高 ${_p(a.toPrice)} / ${_p(b.toPrice)} 相差 ${(diff * 100).toStringAsFixed(1)}%，颈线 ${_p(neck)}',
        ),
      );
    }
    return out;
  }

  // ------------------------------------------------------------ 头肩

  static List<ChartPattern> _headShoulders(List<Bar> bars, List<Bi> bi) {
    final out = <ChartPattern>[];
    final last = bars.last.c;

    // 底 → 顶 → 底 → 顶 → 底：五个端点
    for (var i = 4; i < bi.length; i++) {
      final seg = bi.sublist(i - 4, i + 1);
      if (seg.length != 5) continue;
      final dirs = seg.map((x) => x.dir).toList();
      final isBottomHs = dirs.join(',') == 'down,up,down,up,down';
      final isTopHs = dirs.join(',') == 'up,down,up,down,up';

      if (isBottomHs) {
        final ls = seg[0].toPrice;
        final head = seg[2].toPrice;
        final rs = seg[4].toPrice;
        if (!(head < ls && head < rs)) continue;
        if ((ls - rs).abs() / (ls == 0 ? 1 : ls) > 0.06) continue;
        final neck = (seg[1].toPrice + seg[3].toPrice) / 2;
        final state = last > neck
            ? '已突破'
            : last < head * (1 - equalTol)
            ? '已失效'
            : '形成中';
        out.add(
          ChartPattern(
            name: '头肩底',
            bias: PatternBias.bull,
            state: state,
            startIdx: seg[0].to,
            endIdx: seg[4].to,
            startDate: _d(bars, seg[0].to),
            endDate: _d(bars, seg[4].to),
            neckline: neck,
            keyLow: head,
            keyHigh: neck,
            target: neck + (neck - head),
            basis: '左肩 ${_p(ls)} / 头 ${_p(head)} / 右肩 ${_p(rs)}，颈线 ${_p(neck)}',
          ),
        );
      }

      if (isTopHs) {
        final ls = seg[0].toPrice;
        final head = seg[2].toPrice;
        final rs = seg[4].toPrice;
        if (!(head > ls && head > rs)) continue;
        if ((ls - rs).abs() / (ls == 0 ? 1 : ls) > 0.06) continue;
        final neck = (seg[1].toPrice + seg[3].toPrice) / 2;
        final state = last < neck
            ? '已突破'
            : last > head * (1 + equalTol)
            ? '已失效'
            : '形成中';
        out.add(
          ChartPattern(
            name: '头肩顶',
            bias: PatternBias.bear,
            state: state,
            startIdx: seg[0].to,
            endIdx: seg[4].to,
            startDate: _d(bars, seg[0].to),
            endDate: _d(bars, seg[4].to),
            neckline: neck,
            keyLow: neck,
            keyHigh: head,
            target: neck - (head - neck),
            basis: '左肩 ${_p(ls)} / 头 ${_p(head)} / 右肩 ${_p(rs)}，颈线 ${_p(neck)}',
          ),
        );
      }
    }
    return out;
  }

  // ------------------------------------------------------------ 三角

  static List<ChartPattern> _triangle(List<Bar> bars, List<Bi> bi) {
    final out = <ChartPattern>[];
    if (bi.length < 6) return out;
    final seg = bi.sublist(bi.length - 6);
    final highs = <double>[];
    final lows = <double>[];
    for (final s in seg) {
      if (s.dir == 'up') highs.add(s.toPrice);
      if (s.dir == 'down') lows.add(s.toPrice);
    }
    if (highs.length < 2 || lows.length < 2) return out;

    final hSlope = _slope(highs);
    final lSlope = _slope(lows);
    final hRange = (highs.last - highs.first).abs() / (highs.first == 0 ? 1 : highs.first);
    final lRange = (lows.last - lows.first).abs() / (lows.first == 0 ? 1 : lows.first);
    final last = bars.last.c;

    final top = highs.reduce((a, b) => a > b ? a : b);
    final bot = lows.reduce((a, b) => a < b ? a : b);
    final hMid = highs.reduce((a, b) => a + b) / highs.length;

    // 收敛三角：高点走低 + 低点抬高，且各自变化都在 2%-12% 之间
    if (hSlope < 0 && lSlope > 0 && hRange > 0.02 && lRange > 0.02 && hRange < 0.12 && lRange < 0.12) {
      out.add(
        ChartPattern(
          name: '收敛三角',
          bias: PatternBias.neutral,
          state: '形成中',
          startIdx: seg.first.from,
          endIdx: seg.last.to,
          startDate: _d(bars, seg.first.from),
          endDate: _d(bars, seg.last.to),
          neckline: hMid,
          keyLow: bot,
          keyHigh: top,
          target: hMid + (top - bot),
          basis: '高点下移 ${(hRange * 100).toStringAsFixed(1)}%，低点抬高 ${(lRange * 100).toStringAsFixed(1)}%，越收越窄',
        ),
      );
    }

    // 上升三角：高点持平 + 低点抬高
    if (hRange < 0.03 && lSlope > 0 && lRange > 0.03) {
      out.add(
        ChartPattern(
          name: '上升三角',
          bias: PatternBias.bull,
          state: last > hMid ? '已突破' : '形成中',
          startIdx: seg.first.from,
          endIdx: seg.last.to,
          startDate: _d(bars, seg.first.from),
          endDate: _d(bars, seg.last.to),
          neckline: hMid,
          keyLow: bot,
          keyHigh: top,
          target: hMid + (top - bot),
          basis: '高点基本持平（变化 ${(hRange * 100).toStringAsFixed(1)}%），低点抬高 ${(lRange * 100).toStringAsFixed(1)}%',
        ),
      );
    }

    // 下降三角：低点持平 + 高点下移
    if (lRange < 0.03 && hSlope < 0 && hRange > 0.03) {
      final mid = lows.reduce((a, b) => a + b) / lows.length;
      out.add(
        ChartPattern(
          name: '下降三角',
          bias: PatternBias.bear,
          state: last < mid ? '已突破' : '形成中',
          startIdx: seg.first.from,
          endIdx: seg.last.to,
          startDate: _d(bars, seg.first.from),
          endDate: _d(bars, seg.last.to),
          neckline: mid,
          keyLow: bot,
          keyHigh: top,
          target: mid - (top - bot),
          basis: '低点基本持平（变化 ${(lRange * 100).toStringAsFixed(1)}%），高点下移 ${(hRange * 100).toStringAsFixed(1)}%',
        ),
      );
    }
    return out;
  }

  // ------------------------------------------------------------ 箱体

  static List<ChartPattern> _box(List<Bar> bars, List<Bi> bi) {
    if (bi.length < 4) return const [];
    final seg = bi.sublist(bi.length - 6 < 0 ? 0 : bi.length - 6);
    final highs = seg.where((s) => s.dir == 'up').map((s) => s.toPrice).toList();
    final lows = seg.where((s) => s.dir == 'down').map((s) => s.toPrice).toList();
    if (highs.length < 2 || lows.length < 2) return const [];

    final top = highs.reduce((a, b) => a > b ? a : b);
    final bot = lows.reduce((a, b) => a < b ? a : b);
    if (bot <= 0) return const [];
    final height = (top - bot) / bot;
    // 箱体：振幅 < 12% 且上下沿都被碰过至少两次
    if (height > 0.12) return const [];

    final last = bars.last.c;
    return [
      ChartPattern(
        name: '箱体',
        bias: PatternBias.neutral,
        state: last > top
            ? '已突破'
            : last < bot
            ? '已失效'
            : '形成中',
        startIdx: seg.first.from,
        endIdx: seg.last.to,
        startDate: _d(bars, seg.first.from),
        endDate: _d(bars, seg.last.to),
        neckline: top,
        keyLow: bot,
        keyHigh: top,
        target: top + (top - bot),
        basis: '上沿 ${_p(top)} 下沿 ${_p(bot)}，振幅 ${(height * 100).toStringAsFixed(1)}%，各被触碰 ${highs.length}/${lows.length} 次',
      ),
    ];
  }

  // ------------------------------------------------------------ 旗形

  static List<ChartPattern> _flag(List<Bar> bars, List<Bi> bi) {
    if (bi.length < 6) return const [];
    // 旗杆：连续两笔同向且幅度 > 8%
    for (var i = bi.length - 1; i >= 2; i--) {
      final pole = bi[i - 2];
      final pole2 = bi[i - 1];
      if (pole.dir != pole2.dir) continue;
      final move = (pole2.toPrice - pole.fromPrice).abs() / (pole.fromPrice == 0 ? 1 : pole.fromPrice);
      if (move < 0.08) continue;

      final consol = bi.sublist(i);
      if (consol.length < 2) continue;
      final cHighs = consol.where((s) => s.dir == 'up').map((s) => s.toPrice).toList();
      final cLows = consol.where((s) => s.dir == 'down').map((s) => s.toPrice).toList();
      if (cHighs.isEmpty || cLows.isEmpty) continue;
      final top = cHighs.reduce((a, b) => a > b ? a : b);
      final bot = cLows.reduce((a, b) => a < b ? a : b);
      if (top <= bot) continue;
      // 整理幅度必须明显小于旗杆
      if ((top - bot) / (bot == 0 ? 1 : bot) > move * 0.6) continue;

      final up = pole.dir == 'up';
      final last = bars.last.c;
      return [
        ChartPattern(
          name: up ? '上升旗形' : '下降旗形',
          bias: up ? PatternBias.bull : PatternBias.bear,
          state: up
              ? (last > top ? '已突破' : '形成中')
              : (last < bot ? '已突破' : '形成中'),
          startIdx: pole.from,
          endIdx: consol.last.to,
          startDate: _d(bars, pole.from),
          endDate: _d(bars, consol.last.to),
          neckline: up ? top : bot,
          keyLow: bot,
          keyHigh: top,
          target: up ? top + (pole2.toPrice - pole.fromPrice).abs() : bot - (pole2.toPrice - pole.fromPrice).abs(),
          basis: '旗杆 ${(move * 100).toStringAsFixed(1)}%，整理区间 ${_p(bot)}~${_p(top)}',
        ),
      ];
    }
    return const [];
  }

  // ------------------------------------------------------------ 缺口

  static List<ChartPattern> _gaps(List<Bar> bars) {
    final out = <ChartPattern>[];
    final n = bars.length;
    for (var i = n - 30 < 1 ? 1 : n - 30; i < n; i++) {
      final p = bars[i - 1];
      final b = bars[i];
      if (b.l > p.h) {
        final size = (b.l - p.h) / (p.h == 0 ? 1 : p.h);
        if (size < 0.008) continue;
        // 缺口未回补 = 支撑
        final filled = bars.skip(i + 1).any((x) => x.l <= p.h);
        out.add(
          ChartPattern(
            name: filled ? '向上缺口（已回补）' : '向上缺口',
            bias: PatternBias.bull,
            state: filled ? '已失效' : '形成中',
            startIdx: i - 1,
            endIdx: i,
            startDate: _d(bars, i - 1),
            endDate: _d(bars, i),
            neckline: b.l,
            keyLow: p.h,
            keyHigh: b.l,
            target: b.l + (b.l - p.h) * 2,
            basis: '昨高 ${_p(p.h)} → 今低 ${_p(b.l)}，缺口 ${(size * 100).toStringAsFixed(2)}%${filled ? '，之后已被回补' : '，未回补'}',
          ),
        );
      }
      if (b.h < p.l) {
        final size = (p.l - b.h) / (p.l == 0 ? 1 : p.l);
        if (size < 0.008) continue;
        final filled = bars.skip(i + 1).any((x) => x.h >= p.l);
        out.add(
          ChartPattern(
            name: filled ? '向下缺口（已回补）' : '向下缺口',
            bias: PatternBias.bear,
            state: filled ? '已失效' : '形成中',
            startIdx: i - 1,
            endIdx: i,
            startDate: _d(bars, i - 1),
            endDate: _d(bars, i),
            neckline: b.h,
            keyLow: b.h,
            keyHigh: p.l,
            target: b.h - (p.l - b.h) * 2,
            basis: '昨低 ${_p(p.l)} → 今高 ${_p(b.h)}，缺口 ${(size * 100).toStringAsFixed(2)}%${filled ? '，之后已被回补' : '，未回补'}',
          ),
        );
      }
    }
    return out;
  }

  // ------------------------------------------------------------ 圆弧底

  static List<ChartPattern> _rounding(List<Bar> bars, List<Bi> bi) {
    if (bi.length < 6) return const [];
    final seg = bi.sublist(bi.length - 6);
    final lows = seg.where((s) => s.dir == 'down').map((s) => s.toPrice).toList();
    if (lows.length < 3) return const [];
    // 三个低点：中间最低，两侧依次抬高，且抬高幅度温和（< 8%）
    final a = lows[lows.length - 3];
    final b = lows[lows.length - 2];
    final c = lows.last;
    if (!(b < a && b < c)) return const [];
    final left = (a - b) / (b == 0 ? 1 : b);
    final right = (c - b) / (b == 0 ? 1 : b);
    if (left <= 0.005 || right <= 0.005 || left > 0.15 || right > 0.15) return const [];
    // 两侧对称度
    if ((left - right).abs() / (left > right ? left : right) > 0.6) return const [];

    final highs = seg.where((s) => s.dir == 'up').map((s) => s.toPrice).toList();
    if (highs.isEmpty) return const [];
    final neck = highs.reduce((a, b) => a > b ? a : b);
    final last = bars.last.c;
    return [
      ChartPattern(
        name: '圆弧底',
        bias: PatternBias.bull,
        state: last > neck ? '已突破' : '形成中',
        startIdx: seg.first.from,
        endIdx: seg.last.to,
        startDate: _d(bars, seg.first.from),
        endDate: _d(bars, seg.last.to),
        neckline: neck,
        keyLow: b,
        keyHigh: neck,
        target: neck + (neck - b),
        basis: '三低 ${_p(a)} → ${_p(b)} → ${_p(c)}，左右抬升 ${(left * 100).toStringAsFixed(1)}% / ${(right * 100).toStringAsFixed(1)}%',
      ),
    ];
  }

  // ------------------------------------------------------------ 工具

  static double _slope(List<double> v) {
    if (v.length < 2) return 0;
    final n = v.length;
    final meanX = (n - 1) / 2;
    final meanY = v.reduce((a, b) => a + b) / n;
    var num = 0.0;
    var den = 0.0;
    for (var i = 0; i < n; i++) {
      num += (i - meanX) * (v[i] - meanY);
      den += (i - meanX) * (i - meanX);
    }
    return den == 0 ? 0 : num / den;
  }

  static String _d(List<Bar> bars, int i) {
    if (i < 0 || i >= bars.length) return '?';
    final t = bars[i].t;
    if (t.length >= 8) return '${t.substring(0, 4)}-${t.substring(4, 6)}-${t.substring(6, 8)}';
    return t;
  }

  static String _p(double v) => v.toStringAsFixed(2);
}
