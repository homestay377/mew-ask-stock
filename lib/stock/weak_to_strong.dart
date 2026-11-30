/// 弱转强识别。
///
/// ## 什么叫弱转强
///
/// 昨日盘面是「弱」的（阴线/长上影/收盘在低位/跌停/烂板/放量下跌），
/// 今日盘面变成「强」（高开高走/收复昨日实体/放量阳线/涨停/缩量回踩后拉起）。
/// 这是 A 股短线最有效的低位反转信号之一，但**必须逐条给依据**，
/// 否则就是「看着像」。
///
/// ## 计分与门槛
///
/// 先过**必要条件**（`gate`），不满足直接判「不成立」——
/// 这一步不做加权，避免「四条里对三条也算弱转强」这种糊弄。
///
/// 过了门槛才计分，分数只用于**同一只股票不同日期之间的排序**，
/// 不用于跨股票比较，也不换算成概率。
///
/// ## 与缠论的关系
///
/// 弱转强只是「介入时机」的辅助证据，**不替代**买卖点。
/// 输出里明确写 `independent_of_chan=true`，下游不会拿它当结构信号。
library;

import 'chanlun.dart';

/// 弱转强判定结果。
class WeakToStrong {
  WeakToStrong({
    required this.ok,
    required this.grade,
    required this.score,
    required this.idx,
    required this.date,
    required this.gatePassed,
    required this.gateFailed,
    required this.evidence,
    required this.entry,
    required this.stop,
    required this.target,
    required this.position,
  });

  /// 必要条件是否全过。
  final bool ok;

  /// `强` / `中` / `弱` / `不成立`
  final String grade;

  /// 0-100，只用于同标的不同日期排序。
  final int score;

  final int idx;
  final String date;

  /// 已满足的必要条件。
  final List<String> gatePassed;

  /// 未满足的必要条件（为空表示全过）。
  final List<String> gateFailed;

  /// 加分项，每条都带具体数字。
  final List<String> evidence;

  /// 触发价（今日高点上方一点点，或昨日实体上沿）。
  final double entry;

  /// 失效价（昨日低点下方）。
  final double stop;

  /// 第一目标（昨日实体上沿 / 前高）。
  final double target;

  /// 结构位置：触发日收盘相对最近中枢的位置（中枢上方/内/下方/无中枢）。
  final String position;

  Map<String, dynamic> toJson() => {
    'ok': ok,
    'grade': grade,
    'score': score,
    'date': date,
    'gate_passed': gatePassed,
    'gate_failed': gateFailed,
    'evidence': evidence,
    'entry': _r(entry),
    'stop': _r(stop),
    'target': _r(target),
    'position': position,
    'risk_reward': _rr(),
    'independent_of_chan': true,
    'note': '弱转强是介入时机证据，不替代缠论买卖点；止损必须按 stop 执行',
  };

  String? _rr() {
    final risk = entry - stop;
    if (risk <= 0) return null;
    final reward = target - entry;
    if (reward <= 0) return null;
    return '1:${(reward / risk).toStringAsFixed(2)}';
  }

  static double? _r(double v) => v.isFinite ? double.parse(v.toStringAsFixed(2)) : null;
}

/// 扫描入口。
class WeakToStrongScanner {
  const WeakToStrongScanner._();

  /// 只在最近 [window] 根里找，太早的没有交易价值。
  static const window = 10;

  /// 扫描并返回最强的一条（同一天只可能有一条）。
  static WeakToStrong? latest(List<Bar> bars, {List<ChanBox>? boxes}) {
    if (bars.length < 8) return null;
    final n = bars.length;
    final volMa5 = _avgVol(bars, 5, n - 1);
    final from = n - window < 2 ? 2 : n - window;

    WeakToStrong? best;
    for (var i = from; i < n; i++) {
      final r = _at(bars, i, volMa5, boxes);
      if (r == null) continue;
      if (!r.ok) {
        // 不成立也保留：调用方要看「差哪一条」
        if (i == n - 1) best ??= r;
        continue;
      }
      if (best == null || !best.ok || r.score >= best.score) best = r;
    }
    return best;
  }

