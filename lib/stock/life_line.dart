/// 主线生命线：按交易日把市场与板块的当日状态摞成一条线。
///
/// ## 为什么要有这个文件
///
/// 用户判断主线的口径里，有一半的判据是**跨天比较**：
///  - 「成交额连续三天逐日放大」
///  - 「涨停家数从 2 家→5 家→12 家扩散」
///  - 「分歧后能不能再转一致」
///  - 「走到第几天了，还能不能上」
///
/// 在此之前，App 只知道「今天」。今天放大是真的，但「连续三天」算不出来，
/// 「第几天」也无从谈起——因为昨天的数据从来没被留下来。
///
/// 这个文件只做一件事：**每天收盘后把当日状态追加一行，永不删除。**
/// 它不做判断、不改任何现有口径、不参与买卖点计算。
///
/// ## 三条纪律
///
///  - **只写不删**：一行一条，按月份分文件；历史是资产，删了就永久补不回来。
///  - **幂等**：同一天重复调用不会写第二行。
///  - **不改判定**：这里读 [MainlineScanner] 的结果，不反过来影响它。
///
/// ## 缺口是无法补齐的
///
/// 涨停家数、龙头连板、中军涨幅这些接口只给「当日」，过去的日子拿不回来。
/// 所以这条线只能从开始运行那天积累——这也是为什么它必须现在就做。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/net.dart';
import '../core/paths.dart';
import '../core/util.dart';
import 'em_gate.dart';
import 'mainline.dart';

/// 一个板块在某一交易日的状态。
class LifeSector {
  LifeSector({
    required this.name,
    this.amountYi,
    this.sharePct,
    this.limitUp,
    this.leader,
    this.leaderChangePct,
    this.top50Hits,
    this.matchMode,
  });

  /// 板块名。
  final String name;

  /// 板块成交额（亿）。
  final double? amountYi;

  /// 占全市场成交额比重（%）。
  final double? sharePct;

  /// 板块内涨停家数。
  final int? limitUp;

  /// 中军（板块内市值最大的票）名称。
  final String? leader;

  /// 中军涨跌幅（%）。
  final double? leaderChangePct;

  /// 占全市场成交额前 50 的席位数。
  final int? top50Hits;

  /// `exact` / `industry`。降级口径必须留着，否则历史数据无法解释。
  final String? matchMode;

  Map<String, dynamic> toJson() => {
    'name': name,
    if (amountYi != null) 'amount_yi': amountYi,
    if (sharePct != null) 'share_pct': sharePct,
    if (limitUp != null) 'limit_up': limitUp,
    if (leader != null) 'leader': leader,
    if (leaderChangePct != null) 'leader_chg': leaderChangePct,
    if (top50Hits != null) 'top50': top50Hits,
    if (matchMode != null) 'match_mode': matchMode,
  };

  static LifeSector? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = asStr(j['name']);
    if (name.isEmpty) return null;
    double? d(Object? v) => v is num ? v.toDouble() : null;
    int? i(Object? v) => v is num ? v.toInt() : null;
    return LifeSector(
      name: name,
      amountYi: d(j['amount_yi']),
      sharePct: d(j['share_pct']),
      limitUp: i(j['limit_up']),
      leader: j['leader']?.toString(),
      leaderChangePct: d(j['leader_chg']),
      top50Hits: i(j['top50']),
      matchMode: j['match_mode']?.toString(),
    );
  }
}

/// 一个交易日的全貌。
class LifeRecord {
  LifeRecord({required this.date, this.marketAmountYi, this.marketChangePct, this.sectors = const []});

  /// 交易日 `yyyy-MM-dd`。
  final String date;

  /// 两市成交额（亿）。
  final double? marketAmountYi;

  /// 两市成交额环比（%）。
  final double? marketChangePct;

  final List<LifeSector> sectors;

