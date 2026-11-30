/// 市场主线识别：四层递进判定。
///
///  1) 市场整体有增量（两市成交额环比放大）
///  2) 核心板块有增量（板块成交额环比放大）
///  3) 核心板块的核心个股占据成交额前 50
///  4) 这些股成交额大且涨幅大
///
/// 四层全部成立才算「主线」。
///
/// 精确匹配优先用板块成分股（东财 `fs=b:BKxxxx`）；该接口不可用时自动降级为
/// 个股 `f100` 行业口径，并在每条主线标注 `match_mode`（exact / industry）。
/// 纯只读，请求串行 ≥400ms。
library;

import 'dart:async';

import '../core/net.dart';
import '../core/util.dart';
import 'ttl_cache.dart';
import 'snapshot_store.dart';

class MainlineStock {
  MainlineStock({required this.code, required this.name, required this.changePct, required this.amountYi});
  final String code;
  final String name;
  final double? changePct;
  final double amountYi;
  Map<String, dynamic> toJson() => {'code': code, 'name': name, 'change_pct': changePct, 'amount_yi': amountYi};

  static MainlineStock? fromJson(Object? j) {
    if (j is! Map) return null;
    final code = '${j['code'] ?? ''}';
    if (code.isEmpty) return null;
    final amt = j['amount_yi'];
    return MainlineStock(
      code: code,
      name: '${j['name'] ?? ''}',
      changePct: j['change_pct'] is num ? (j['change_pct'] as num).toDouble() : null,
      amountYi: amt is num ? amt.toDouble() : 0,
    );
  }
}

class MainlineSector {
  MainlineSector({
    required this.code,
    required this.name,
    required this.changePct,
    required this.amountYi,
    required this.amountChangePct,
    required this.upCount,
    required this.downCount,
    required this.hits,
    required this.matchMode,
    required this.score,
    required this.established,
  });

  final String code;
  final String name;
  final double? changePct;
  final double? amountYi;
  final double? amountChangePct;
  final int? upCount;
  final int? downCount;
  final List<MainlineStock> hits;
  final String matchMode;
  final int score;
  final bool established;

  double get hitAmountYi => hits.fold<double>(0, (a, e) => a + e.amountYi);

  Map<String, dynamic> toJson() => {
    'sector': name,
    'code': code,
    'change_pct': changePct,
    'amount_yi': amountYi,
    'amount_change_pct': amountChangePct,
    'up_count': upCount,
    'down_count': downCount,
    'top50_hits': hits.length,
    'hit_amount_yi': double.parse(hitAmountYi.toStringAsFixed(2)),
    'hits': [for (final h in hits) h.toJson()],
    'match_mode': matchMode,
    'score': score,
    'established': established,
  };

  static MainlineSector? fromJson(Object? j) {
    if (j is! Map) return null;
    final m = j.cast<String, dynamic>();
    double? d(Object? v) => v is num ? v.toDouble() : null;
    int? i(Object? v) => v is num ? v.toInt() : null;
    final hitsRaw = m['hits'];
    final hits = <MainlineStock>[];
    if (hitsRaw is List) {
      for (final x in hitsRaw) {
        final s = MainlineStock.fromJson(x);
        if (s != null) hits.add(s);
      }
    }
    return MainlineSector(
      code: '${m['code'] ?? ''}',
      name: '${m['sector'] ?? ''}',
      changePct: d(m['change_pct']),
      amountYi: d(m['amount_yi']),
      amountChangePct: d(m['amount_change_pct']),
      upCount: i(m['up_count']),
      downCount: i(m['down_count']),
      hits: hits,
      matchMode: '${m['match_mode'] ?? 'industry'}',
      score: i(m['score']) ?? 0,
      established: m['established'] == true,
    );
  }
}

class MainlineResult {
  MainlineResult({required this.market, required this.sectors, this.note});
  final Map<String, dynamic> market;
  final List<MainlineSector> sectors;
  final String? note;
  Map<String, dynamic> toJson() => {
    'market': market,
    'sectors': [for (final s in sectors) s.toJson()],
    if (note != null) 'note': note,
  };