  static WeakToStrong? _at(List<Bar> bars, int i, double volMa5, List<ChanBox>? boxes) {
    final p = bars[i - 1];
    final b = bars[i];
    final range = p.h - p.l;
    final body = (b.c - b.o).abs();
    final bRange = b.h - b.l;

    final pBody = (p.c - p.o).abs();
    // ★ 零振幅要当成「不满足」，不能直接 return null。
    //   一字板（涨停/跌停封死）在 A 股每天都有，直接丢会让调用方看不到
    //   「今天是一字板所以判不了」这个事实，只能看到「没有结果」。
    //   收盘位置在零振幅时按 0.5 处理，随后由 gate 明确判失败。
    final pClosePos = range <= 0 ? 0.5 : (p.c - p.l) / range;
    final bClosePos = bRange <= 0 ? 0.5 : (b.c - b.l) / bRange;
    final gap = (b.o - p.c) / (p.c == 0 ? 1 : p.c);

    // ---------- 必要条件 ----------
    final passed = <String>[];
    final failed = <String>[];

    void need(bool cond, String pass, String fail) {
      if (cond) {
        passed.add(pass);
      } else {
        failed.add(fail);
      }
    }

    // 1) 昨天必须是「弱」的：收阴，或长上影，或收盘在振幅下 40%
    final yesterdayWeak =
        (p.c < p.o) || (pClosePos < 0.4) || ((p.h - (p.o > p.c ? p.o : p.c)) > pBody * 1.5 && pBody > 0);
    need(
      yesterdayWeak,
      '昨日偏弱：${p.c < p.o ? '收阴' : '收盘位于振幅 ${(pClosePos * 100).toStringAsFixed(0)}% 处'}',
      '昨日不弱：收阳且收盘在振幅 ${(pClosePos * 100).toStringAsFixed(0)}% 处',
    );

    // 2) 今天必须收阳，且收盘在振幅上 60%
    need(
      b.c > b.o && bClosePos > 0.6,
      '今日收阳且收在振幅 ${(bClosePos * 100).toStringAsFixed(0)}% 处',
      '今日未收强阳（实体 ${b.c > b.o ? '阳' : '阴'}，收盘位置 ${(bClosePos * 100).toStringAsFixed(0)}%）',
    );

    // 3) 今天必须收复昨日实体的一半以上
    final midOfPrev = (p.o + p.c) / 2;
    need(b.c > midOfPrev, '收盘 ${_p(b.c)} 收复昨日实体中点 ${_p(midOfPrev)}', '收盘 ${_p(b.c)} 未收复昨日实体中点 ${_p(midOfPrev)}');

    // 4) 不能是「一字板式」跳空后无量——要能看到真实承接
    need(b.h > b.l, '今日有振幅 ${_p(bRange)}，存在真实成交区间', '今日无振幅（一字板），无法判断承接');

    final ok = failed.isEmpty;

    // ---------- 加分项 ----------
    final ev = <String>[];
    var score = 0;

    if (gap > 0) {
      ev.add('高开 ${(gap * 100).toStringAsFixed(2)}%（昨收 ${_p(p.c)} → 今开 ${_p(b.o)}）');
      score += gap > 0.02 ? 18 : 10;
    } else if (gap > -0.01) {
      ev.add('平开（${(gap * 100).toStringAsFixed(2)}%）');
      score += 5;
    } else {
      ev.add('低开 ${(gap * 100).toStringAsFixed(2)}% 后拉回（洗盘型）');
      score += 8;
    }

    if (volMa5 > 0) {
      final vr = b.v / volMa5;
      ev.add('量比 ${vr.toStringAsFixed(2)}（今量 ${_fmtVol(b.v)} / 5日均 ${_fmtVol(volMa5)}）');
      if (vr >= 1.5) {
        score += 20;
      } else if (vr >= 1.0) {
        score += 10;
      } else if (vr < 0.7) {
        score -= 8;
        ev.add('缩量上涨，承接力偏弱');
      }
    }

    if (pBody > 0 && body > pBody) {
      ev.add('今日实体 ${_p(body)} 大于昨日 ${_p(pBody)}（实体吞没）');
      score += 15;
    }

    final prevLow = p.l;
    if (b.l > prevLow) {
      ev.add('今日最低 ${_p(b.l)} 高于昨日最低 ${_p(prevLow)}（未破前低）');
      score += 12;
    }

    final prevHigh = p.h;
    if (b.c > prevHigh) {
      ev.add('收盘 ${_p(b.c)} 突破昨日最高 ${_p(prevHigh)}');
      score += 18;
    }

    if (pClosePos < 0.25 && bClosePos > 0.75) {
      ev.add('收盘位置从 ${(pClosePos * 100).toStringAsFixed(0)}% 反转到 ${(bClosePos * 100).toStringAsFixed(0)}%（极弱转极强）');
      score += 12;
    }

    if (i >= 2) {
      final p2 = bars[i - 2];
      if (p2.c < p2.o && p.c < p.o && b.c > b.o) {
        ev.add('两连阴后首阳（第 3 根反转）');
        score += 8;
      }
    }

    score = score.clamp(0, 100);

    final entry = b.h > p.h ? b.h : (p.h > b.c ? p.h : b.c);
    final stop = prevLow;
    final target = _recentHigh(bars, i);
    final position = _positionOf(i, b, boxes);

    final grade = !ok
        ? '不成立'
        : score >= 60
        ? '强'
        : score >= 35
        ? '中'
        : '弱';

    return WeakToStrong(
      ok: ok,
      grade: grade,
      score: score,
      idx: i,
      date: b.t,
      gatePassed: passed,
      gateFailed: failed,
      evidence: ev,
      entry: entry,
      stop: stop,
      target: target > entry ? target : entry * 1.03,
      position: position,
    );
  }

