/// 缠论「分析层」—— 只做公式不做的部分。
///
/// ## 职责边界（重要）
///
/// `assets/stock/chan_formula.txt` 已经算好并画出了：
///  - 笔的位置（X_70 底 / X_71 顶）
///  - 中枢的 ZG/ZD/起止（红顶_锁定/红底_锁定/红起）
///  - 中枢延伸线（红轨上线/下线）
///
/// **这些不需要重算**——面板上画的就是它，重算只会算出第二个版本，
/// 用户看图和我们算的对不上，那才是最糟的结果。
///
/// 公式**没有**做、必须由这一层补上的：
///  1. 背驰（公式里连 MACD 都没有）
///  2. 三类买卖点（公式完全没算）
///  3. 中枢级别（公式只有红/绿两族，没有级别概念）
///  4. 中枢延伸/扩展/新生（公式只画框，不判类型）
///  5. 走势类型（趋势/盘整，公式没有）
///  6. 多级别关系（公式是单周期的）
///
/// ## 分析口径按标准缠论
///
/// 用户熟悉缠论，所以这里的判定必须严格按定义，不能自创：
///  - 背驰：围绕**同一中枢**的两段同向走势，后段创新极值但力度衰减
///  - 一买：下跌趋势中，最后一个中枢**下方**出现底背驰
///  - 二买：一买后第一次回调，**回调笔已结束**且低点不破一买低点
///  - 三买：离开中枢的上涨笔之后，**回调笔低点不跌回 ZG**
///  - 三买不需要背驰——它是回抽确认，不是力度衰竭
library;

import 'chanlun.dart';
import 'chan_fractal.dart';

/// 中枢的三种演化类型。
enum BoxEvolution {
  /// 新形成的中枢。
  fresh('新生'),

  /// 与前一中枢区间重叠、级别未升级。
  extend('延伸'),

  /// 与前一中枢重叠且级别升级（区间更大 / 时间更长）。
  expand('扩展');

  const BoxEvolution(this.label);
  final String label;
}

/// 中枢的级别。
///
/// 缠论的级别是递归定义的：本级别中枢由次级别走势构成。
/// 没有完整的线段层就没法真正递归，这里用**时间跨度**做代理估计：
/// 跨度越长，包含的次级别走势越多，级别越高。
///
/// 这是近似，不是严格递归。输出时标注 `estimated`，让模型知道这是估计值。
enum BoxLevel {
  /// 3-8 根：笔级别
  bi('笔级别', 0),

  /// 9-20 根：线段级别（中枢延伸达到 9 段以上）
  segment('线段级别', 1),

  /// 21-60 根
  daily('本级别', 2),

  /// 60 根以上
  higher('更高级别', 3);

  const BoxLevel(this.label, this.rank);
  final String label;
  final int rank;

  /// 按跨度估级别。阈值来自「9 段成段」的经典口径折算。
  static BoxLevel fromSpan(int span) {
    if (span < 9) return BoxLevel.bi;
    if (span < 21) return BoxLevel.segment;
    if (span < 60) return BoxLevel.daily;
    return BoxLevel.higher;
  }
}

/// 带分析属性的中枢。
class AnalyzedBox {
  AnalyzedBox({
    required this.box,
    required this.level,
    required this.evolution,
    required this.penCount,
    required this.height,
    this.enterSeg,
    this.leaveSeg,
  });

  final ChanBox box;
  final BoxLevel level;
  final BoxEvolution evolution;

  /// 中枢内包含的笔数（跨度内的转折点数量的一半，近似）。
  final int penCount;

  /// 中枢高度 = ZG - ZD。
  final double height;

  /// 进入这个中枢的那一笔（方向指向中枢）。
  final Bi? enterSeg;

  /// 离开这个中枢的那一笔（方向背离中枢）。
  final Bi? leaveSeg;

  int get s => box.s;
  int get e => box.e;
  double get zg => box.zg;
  double get zd => box.zd;
  double get mid => box.mid;
  String get tag => box.tag;

  Map<String, dynamic> toJson() => {
    'tag': tag,
    'start': s,
    'end': e,
    'zg': zg,
    'zd': zd,
    'mid': mid,
    'height': height,
    'level': level.label,
    'level_rank': level.rank,
    'evolution': evolution.label,
    'pen_count': penCount,
    if (enterSeg != null) 'enter_from': enterSeg!.from,
    if (leaveSeg != null) 'leave_to': leaveSeg!.to,
  };
}

