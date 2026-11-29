/// 典型蜡烛图与组合形态识别。
///
/// ## 职责
///
/// 只做**形态识别**，不参与缠论判定。输出是买点候选的「证据之一」，
/// 由 `buy_opportunity.dart` 统一加权，不单独给结论。
///
/// ## 口径
///
///  - 单根用实体/影线**相对振幅**的比例，不用绝对值——不同价位不可比。
///  - 组合必须前后关系成立，不成立就整条不出现（缺失即沉默）。
///  - 每条都带 `key_low` / `key_high`：形态自己的支撑与压力，
///    下游可直接当止损位和目标位，不需要再推。
///  - 强度只分三档（强/中/弱），按实体相对 ATR 与是否放量定，
///    不做 0-100 打分——分数会让下游误以为可以跨形态比较。
library;

import 'chanlun.dart';

/// 形态方向。
enum CandleBias {
  bull('看涨'),
  bear('看跌'),
  neutral('中性');

  const CandleBias(this.label);
  final String label;
}

/// 一个蜡烛图形态。
class CandlePattern {
  CandlePattern({
    required this.name,
    required this.bias,
    required this.idx,
    required this.date,
    required this.strength,
    required this.basis,
    required this.keyLow,
    required this.keyHigh,
    this.bars = 1,
  });

  final String name;
  final CandleBias bias;

  /// 形态最后一根在原始序列里的索引。
  final int idx;

  /// 形态最后一根的时间。
  final String date;

  /// `强` / `中` / `弱`
  final String strength;

  /// 判定依据，一句话，能自己复算。
  final String basis;

  /// 形态支撑位（做多止损参考）。
  final double keyLow;

  /// 形态压力位（做多目标参考）。
  final double keyHigh;

  /// 形态用了几根 K 线。
  final int bars;

  Map<String, dynamic> toJson() => {
    'name': name,
    'bias': bias.name,
    'bias_label': bias.label,
    'date': date,
    'strength': strength,
    'bars': bars,
    'basis': basis,
    'key_low': _r(keyLow),
    'key_high': _r(keyHigh),
  };

  static double? _r(double v) => v.isFinite ? double.parse(v.toStringAsFixed(2)) : null;
}

/// 扫描入口。
class CandlePatterns {
  const CandlePatterns._();