  /// 按板块名取，取不到返回 null（缺失即沉默）。
  LifeSector? sector(String name) {
    for (final s in sectors) {
      if (s.name == name) return s;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
    'date': date,
    if (marketAmountYi != null) 'mkt_amount_yi': marketAmountYi,
    if (marketChangePct != null) 'mkt_chg': marketChangePct,
    'sectors': [for (final s in sectors) s.toJson()],
  };

  static LifeRecord? fromJson(Object? j) {
    if (j is! Map) return null;
    final date = asStr(j['date']);
    if (date.length < 10) return null;
    double? d(Object? v) => v is num ? v.toDouble() : null;
    final raw = j['sectors'];
    final list = <LifeSector>[];
    if (raw is List) {
      for (final x in raw) {
        final s = LifeSector.fromJson(x);
        if (s != null) list.add(s);
      }
    }
    return LifeRecord(
      date: date,
      marketAmountYi: d(j['mkt_amount_yi']),
      marketChangePct: d(j['mkt_chg']),
      sectors: list,
    );
  }
}

/// 跨日事实统计。**只算已经发生的事，不做判断。**
///
/// 这些数字是「连续第几天」这个问题的唯一来源。它们不排序、不打分、不给结论。
class LifeStats {
  const LifeStats._();

  /// 某板块成交额连续放大天数（含最后一天）。
  ///
  /// 1 = 只有最后一天比前一天大；0 = 最后一天没有放大或数据不足。
  /// 这个口径就是用户说的「连续三天逐日放大」里的那个天数。
  static int expandStreak(List<LifeRecord> records, String sector) {
    if (records.length < 2) return 0;
    var streak = 0;
    // 从最后一天往前比：今天的额 > 昨天的额，才算今天在放大
    for (var i = records.length - 1; i >= 1; i--) {
      final cur = records[i].sector(sector)?.amountYi;
      final prev = records[i - 1].sector(sector)?.amountYi;
      if (cur == null || prev == null || prev <= 0) break;
      if (cur > prev) {
        streak++;
      } else {
        break;
      }
    }
    return streak;
  }

  /// 某板块最近 [n] 个交易日的涨停家数序列（缺的不补，直接跳过）。
  static List<int>? limitUpSeries(List<LifeRecord> records, String sector, {int n = 6}) {
    if (records.isEmpty) return null;
    final out = <int>[];
    final start = records.length > n ? records.length - n : 0;
    for (var i = start; i < records.length; i++) {
      final v = records[i].sector(sector)?.limitUp;
      if (v != null) out.add(v);
    }
    return out.isEmpty ? null : out;
  }

  /// 某板块最近 [n] 个交易日的中军涨跌幅序列。
  static List<double>? leaderSeries(List<LifeRecord> records, String sector, {int n = 6}) {
    if (records.isEmpty) return null;
    final out = <double>[];
    final start = records.length > n ? records.length - n : 0;
    for (var i = start; i < records.length; i++) {
      final v = records[i].sector(sector)?.leaderChangePct;
      if (v != null) out.add(v);
    }
    return out.isEmpty ? null : out;
  }

  /// 这个板块连续出现在榜上多少天（含最后一天）。
  ///
  /// 「在榜」= 当天记录里有这个板块名。用来回答「这条线走到第几天」。
  static int presenceDays(List<LifeRecord> records, String sector) {
    var days = 0;
    for (var i = records.length - 1; i >= 0; i--) {
      if (records[i].sector(sector) != null) {
        days++;
      } else {
        break;
      }
    }
    return days;
  }

  /// 涨停家数是扩散还是收缩：最后一天 vs 前一天。
  static String limitUpTrend(List<LifeRecord> records, String sector) {
    if (records.length < 2) return '数据不足';
    final last = records[records.length - 1].sector(sector)?.limitUp;
    final prev = records[records.length - 2].sector(sector)?.limitUp;
    if (last == null || prev == null) return '数据不足';
    if (last > prev) return '扩散';
    if (last < prev) return '收缩';
    return '持平';
  }
}

/// 生命线的落盘层。
///
/// 触发方式（用户选定）：**只在打开 App 时检查**。不引入后台任务，
/// 不依赖 workmanager。代价是没打开的那天没有数据——这是明确接受的取舍。
class LifeLine {
  LifeLine._();

  /// 一个月一个文件，避免单文件无限增长。
  static Directory get _dir => Directory('${AppPaths.support.path}/stock/life');

  static File _fileOf(String yyyyMm) => File('${_dir.path}/$yyyyMm.jsonl');