/// 背驰：两段同向走势的力度对比。
class Divergence {
  Divergence({
    required this.idx,
    required this.isTop,
    required this.price,
    required this.prevSeg,
    required this.curSeg,
    required this.areaPrev,
    required this.areaCur,
    required this.box,
    required this.level,
  });

  /// 信号所在 K 线索引（第二段的终点）。
  final int idx;

  /// true = 顶背驰（上涨衰竭），false = 底背驰（下跌衰竭）。
  final bool isTop;
  final double price;

  final Bi prevSeg;
  final Bi curSeg;

  /// 两段的 MACD 同向柱面积（已取绝对值）。
  final double areaPrev;
  final double areaCur;

  /// 这两段围绕的中枢。**必须存在**——没有中枢的「背驰」不成立。
  final ChanBox box;

  /// `趋势`（中枢≥2）/ `盘整`（1 个中枢）
  final String level;

  /// 衰减比 = 1 - areaCur/areaPrev，越接近 1 越强。
  double get strength => areaPrev <= 0 ? 0 : 1 - areaCur / areaPrev;

  Map<String, dynamic> toJson() => {
    'idx': idx,
    'type': isTop ? 'sell' : 'buy',
    'label': isTop ? '顶背驰' : '底背驰',
    'price': price,
    'level': level,
    'strength': double.parse(strength.toStringAsFixed(2)),
    'area_prev': double.parse(areaPrev.toStringAsFixed(2)),
    'area_cur': double.parse(areaCur.toStringAsFixed(2)),
    'prev_from': prevSeg.from,
    'prev_to': prevSeg.to,
    'cur_from': curSeg.from,
    'cur_to': curSeg.to,
    'box_start': box.s,
    'box_end': box.e,
    'box_zg': box.zg,
    'box_zd': box.zd,
  };
}

/// 三类买卖点（标准缠论定义）。
class TradePoint {
  TradePoint({
    required this.idx,
    required this.kind,
    required this.price,
    required this.box,
    this.refPoint,
    this.confirmed = true,
    this.note,
  });

  final int idx;

  /// `一买` / `二买` / `三买` / `一卖` / `二卖` / `三卖`
  final String kind;
  final double price;

  /// 判定所依据的中枢。
  final ChanBox box;

  /// 二买引用的一买、二卖引用的一卖。
  final TradePoint? refPoint;

  /// 是否已确认。二买要求回调笔已结束才算确认。
  final bool confirmed;

  final String? note;

  bool get isBuy => kind.contains('买');

  Map<String, dynamic> toJson() => {
    'idx': idx,
    'kind': kind,
    'price': price,
    'box_zg': box.zg,
    'box_zd': box.zd,
    'confirmed': confirmed,
    if (refPoint != null) 'ref_kind': refPoint!.kind,
    if (refPoint != null) 'ref_idx': refPoint!.idx,
    if (note != null) 'note': note,
  };
}

/// 分析结果。
class ChanAnalysis {
  ChanAnalysis({
    required this.boxes,
    required this.divergences,
    required this.points,
    required this.structureType,
    required this.position,
    this.lastBox,
  });

  final List<AnalyzedBox> boxes;
  final List<Divergence> divergences;
  final List<TradePoint> points;

  /// `趋势`（≥2 个中枢且同向）/ `盘整`（1 个中枢）/ `无中枢`
  final String structureType;

  /// 现价相对最后中枢：`中枢上方` / `中枢内` / `中枢下方`
  final String position;

  final AnalyzedBox? lastBox;

  Map<String, dynamic> toJson() => {
    'structure_type': structureType,
    'position': position,
    'boxes': [for (final b in boxes) b.toJson()],
    'divergences': [for (final d in divergences) d.toJson()],
    'points': [for (final p in points) p.toJson()],
  };
}

/// 分析层入口。
class ChanAnalyzer {
  const ChanAnalyzer._();

  /// 背驰阈值：后段面积缩到前段 85% 以下才算力度衰竭。
  static const divRatio = 0.85;

  /// 零面积守卫。
  static const epsArea = 1e-6;

  /// 中枢「贴着边界」的容忍倍数（相对中枢高度）。
  static const nearRatio = 1.5;