  static MainlineResult? fromJson(Map<String, dynamic> j) {
    final mkt = j['market'];
    if (mkt is! Map) return null;
    final secRaw = j['sectors'];
    final secs = <MainlineSector>[];
    if (secRaw is List) {
      for (final x in secRaw) {
        final s = MainlineSector.fromJson(x);
        if (s != null) secs.add(s);
      }
    }
    return MainlineResult(
      market: mkt.cast<String, dynamic>(),
      sectors: secs,
      note: j['note']?.toString(),
    );
  }
}

class MainlineScanner {
  MainlineScanner._();

  static const _ua =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';
  static const _minGapMs = 400;
  static DateTime? _last;

  static Future<T> _serial<T>(Future<T> Function() body) async {
    final now = DateTime.now();
    final last = _last;
    if (last != null) {
      final gap = now.difference(last).inMilliseconds;
      if (gap < _minGapMs) await Future<void>.delayed(Duration(milliseconds: _minGapMs - gap));
    }
    _last = DateTime.now();
    return body();
  }

  static Future<String?> _tryGet(String url, {String ref = 'https://quote.eastmoney.com/'}) async {
    try {
      return await _serial(
        () => Net.text(
          'GET',
          Uri.parse(url),
          headers: {'User-Agent': _ua, 'Referer': ref},
          timeout: const Duration(seconds: 12),
        ),
      );
    } catch (_) {
      return null;
    }
  }

  static List<Map<String, dynamic>> _diff(String txt) {
    final j = tryJsonDecode(txt);
    final data = (j is Map) ? asMapOrNull(asMap(j)['data']) : null;
    final diff = data?['diff'];
    final out = <Map<String, dynamic>>[];
    if (diff is List) {
      for (final e in diff) {
        if (e is Map) out.add(asMap(e));
      }
    }
    return out;
  }

  static Future<List<Map<String, dynamic>>> _clist(String url) async {
    final txt = await _tryGet(url);
    if (txt == null) return const [];
    return _diff(txt);
  }

  /// 指数/板块 日K 成交额序列（元）。最近两根用于环比。
  static Future<List<double>> _klineAmt(String secid) async {
    final url =
        'https://push2his.eastmoney.com/api/qt/stock/kline/get?secid=$secid'
        '&fields1=f1,f2,f3&fields2=f51,f52,f53,f56,f57&klt=101&fqt=1&lmt=2&end=20500101';
    final txt = await _tryGet(url);
    if (txt == null) return const [];
    final j = tryJsonDecode(txt);
    final data = (j is Map) ? asMapOrNull(asMap(j)['data']) : null;
    final kl = data?['klines'];
    final out = <double>[];
    if (kl is List) {
      for (final line in kl) {
        final f = asStr(line).split(',');
        if (f.length >= 5) {
          final v = double.tryParse(f[4]);
          if (v != null) out.add(v);
        }
      }
    }
    return out;
  }

  /// 板块成分股代码集合；接口失败返回 null（触发降级）。
  static Future<Set<String>?> _memberCodes(String bk) async {
    final url =
        'https://push2.eastmoney.com/api/qt/clist/get?pn=1&pz=500&po=1&np=1&fltt=2&invt=2&fid=f6'
        '&ut=7eea3edcaed734bea9cbfc24409ed989&fs=b:$bk&fields=f12,f14';
    final txt = await _tryGet(url);
    if (txt == null) return null;
    final j = tryJsonDecode(txt);
    final data = (j is Map) ? asMapOrNull(asMap(j)['data']) : null;
    final diff = data?['diff'];
    if (diff is! List || diff.isEmpty) return null;
    final codes = <String>{};
    for (final e in diff) {
      if (e is Map) {
        final c = asStr(asMap(e)['f12']);
        if (c.isNotEmpty) codes.add(c);
      }
    }
    return codes.isEmpty ? null : codes;
  }

  static bool _industryMatch(String sectorName, String industry) {
    if (industry.isEmpty) return false;
    return sectorName == industry || sectorName.contains(industry) || industry.contains(sectorName);
  }