  static String _monthOf(String date) => date.length >= 7 ? date.substring(0, 7) : date;

  /// 读最近 [n] 个交易日的记录（按日期升序）。跨月自动读两个文件。
  static Future<List<LifeRecord>> recent({int n = 20}) async {
    final all = <LifeRecord>[];
    // 往回最多读 3 个月：60 个交易日足够覆盖「连续 N 天」这类问题。
    final now = DateTime.now();
    final months = <String>[];
    for (var i = 0; i < 3; i++) {
      final d = DateTime(now.year, now.month - i, 1);
      months.add('${d.year}-${d.month.toString().padLeft(2, '0')}');
    }
    for (final m in months) {
      all.addAll(await _readMonth(m));
    }
    all.sort((a, b) => a.date.compareTo(b.date));
    if (all.length <= n) return all;
    return all.sublist(all.length - n);
  }

  static Future<List<LifeRecord>> _readMonth(String yyyyMm) async {
    try {
      final f = _fileOf(yyyyMm);
      if (!await f.exists()) return const [];
      final out = <LifeRecord>[];
      for (final line in (await f.readAsString()).split('\n')) {
        final t = line.trim();
        if (t.isEmpty) continue;
        try {
          final r = LifeRecord.fromJson(jsonDecode(t));
          if (r != null) out.add(r);
        } catch (_) {
          // 单行坏了就跳过：一条脏数据不该污染整条生命线。
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 某天是否已经归档过。
  static Future<bool> has(String date) async {
    final list = await _readMonth(_monthOf(date));
    return list.any((r) => r.date == date);
  }

  /// 追加一行。已存在则跳过（幂等）。写失败静默——归档只影响明天能不能比较，
  /// 不该让任何界面报错。
  static Future<bool> _append(LifeRecord r) async {
    try {
      if (await has(r.date)) return false;
      await _dir.create(recursive: true);
      final f = _fileOf(_monthOf(r.date));
      // 先读再写：文件小（每月几十行），整份重写比并发 append 更安全。
      final prev = await f.exists() ? await f.readAsString() : '';
      final buf = StringBuffer(prev);
      if (buf.isNotEmpty && !buf.toString().endsWith('\n')) buf.write('\n');
      buf.writeln(jsonEncode(r.toJson()));
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(buf.toString(), flush: true);
      await tmp.rename(f.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 最近一个**已经收盘**的交易日。
  ///
  /// 盘中打开时，最后一根 K 线是还没走完的今天，拿它归档会把半天的数据固化下来。
  /// 所以这里自己看一眼上证日线：是今天且还没到 15:00，就退一天。
  /// 只发一个请求，失败返回 null（拿不到日期就不归档，宁可少一天也不要写错一天）。
  static Future<String?> lastClosedDate() async {
    const url =
        'https://push2his.eastmoney.com/api/qt/stock/kline/get?secid=1.000001'
        '&fields1=f1,f2,f3&fields2=f51,f52,f53,f56,f57&klt=101&fqt=1&lmt=3&end=20500101';
    try {
      final uri = Uri.parse(url);
      final gate = await EmGate.run(
        uri,
        () => Net.text(
          'GET',
          uri,
          headers: {
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36',
            'Referer': 'https://quote.eastmoney.com/',
          },
          timeout: const Duration(seconds: 12),
        ),
        capability: 'life_line',
      );
      if (!gate.ok) return null;
      final txt = gate.value!;
      final j = tryJsonDecode(txt);
      final data = (j is Map) ? asMapOrNull(asMap(j)['data']) : null;
      final kl = data?['klines'];
      if (kl is! List || kl.isEmpty) return null;
      final dates = <String>[];
      for (final line in kl) {
        final f = asStr(line).split(',');
        if (f.isNotEmpty && f[0].length >= 10) dates.add(f[0].substring(0, 10));
      }
      if (dates.isEmpty) return null;
      final last = dates.last;
      final now = DateTime.now();
      final today = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      // 最后一根是今天，但还没收盘（15:00 前）→ 今天未定型
      if (last == today && now.hour * 60 + now.minute < 15 * 60) {
        return dates.length >= 2 ? dates[dates.length - 2] : null;
      }
      return last;
    } catch (_) {
      return null;
    }
  }

  /// 打开 App 时调用：最近一个已收盘交易日若还没归档，就归档一次。
  ///
  /// 返回是否新写入了记录。所有失败路径都静默返回 false——
  /// 归档是背景动作，不该让用户看到任何错误。
  static Future<bool> ensureRecent() async {
    final date = await lastClosedDate();
    if (date == null) return false;
    if (await has(date)) return false;
    // 归档 15 个板块，与 market_mainline 工具的 top 上限一致。
    //
    // 为什么不是 8：只存前 8 名时，第 9-15 名的板块从来没被记录过，
    // 轮动分析就看不到「新方向从榜外进入」这件事。每天多存 7 行，体积仍是 KB 级。
    final r = await MainlineScanner.scan(topSectors: 15);
    return _append(_recordOf(date, r));
  }

  /// 把一次主线扫描的结果转成一行档案。只搬字段，不做任何再计算。
  static LifeRecord _recordOf(String date, MainlineResult r) {
    final m = r.market;
    final mktAmt = m['amount_yi'];
    final mktChg = m['change_pct'];
    return LifeRecord(
      date: date,
      marketAmountYi: mktAmt is num ? mktAmt.toDouble() : null,
      marketChangePct: mktChg is num ? mktChg.toDouble() : null,
      sectors: [
        for (final s in r.sectors)
          LifeSector(
            name: s.name,
            amountYi: s.amountYi,
            sharePct: s.amountSharePct,
            limitUp: s.limitUpCount,
            leader: s.leaderName,
            leaderChangePct: s.leaderChangePct,
            top50Hits: s.hits.length,
            matchMode: s.matchMode,
          ),
      ],
    );
  }

  /// 渲染成给模型读的中文块。没有历史就返回空串（缺失即沉默）。
  static String render(List<LifeRecord> records, {List<String>? watch}) {
    if (records.length < 2) return '';
    final b = StringBuffer();
    b.writeln('【主线生命线 · 最近 ${records.length} 个交易日】');
    final last = records.last;

    // 市场增量：直接给连续放大的天数
    final mktSeries = [
      for (final r in records)
        if (r.marketAmountYi != null) r.marketAmountYi!,
    ];
    if (mktSeries.length >= 2) {
      var streak = 0;
      for (var i = mktSeries.length - 1; i >= 1; i--) {
        if (mktSeries[i] > mktSeries[i - 1]) {
          streak++;
        } else {
          break;
        }
      }
      final cur = last.marketAmountYi;
      b.writeln(
        '市场成交额${cur == null ? '' : ' ${cur.toStringAsFixed(0)} 亿'}'
        '${streak > 0 ? ' · 已连续 $streak 个交易日放大' : ' · 未连续放大'}',
      );
    }

    // 板块：只列今天还在榜上的，往前追天数
    for (final s in last.sectors.take(6)) {
      final days = LifeStats.presenceDays(records, s.name);
      final expand = LifeStats.expandStreak(records, s.name);
      final lu = LifeStats.limitUpSeries(records, s.name);
      final leader = LifeStats.leaderSeries(records, s.name);
      final parts = <String>[];
      if (s.amountYi != null) parts.add('额 ${s.amountYi!.toStringAsFixed(0)} 亿');
      if (s.sharePct != null) parts.add('占比 ${s.sharePct!.toStringAsFixed(1)}%');
      if (lu != null && lu.length >= 2) parts.add('涨停 ${lu.join('→')}');
      if (leader != null && leader.length >= 2) {
        parts.add('中军 ${leader.map((v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)}%').join('→')}');
      }
      b.writeln(
        '  ${s.name} · 在榜第 $days 天'
        '${expand >= 2 ? ' · 连续 $expand 日放量' : ''}'
        '${parts.isEmpty ? '' : ' · ${parts.join(' · ')}'}',
      );
      if (lu != null && lu.length >= 2) {
        final trend = LifeStats.limitUpTrend(records, s.name);
        if (trend != '数据不足' && trend != '持平') b.writeln('    涨停家数 $trend');
      }
    }

    b.writeln('说明：这是逐日归档的事实序列，不是预测；只有归档过的日子才在里面。');
    return b.toString().trimRight();
  }
}