  /// 主入口。
  ///
  /// [bars] 与 [chan] 必须来自**同一次**计算（同一份 K 线、同一个公式），
  /// 否则笔和中枢的索引对不上。
  static ChanAnalysis analyze({required List<Bar> bars, required ChanResult chan}) {
    final n = bars.length;
    if (n == 0) {
      return ChanAnalysis(
        boxes: const [],
        divergences: const [],
        points: const [],
        structureType: '无中枢',
        position: '无数据',
      );
    }

    // ---------- 1. 给中枢补级别与演化类型 ----------
    final boxes = _analyzeBoxes(chan.boxes, chan.pens);

    // ---------- 2. 背驰（要求中枢归属） ----------
    final dif = _difFromClose(bars);
    final dea = _deaFromDif(dif);
    final hist = [for (var i = 0; i < n; i++) (dif[i] - dea[i]) * 2];
    final divergences = _findDivergences(chan.bi, hist, boxes);

    // ---------- 3. 三类买卖点（标准定义） ----------
    final mergedBars = ChanFractal.merge(bars);
    final fractals = ChanFractal.find(mergedBars);
    final points = _findPoints(chan.bi, chan.pens, boxes, divergences, bars, fractals);

    // ---------- 4. 走势类型 ----------
    final structureType = _structureType(boxes, chan.bi);

    // ---------- 5. 现价位置 ----------
    final lastBox = boxes.isEmpty ? null : boxes.last;
    final cur = bars[n - 1].c;
    var position = '无中枢';
    if (lastBox != null) {
      if (cur > lastBox.zg) {
        position = '中枢上方';
      } else if (cur < lastBox.zd) {
        position = '中枢下方';
      } else {
        position = '中枢内';
      }
    }

    return ChanAnalysis(
      boxes: boxes,
      divergences: divergences,
      points: points,
      structureType: structureType,
      position: position,
      lastBox: lastBox,
    );
  }

  // ---------------------------------------------------------------- 中枢

  static List<AnalyzedBox> _analyzeBoxes(List<ChanBox> raw, List<PenPoint> pens) {
    final out = <AnalyzedBox>[];
    for (var i = 0; i < raw.length; i++) {
      final b = raw[i];
      final span = b.e - b.s;

      // 演化类型：与前一中枢比较
      var evo = BoxEvolution.fresh;
      if (i > 0) {
        final prev = raw[i - 1];
        // 时间上重叠 or 区间上重叠 → 不是新生
        final timeOverlap = (prev.e < b.e ? prev.e : b.e) - (prev.s > b.s ? prev.s : b.s) > 0;
        final priceOverlap = (prev.zg < b.zg ? prev.zg : b.zg) - (prev.zd > b.zd ? prev.zd : b.zd) > 0;
        if (timeOverlap || priceOverlap) {
          // 区间变大 = 扩展，否则 = 延伸
          final prevH = prev.zg - prev.zd;
          final curH = b.zg - b.zd;
          evo = curH > prevH * 1.2 || span > (prev.e - prev.s) * 1.5 ? BoxEvolution.expand : BoxEvolution.extend;
        }
      }

      // 中枢内笔数：跨度内转折点数量
      final inSpan = pens.where((p) => p.idx >= b.s && p.idx <= b.e).length;

      out.add(
        AnalyzedBox(box: b, level: BoxLevel.fromSpan(span), evolution: evo, penCount: inSpan, height: b.zg - b.zd),
      );
    }
    return out;
  }

  // ---------------------------------------------------------------- 背驰