  /// 扫描最近 [lookback] 根，返回按时间正序的最近 [maxCount] 条。
  ///
  /// 只扫尾部：更早的形态对「现在能不能买」没有意义，只会占 token。
  static List<CandlePattern> scan(List<Bar> bars, {int lookback = 60, int maxCount = 8}) {
    if (bars.length < 5) return const [];
    final n = bars.length;
    final start = n - lookback < 1 ? 1 : n - lookback;
    final atr = _avgRange(bars, 20);
    final volMa = _avgVol(bars, 5);
    final out = <CandlePattern>[];

    for (var i = start; i < n; i++) {
      final b = bars[i];
      final range = b.h - b.l;
      if (range <= 0) continue;

      final body = (b.c - b.o).abs();
      final upper = b.h - (b.o > b.c ? b.o : b.c);
      final lower = (b.o < b.c ? b.o : b.c) - b.l;
      final isBull = b.c >= b.o;
      final heavy = volMa > 0 && b.v > volMa * 1.3;

      // ---------------- 单根 ----------------
      if (body <= range * 0.1 && range >= atr * 0.5) {
        out.add(
          CandlePattern(
            name: '十字星',
            bias: CandleBias.neutral,
            idx: i,
            date: b.t,
            strength: '中',
            basis: '实体 ${_p(body)} / 振幅 ${_p(range)} = ${(body / range * 100).toStringAsFixed(0)}%',
            keyLow: b.l,
            keyHigh: b.h,
          ),
        );
      }

      if (body > 0 && lower >= body * 2 && upper <= body * 0.8) {
        final down = _isDownBefore(bars, i, 5);
        out.add(
          CandlePattern(
            name: down ? '锤子线' : '上吊线',
            bias: down ? CandleBias.bull : CandleBias.bear,
            idx: i,
            date: b.t,
            strength: _strength(body, atr, heavy),
            basis: '下影 ${_p(lower)} ≥ 实体×2（${_p(body)}），上影 ${_p(upper)}，前 5 根${down ? '下跌' : '上涨'}',
            keyLow: b.l,
            keyHigh: b.h,
          ),
        );
      }

      if (body > 0 && upper >= body * 2 && lower <= body * 0.5) {
        final down = _isDownBefore(bars, i, 5);
        out.add(
          CandlePattern(
            name: down ? '倒锤子' : '射击之星',
            bias: down ? CandleBias.bull : CandleBias.bear,
            idx: i,
            date: b.t,
            strength: _strength(body, atr, heavy),
            basis: '上影 ${_p(upper)} ≥ 实体×2（${_p(body)}），前 5 根${down ? '下跌' : '上涨'}',
            keyLow: b.l,
            keyHigh: b.h,
          ),
        );
      }

      if (body >= atr * 1.5 && body >= range * 0.6) {
        out.add(
          CandlePattern(
            name: isBull ? '大阳线' : '大阴线',
            bias: isBull ? CandleBias.bull : CandleBias.bear,
            idx: i,
            date: b.t,
            strength: '强',
            basis:
                '实体 ${_p(body)} = ${(body / atr).toStringAsFixed(1)}×ATR，占振幅 ${(body / range * 100).toStringAsFixed(0)}%',
            keyLow: b.l,
            keyHigh: b.h,
          ),
        );
      }

      if (body >= atr && upper <= range * 0.05 && lower <= range * 0.05) {
        out.add(
          CandlePattern(
            name: isBull ? '光头光脚阳线' : '光头光脚阴线',
            bias: isBull ? CandleBias.bull : CandleBias.bear,
            idx: i,
            date: b.t,
            strength: _strength(body, atr, heavy),
            basis: '上下影均 ≤ 振幅 5%，单边${isBull ? '买盘' : '卖盘'}压倒',
            keyLow: b.l,
            keyHigh: b.h,
          ),
        );
      }

      final p = bars[i - 1];
      final pBody = (p.c - p.o).abs();
      final pRange = p.h - p.l;
      if (pRange <= 0) continue;

      // ---------------- 双根 ----------------
      if (p.c < p.o && b.c > b.o && b.o <= p.c && b.c >= p.o && body > pBody) {
        out.add(
          CandlePattern(
            name: '看涨吞没',
            bias: CandleBias.bull,
            idx: i,
            date: b.t,
            strength: _strength(body, atr, heavy),
            basis: '前阴实体 ${_p(p.o)}~${_p(p.c)}，今阳实体 ${_p(b.o)}~${_p(b.c)} 完全包住',
            keyLow: p.l < b.l ? p.l : b.l,
            keyHigh: b.h,
            bars: 2,
          ),
        );
      }

      if (p.c > p.o && b.c < b.o && b.o >= p.c && b.c <= p.o && body > pBody) {
        out.add(
          CandlePattern(
            name: '看跌吞没',
            bias: CandleBias.bear,
            idx: i,
            date: b.t,
            strength: _strength(body, atr, heavy),
            basis: '前阳实体 ${_p(p.o)}~${_p(p.c)}，今阴实体 ${_p(b.o)}~${_p(b.c)} 完全包住',
            keyLow: b.l,
            keyHigh: p.h > b.h ? p.h : b.h,
            bars: 2,
          ),
        );
      }

      if (p.c > p.o && b.c < b.o && b.o > p.c && b.c < p.o + pBody * 0.5 && b.c > p.o) {
        out.add(
          CandlePattern(
            name: '乌云盖顶',
            bias: CandleBias.bear,
            idx: i,
            date: b.t,
            strength: _strength(body, atr, heavy),
            basis: '高开 ${_p(b.o)} 后收 ${_p(b.c)}，吞掉前阳实体的 ${((p.c - b.c) / pBody * 100).toStringAsFixed(0)}%',
            keyLow: b.l,
            keyHigh: b.h,
            bars: 2,
          ),
        );
      }

      if (p.c < p.o && b.c > b.o && b.o < p.c && b.c > p.o + pBody * 0.5 && b.c < p.c) {
        out.add(
          CandlePattern(
            name: '曙光初现',
            bias: CandleBias.bull,
            idx: i,
            date: b.t,
            strength: _strength(body, atr, heavy),
            basis: '低开 ${_p(b.o)} 后收 ${_p(b.c)}，收复前阴实体的 ${((b.c - p.c) / pBody * 100).toStringAsFixed(0)}%',
            keyLow: b.l,
            keyHigh: p.h,
            bars: 2,
          ),
        );
      }

      if (b.h <= p.h && b.l >= p.l && pBody > 0 && body < pBody * 0.6) {
        out.add(
          CandlePattern(
            name: '孕线',
            bias: CandleBias.neutral,
            idx: i,
            date: b.t,
            strength: '中',
            basis: '今实体 ${_p(body)} 收在前实体 ${_p(pBody)} 之内，方向待选',
            keyLow: b.l,
            keyHigh: p.h,
            bars: 2,
          ),
        );
      }

      if (i < 2) continue;
      final p2 = bars[i - 2];

      // ---------------- 三根 ----------------
      final midBody = pBody;
      final firstDown = p2.c < p2.o;
      final lastUp = b.c > b.o;

      if (firstDown && midBody <= (p2.h - p2.l) * 0.35 && lastUp && b.c > (p2.o + p2.c) / 2) {
        out.add(
          CandlePattern(
            name: '早晨之星',
            bias: CandleBias.bull,
            idx: i,
            date: b.t,
            strength: '强',
            basis: '长阴 → 小实体 ${_p(midBody)} → 阳线收 ${_p(b.c)} 站上前阴中点 ${_p((p2.o + p2.c) / 2)}',
            keyLow: p.l < b.l ? p.l : b.l,
            keyHigh: p.h > b.h ? p.h : b.h,
            bars: 3,
          ),
        );
      }

      if (!firstDown && midBody <= (p2.h - p2.l) * 0.35 && !lastUp && b.c < (p2.o + p2.c) / 2) {
        out.add(
          CandlePattern(
            name: '黄昏之星',
            bias: CandleBias.bear,
            idx: i,
            date: b.t,
            strength: '强',
            basis: '长阳 → 小实体 ${_p(midBody)} → 阴线收 ${_p(b.c)} 跌破前阳中点 ${_p((p2.o + p2.c) / 2)}',
            keyLow: p.l < b.l ? p.l : b.l,
            keyHigh: p.h > b.h ? p.h : b.h,
            bars: 3,
          ),
        );
      }

      final threeUp = p2.c > p2.o && p.c > p.o && b.c > b.o;
      if (threeUp && p.c > p2.c && b.c > p.c && p.o >= p2.c * 0.99 && b.o >= p.c * 0.99) {
        out.add(
          CandlePattern(
            name: '红三兵',
            bias: CandleBias.bull,
            idx: i,
            date: b.t,
            strength: '强',
            basis: '三连阳，收盘 ${_p(p2.c)} → ${_p(p.c)} → ${_p(b.c)} 逐根抬高',
            keyLow: p2.l,
            keyHigh: b.h,
            bars: 3,
          ),
        );
      }

      final threeDown = p2.c < p2.o && p.c < p.o && b.c < b.o;
      if (threeDown && p.c < p2.c && b.c < p.c && p.o <= p2.c * 1.01 && b.o <= p.c * 1.01) {
        out.add(
          CandlePattern(
            name: '三只乌鸦',
            bias: CandleBias.bear,
            idx: i,
            date: b.t,
            strength: '强',
            basis: '三连阴，收盘 ${_p(p2.c)} → ${_p(p.c)} → ${_p(b.c)} 逐根走低',
            keyLow: b.l,
            keyHigh: p2.h,
            bars: 3,
          ),
        );
      }

      if (p2.c > p2.o && p.c < p.o && b.c > b.o && p.c > p2.o && b.c > p2.c) {
        out.add(
          CandlePattern(
            name: '两阳夹一阴',
            bias: CandleBias.bull,
            idx: i,
            date: b.t,
            strength: _strength(body, atr, heavy),
            basis: '阳 ${_p(p2.c)} → 阴 ${_p(p.c)} 未破前阳开盘 ${_p(p2.o)} → 阳 ${_p(b.c)} 新高',
            keyLow: p2.l < p.l ? p2.l : p.l,
            keyHigh: b.h,
            bars: 3,
          ),
        );
      }
    }

    if (out.length > maxCount) return out.sublist(out.length - maxCount);
    return out;
  }