  static double? _d(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v);
    return null;
  }

  /// 主入口。[topSectors] 候选板块数，[topStocks] 成交额榜取前几。
  static Future<MainlineResult> scan({int topSectors = 8, int topStocks = 50}) async {
    final key = 'mainline|$topSectors';
    final cached = TtlCache.get<MainlineResult>(key, const Duration(minutes: 2));
    if (cached != null) return cached;
    // 落盘快照：跨进程存活，冷启动也能秒回。盘中 2 分钟、否则沿用同一 TTL。
    final snap = await SnapshotStore.read('mainline_$topSectors', const Duration(minutes: 2));
    if (snap != null) {
      final r = MainlineResult.fromJson(snap);
      if (r != null) {
        TtlCache.put(key, r);
        return r;
      }
    }
    // ---- L1 市场增量（两市 = 沪 + 深）----
    final sh = await _klineAmt('1.000001');
    final sz = await _klineAmt('0.399001');
    double? today;
    double? prev;
    if (sh.length >= 2 && sz.length >= 2) {
      today = sh.last + sz.last;
      prev = sh[sh.length - 2] + sz[sz.length - 2];
    }
    final mktChg = (today != null && prev != null && prev > 0) ? (today - prev) / prev * 100 : null;
    final expanding = mktChg != null && mktChg > 3;
    final market = <String, dynamic>{
      'amount_yi': today == null ? null : (today / 1e8 * 100).round() / 100,
      'prev_amount_yi': prev == null ? null : (prev / 1e8 * 100).round() / 100,
      'change_pct': mktChg == null ? null : (mktChg * 10).round() / 10,
      'expanding': expanding,
      'basis': '两市(沪+深)成交额环比；盘中当日未收盘会偏低',
      'intraday_note': '盘中当日成交额未收盘，环比偏低；收盘后才准',
    };

    // ---- 个股成交额前 N ----
    final stocksRaw = await _clist(
      'https://push2.eastmoney.com/api/qt/clist/get?pn=1&pz=$topStocks&po=1&np=1&fltt=2&invt=2&fid=f6'
      '&ut=7eea3edcaed734bea9cbfc24409ed989&fs=m:0+t:6,m:0+t:80,m:1+t:2,m:1+t:23&fields=f12,f14,f3,f6,f100',
    );
    final stockCodes = <String>{};
    final stockIndustry = <String, String>{};
    final stockByCode = <String, MainlineStock>{};
    double topTotal = 0;
    for (final m in stocksRaw) {
      final code = asStr(m['f12']);
      final amt = _d(m['f6']) ?? 0;
      stockCodes.add(code);
      stockIndustry[code] = asStr(m['f100']);
      stockByCode[code] = MainlineStock(
        code: code,
        name: asStr(m['f14']),
        changePct: _d(m['f3']),
        amountYi: (amt / 1e8 * 100).round() / 100,
      );
      topTotal += amt;
    }

    // ---- 板块榜 ----
    final secRaw = await _clist(
      'https://push2.eastmoney.com/api/qt/clist/get?pn=1&pz=$topSectors&po=1&np=1&fltt=2&invt=2&fid=f3'
      '&ut=7eea3edcaed734bea9cbfc24409ed989&fs=m:90+t:2&fields=f12,f14,f3,f6,f104,f105',
    );

    // ---- 决定匹配模式：先探第一个板块成分股 ----
    String mode = 'industry';
    Set<String>? firstMembers;
    if (secRaw.isNotEmpty) {
      final probe = await _memberCodes(asStr(secRaw.first['f12']));
      if (probe != null) {
        mode = 'exact';
        firstMembers = probe;
      }
    }

    // ---- 逐板块评分 ----
    final sectors = <MainlineSector>[];
    for (var i = 0; i < secRaw.length; i++) {
      final m = secRaw[i];
      final code = asStr(m['f12']);
      final name = asStr(m['f14']);
      final chg = _d(m['f3']);
      final amtYi = ((_d(m['f6']) ?? 0) / 1e8 * 100).round() / 100;

      final trend = await _klineAmt('90.$code');
      double? amtChg;
      if (trend.length >= 2 && trend[trend.length - 2] > 0) {
        amtChg = (trend.last - trend[trend.length - 2]) / trend[trend.length - 2] * 100;
      }

      List<MainlineStock> hits;
      if (mode == 'exact') {
        final Set<String>? members = i == 0 ? firstMembers : await _memberCodes(code);
        if (members == null) {
          // 某个板块成分股拉取失败，该板块按行业口径兜底
          hits = [
            for (final c in stockCodes)
              if (_industryMatch(name, stockIndustry[c] ?? '')) stockByCode[c]!,
          ];
        } else {
          hits = [
            for (final c in members)
              if (stockByCode.containsKey(c)) stockByCode[c]!,
          ];
        }
      } else {
        hits = [
          for (final c in stockCodes)
            if (_industryMatch(name, stockIndustry[c] ?? '')) stockByCode[c]!,
        ];
      }
      hits.sort((a, b) => b.amountYi.compareTo(a.amountYi));

      final hitAmt = hits.fold<double>(0, (a, e) => a + e.amountYi);
      var score = 0.0;
      score += (chg ?? 0) * 6;
      score += (amtChg ?? 0) * 2;
      score += hits.length * 12;
      if (topTotal > 0) score += (hitAmt * 1e8 / topTotal) * 50;
      score = score.clamp(0, 100).toDouble();

      final established = expanding && (amtChg ?? 0) > 0 && hits.isNotEmpty && (chg ?? 0) > 0;

      sectors.add(
        MainlineSector(
          code: code,
          name: name,
          changePct: chg,
          amountYi: amtYi,
          amountChangePct: amtChg == null ? null : (amtChg * 10).round() / 10,
          upCount: m['f104'] is num ? (m['f104'] as num).toInt() : null,
          downCount: m['f105'] is num ? (m['f105'] as num).toInt() : null,
          hits: hits,
          matchMode: mode,
          score: score.round(),
          established: established,
        ),
      );
    }

    sectors.sort((a, b) => b.score.compareTo(a.score));

    String? note;
    if (mode == 'industry') {
      note = '板块成分股接口不可用，已降级为东财行业(f100)口径匹配（match_mode=industry）';
    }

    final result = MainlineResult(market: market, sectors: sectors, note: note);
    TtlCache.put(key, result);
    unawaited(SnapshotStore.write('mainline_$topSectors', result.toJson()));
    return result;
  }
}