  /// 找背驰。**必须围绕同一中枢**。
  ///
  /// 标准定义：走势离开中枢形成第一段，回抽后再次离开形成第二段。
  /// 第二段创新极值但 MACD 面积小于第一段 → 背驰。
  ///
  /// 旧实现只比较「隔一笔的同向段」，不要求中枢归属，
  /// 会把跨越多个中枢的两段拿来比，结论没有意义。
  static List<Divergence> _findDivergences(List<Bi> bi, List<double> hist, List<AnalyzedBox> boxes) {
    final out = <Divergence>[];
    if (bi.isEmpty || boxes.isEmpty) return out;

    double segArea(int a, int z, bool up) {
      var sum = 0.0;
      final from = a < 0 ? 0 : a;
      final to = z >= hist.length ? hist.length - 1 : z;
      for (var i = from; i <= to; i++) {
        final h = hist[i];
        if (!h.isFinite) continue;
        if (up && h > 0) sum += h;
        if (!up && h < 0) sum += -h;
      }
      return sum;
    }

    /// 这两段之间是否夹着某个中枢 —— 背驰成立的必要条件。
    ///
    /// ★ 判据是「与两段之间的空档有交集」，不是「完全包含在两段内」。
    ///   用完全包含会漏判：中枢往往从前一段的中途就开始了，
    ///   要求 `b.s >= prev.from` 会把大多数真实中枢排除掉。
    ///
    /// 空档区间 = [prev 的终点, cur 的起点]。中枢与它有重叠，
    /// 就说明「这两段确实是围绕同一个中枢在走」。
    ChanBox? boxBetween(Bi prev, Bi cur) {
      final gapStart = prev.to;
      final gapEnd = cur.from;
      for (final ab in boxes) {
        final b = ab.box;
        if (b.e < gapStart || b.s > gapEnd) continue;
        return b;
      }
      return null;
    }

    for (var k = 2; k < bi.length; k++) {
      final cur = bi[k];
      final prev = bi[k - 2];
      if (cur.dir != prev.dir) continue;

      final up = cur.dir == 'up';
      final createsExtreme = up ? cur.toPrice > prev.toPrice : cur.toPrice < prev.toPrice;
      if (!createsExtreme) continue;

      // ★ 关键：必须找到这两段之间的中枢
      final box = boxBetween(prev, cur);
      if (box == null) continue;

      final a1 = segArea(prev.from, prev.to, up);
      final a2 = segArea(cur.from, cur.to, up);
      if (a1 <= epsArea) continue;

      // 级别：这个中枢之前已有几个中枢
      final boxesBefore = boxes.where((b) => b.e <= box.e).length;
      final level = boxesBefore >= 2 ? '趋势' : '盘整';

      if (a2 <= epsArea || a2 < a1 * divRatio) {
        out.add(
          Divergence(
            idx: cur.to,
            isTop: up,
            price: cur.toPrice,
            prevSeg: prev,
            curSeg: cur,
            areaPrev: a1,
            areaCur: a2,
            box: box,
            level: level,
          ),
        );
      }
    }
    return out;
  }

  // ---------------------------------------------------------------- 买卖点