  /// 触发日收盘相对最近中枢的位置。无中枢返回「无中枢」。
  static String _positionOf(int i, Bar b, List<ChanBox>? boxes) {
    if (boxes == null || boxes.isEmpty) return '无中枢';
    ChanBox? box;
    for (final x in boxes) {
      if (x.s <= i && i <= x.e) {
        box = x;
        break;
      }
    }
    if (box == null) {
      for (final x in boxes) {
        if (x.e <= i) box = x;
      }
    }
    box ??= boxes.first;
    if (b.c > box.zg) return '中枢上方';
    if (b.c < box.zd) return '中枢下方';
    return '中枢内';
  }

  /// 前 [n] 根里的最高价，作为第一目标；都没有就用今收 ×1.05。
  static double _recentHigh(List<Bar> bars, int i) {
    final from = i - 20 < 0 ? 0 : i - 20;
    var hi = 0.0;
    for (var k = from; k < i; k++) {
      if (bars[k].h > hi) hi = bars[k].h;
    }
    return hi > 0 ? hi : bars[i].c * 1.05;
  }

  static double _avgVol(List<Bar> bars, int n, int end) {
    final from = end - n < 0 ? 0 : end - n;
    var sum = 0.0;
    var cnt = 0;
    for (var i = from; i < end; i++) {
      sum += bars[i].v;
      cnt++;
    }
    return cnt == 0 ? 0 : sum / cnt;
  }

  static String _fmtVol(double v) {
    if (v >= 1e8) return '${(v / 1e8).toStringAsFixed(2)}亿';
    if (v >= 1e4) return '${(v / 1e4).toStringAsFixed(1)}万';
    return v.toStringAsFixed(0);
  }

  static String _p(double v) => v.toStringAsFixed(2);
}