/// 渲染成给模型读的中文块。
String renderMainline(MainlineResult r) {
  final b = StringBuffer();
  b.writeln('【市场主线 · 按成交量口径】');
  final m = r.market;
  final chg = m['change_pct'];
  final expanding = m['expanding'] == true;
  final amtYi = m['amount_yi'];
  b.writeln(
    '市场增量：${expanding ? '放量' : '未放量'}'
    '${chg != null ? '（两市成交额环比 ${(chg as num).toStringAsFixed(1)}%，${amtYi ?? '—'}亿）' : ''}',
  );
  if (!expanding) b.writeln('⚠ 市场整体未放量，主线持续性存疑，缺增量的方向不要当主线吹。');
  if (r.sectors.isEmpty) {
    b.writeln('没有取到板块数据。');
    return b.toString().trimRight();
  }
  b.writeln('主线候选（按强度排序）：');
  for (final s in r.sectors) {
    final flag = s.established ? '主线' : '观察';
    final c = s.changePct == null ? '—' : s.changePct!.toStringAsFixed(1);
    final a = s.amountYi == null ? '—' : s.amountYi!.toStringAsFixed(1);
    final ac = s.amountChangePct == null ? '—' : s.amountChangePct!.toStringAsFixed(1);
    b.writeln('  [$flag] ${s.name}（${s.score} 分）· 涨 $c% · 成交额 $a亿 · 环比 $ac% · 占前50 ${s.hits.length} 席');
    if (s.hits.isNotEmpty) {
      final hs = s.hits
          .take(5)
          .map((h) {
            final hc = h.changePct == null ? '—' : h.changePct!.toStringAsFixed(1);
            return '${h.name}($hc%,${h.amountYi.toStringAsFixed(1)}亿)';
          })
          .join(' / ');
      b.writeln('    核心个股：$hs');
    }
  }
  if (r.note != null) b.writeln('说明：${r.note}');
  return b.toString().trimRight();
}