  /// 找三类买卖点。严格按缠论定义，不把背驰当买卖点。
  static List<TradePoint> _findPoints(
    List<Bi> bi,
    List<PenPoint> pens,
    List<AnalyzedBox> boxes,
    List<Divergence> divs,
    List<Bar> bars,
    List<Fractal> fractals,
  ) {
    final out = <TradePoint>[];

    /// 某索引处「最近已开始」的中枢。
    AnalyzedBox? boxAt(int idx) {
      AnalyzedBox? best;
      for (final b in boxes) {
        if (b.s > idx) continue;
        if (best == null || b.s > best.s) best = b;
      }
      return best;
    }

    bool near(double price, double boundary, double height) {
      if (height <= 0) return true;
      return (price - boundary).abs() <= height * nearRatio;
    }

    // ---------- 一买 / 一卖：中枢外侧的背驰 ----------
    for (final d in divs) {
      final box = boxAt(d.idx);
      if (box == null) continue;
      final h = box.height;

      if (!d.isTop && d.price < box.zd && near(d.price, box.zd, h)) {
        out.add(
          TradePoint(
            idx: d.idx,
            kind: '一买',
            price: d.price,
            box: box.box,
            note: '中枢下方底背驰，力度衰减 ${(d.strength * 100).toStringAsFixed(0)}%',
          ),
        );
      }
      if (d.isTop && d.price > box.zg && near(d.price, box.zg, h)) {
        out.add(
          TradePoint(
            idx: d.idx,
            kind: '一卖',
            price: d.price,
            box: box.box,
            note: '中枢上方顶背驰，力度衰减 ${(d.strength * 100).toStringAsFixed(0)}%',
          ),
        );
      }
    }

    // ---------- 二买（C 档：强势底分型优先）----------
    //
    // 口径（用户定）：不再等回调笔走完，而是「一买后出现不破新低、且此后未被跌破的
    // 强势底分型」即标二买；后续跌破分型低点则取消（这里直接不标）。
    // 若一买后没有强势底分型，回退到原来的「回调笔结束」口径。
    for (final p1 in out.where((p) => p.kind == '一买').toList()) {
      Fractal? pick;
      for (final f in fractals) {
        if (f.type != FractalType.bottom || !f.isStrong) continue;
        if (f.midIdx <= p1.idx) continue;
        if (f.low <= p1.price) continue;
        if (_brokenBelow(bars, f)) continue;
        pick = f;
        break;
      }
      if (pick != null) {
        out.add(
          TradePoint(
            idx: pick.midIdx,
            kind: '二买',
            price: pick.low,
            box: boxAt(pick.midIdx)?.box ?? p1.box,
            refPoint: p1,
            note: '强势底分型 ${pick.time} 低点 ${pick.low.toStringAsFixed(2)} 不破一买 ${p1.price.toStringAsFixed(2)}（分型二买）',
          ),
        );
        continue;
      }
      // 回退：回调笔结束且不破前低
      Bi? pullback;
      for (final seg in bi) {
        if (seg.from < p1.idx) continue;
        if (seg.dir == 'down') {
          pullback = seg;
          break;
        }
      }
      if (pullback == null) continue;
      final hasNext = bi.any((s) => s.from >= pullback!.to && s.dir == 'up');
      if (!hasNext) continue;
      if (pullback.toPrice <= p1.price) continue;
      out.add(
        TradePoint(
          idx: pullback.to,
          kind: '二买',
          price: pullback.toPrice,
          box: boxAt(pullback.to)?.box ?? p1.box,
          refPoint: p1,
          note: '回调低点 ${pullback.toPrice.toStringAsFixed(2)} 未破一买 ${p1.price.toStringAsFixed(2)}',
        ),
      );
    }

    // ---------- 二卖：对称 ----------
    for (final p1 in out.where((p) => p.kind == '一卖').toList()) {
      Bi? pullback;
      for (final seg in bi) {
        if (seg.from < p1.idx) continue;
        if (seg.dir == 'up') {
          pullback = seg;
          break;
        }
      }
      if (pullback == null) continue;
      final hasNext = bi.any((s) => s.from >= pullback!.to && s.dir == 'down');
      if (!hasNext) continue;
      if (pullback.toPrice >= p1.price) continue;

      out.add(
        TradePoint(
          idx: pullback.to,
          kind: '二卖',
          price: pullback.toPrice,
          box: boxAt(pullback.to)?.box ?? p1.box,
          refPoint: p1,
          note: '反弹高点 ${pullback.toPrice.toStringAsFixed(2)} 未破一卖 ${p1.price.toStringAsFixed(2)}',
        ),
      );
    }

    // ---------- 三买：离开中枢后回调不跌回 ZG ----------
    //
    // ★ 这是最常被写错的一条。标准定义：
    //   1. 有一笔向上离开中枢（该笔起点在中枢内或下方，终点在 ZG 上方）
    //   2. 之后的回调笔低点 **仍高于 ZG**
    //   3. 不要求背驰——三买是回抽确认，不是力度衰竭
    for (var i = 0; i < bi.length - 1; i++) {
      final leave = bi[i];
      if (leave.dir != 'up') continue;

      final box = boxAt(leave.from);
      if (box == null) continue;

      // ★ 判据是「起点在中枢内或下方」，不是用倍数估。
      //   用 1.1 倍会漏判：起点 115 相对 ZG=110 只有 1.045 倍，
      //   但它明显已经在 ZG 上方了，不算「离开中枢」。
      if (leave.fromPrice > box.zg) continue;
      // 终点必须真的出了中枢
      if (leave.toPrice <= box.zg) continue;

      // C 档：强势底分型确认回抽结束（分型优先）
      Fractal? pick;
      for (final f in fractals) {
        if (f.type != FractalType.bottom || !f.isStrong) continue;
        if (f.midIdx <= leave.to) continue;
        if (f.low <= box.zg) continue;
        if (_brokenBelow(bars, f)) continue;
        pick = f;
        break;
      }
      if (pick != null) {
        out.add(
          TradePoint(
            idx: pick.midIdx,
            kind: '三买',
            price: pick.low,
            box: box.box,
            note: '强势底分型 ${pick.time} 回抽 ${pick.low.toStringAsFixed(2)} 不破 ZG=${box.zg.toStringAsFixed(2)}（分型三买）',
          ),
        );
        continue;
      }

      // 下一笔必须是回调，且低点不跌回 ZG
      final pullback = bi[i + 1];
      if (pullback.dir != 'down') continue;
      if (pullback.toPrice <= box.zg) continue;

      // 回调必须已结束（后面还有笔）
      if (i + 2 >= bi.length) continue;

      out.add(
        TradePoint(
          idx: pullback.to,
          kind: '三买',
          price: pullback.toPrice,
          box: box.box,
          note: '离开中枢后回调低点 ${pullback.toPrice.toStringAsFixed(2)} 未跌回 ZG=${box.zg.toStringAsFixed(2)}',
        ),
      );
    }

    // ---------- 三卖：对称 ----------
    for (var i = 0; i < bi.length - 1; i++) {
      final leave = bi[i];
      if (leave.dir != 'down') continue;

      final box = boxAt(leave.from);
      if (box == null) continue;

      // 同上：起点必须在中枢内或上方
      if (leave.fromPrice < box.zd) continue;
      if (leave.toPrice >= box.zd) continue;

      final pullback = bi[i + 1];
      if (pullback.dir != 'up') continue;
      if (pullback.toPrice >= box.zd) continue;
      if (i + 2 >= bi.length) continue;

      out.add(
        TradePoint(
          idx: pullback.to,
          kind: '三卖',
          price: pullback.toPrice,
          box: box.box,
          note: '离开中枢后反抽高点 ${pullback.toPrice.toStringAsFixed(2)} 未回到 ZD=${box.zd.toStringAsFixed(2)}',
        ),
      );
    }

    // 去重 + 按时间排序
    final seen = <String>{};
    return out.where((p) => seen.add('${p.idx}|${p.kind}')).toList()..sort((a, b) => a.idx - b.idx);
  }