  /// 收盘在当根振幅中的位置：0 = 最低，1 = 最高。
  static double closePos(Bar b) {
    final r = b.h - b.l;
    if (r <= 0) return 0.5;
    return (b.c - b.l) / r;
  }

  /// 最近 [n] 根的平均振幅，用来做「实体够不够大」的基准。
  static double _avgRange(List<Bar> bars, int n) {
    final from = bars.length - n < 0 ? 0 : bars.length - n;
    var sum = 0.0;
    var cnt = 0;
    for (var i = from; i < bars.length; i++) {
      sum += bars[i].h - bars[i].l;
      cnt++;
    }
    return cnt == 0 ? 0 : sum / cnt;
  }

  static double _avgVol(List<Bar> bars, int n) {
    final from = bars.length - n < 0 ? 0 : bars.length - n;
    var sum = 0.0;
    var cnt = 0;
    for (var i = from; i < bars.length; i++) {
      sum += bars[i].v;
      cnt++;
    }
    return cnt == 0 ? 0 : sum / cnt;
  }

  /// [i] 之前 [n] 根是不是下跌的（收盘逐级走低）。
  static bool _isDownBefore(List<Bar> bars, int i, int n) {
    final from = i - n < 0 ? 0 : i - n;
    if (i - from < 2) return false;
    final a = bars[from].c;
    final b = bars[i - 1].c;
    return b < a;
  }

  static String _strength(double body, double atr, bool heavy) {
    if (atr <= 0) return '中';
    if (body >= atr * 1.5 && heavy) return '强';
    if (body >= atr * 0.8) return '中';
    return '弱';
  }

  static String _p(double v) => v.toStringAsFixed(2);
}