  /// 分型低点之后是否被跌破（用于「二买/三买破掉就取消」）。
  static bool _brokenBelow(List<Bar> bars, Fractal f) {
    for (var k = f.rightIdx + 1; k < bars.length; k++) {
      if (bars[k].l < f.low) return true;
    }
    return false;
  }

  // ---------------------------------------------------------------- 走势类型

  /// 走势类型：按中枢个数与方向判定。
  ///
  /// 缠论定义：
  ///  - 趋势：至少两个同向的中枢（上涨趋势 / 下跌趋势）
  ///  - 盘整：只有一个中枢
  ///  - 无中枢：还没形成
  ///
  /// 注意这和「上升/下降/震荡」不是一个维度——
  /// 后者是价格方向，前者是结构类型。
  static String _structureType(List<AnalyzedBox> boxes, List<Bi> bi) {
    if (boxes.isEmpty) return '无中枢';
    if (boxes.length == 1) return '盘整';

    // 至少两个中枢：看它们的高低关系
    final a = boxes[boxes.length - 2];
    final b = boxes.last;
    if (b.zg > a.zg && b.zd > a.zd) return '上涨趋势';
    if (b.zg < a.zg && b.zd < a.zd) return '下跌趋势';
    return '盘整（中枢重叠）';
  }

  // ---------------------------------------------------------------- MACD

  /// DIF = EMA12 - EMA26。公式没给 MACD，这里自己算（口径同通达信）。
  static List<double> _difFromClose(List<Bar> bars) {
    final n = bars.length;
    final out = List<double>.filled(n, 0);
    if (n == 0) return out;
    var e12 = bars[0].c;
    var e26 = bars[0].c;
    for (var i = 1; i < n; i++) {
      final c = bars[i].c;
      e12 = c * (2.0 / 13.0) + e12 * (11.0 / 13.0);
      e26 = c * (2.0 / 27.0) + e26 * (25.0 / 27.0);
      out[i] = e12 - e26;
    }
    return out;
  }

  /// DEA = EMA9(DIF)。
  static List<double> _deaFromDif(List<double> dif) {
    final n = dif.length;
    final out = List<double>.filled(n, 0);
    for (var i = 1; i < n; i++) {
      out[i] = dif[i] * (2.0 / 10.0) + out[i - 1] * (8.0 / 10.0);
    }
    return out;
  }
}
