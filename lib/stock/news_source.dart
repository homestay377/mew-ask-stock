/// 消息面数据源：7×24 快讯、公司公告、券商研报、盘口异动、龙虎榜席位。
///
/// ## 定位
/// 纯只读证据层。所有接口 best-effort：任何一个失败都只返回空列表 + error，
/// **绝不抛异常、不阻断其他模块、不否决买卖点**。取不到就如实沉默，不编造、不交叉反推。
///
/// ## 风控
/// 东财有风控，全部请求走 [_serial] 串行 + 至少 400ms 间隔，并用 [DataSourceHealth]
/// 做熔断：连续失败到阈值就短期跳过，避免越重试封得越狠。
library;

import 'dart:async';

import '../core/net.dart';
import '../core/util.dart';
import 'source_health.dart';

class NewsSource {
  NewsSource();

  static const _ua =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';

  static const _minGapMs = 400;
  static DateTime? _last;

  Future<T> _serial<T>(Future<T> Function() body) async {
    final now = DateTime.now();
    final last = _last;
    if (last != null) {
      final gap = now.difference(last).inMilliseconds;
      if (gap < _minGapMs) {
        await Future<void>.delayed(Duration(milliseconds: _minGapMs - gap));
      }
    }
    _last = DateTime.now();
    return body();
  }

  Future<String> _get(Uri url, {Map<String, String>? headers, Duration? timeout}) => Net.text(
        'GET',
        url,
        headers: {'User-Agent': _ua, ...?headers},
        timeout: timeout ?? const Duration(seconds: 12),
      );

  /// 统一执行 + 熔断 + 错误兜底。body 自己负责把「业务为空」转成 error。
  Future<({List<Map<String, dynamic>> items, String? error})> _run(
    String cap,
    Future<({List<Map<String, dynamic>> items, String? error})> Function() body,
  ) async {
    if (!DataSourceHealth.isAvailable('msg', cap)) {
      final cd = DataSourceHealth.cooldownRemaining('msg', cap);
      return (items: <Map<String, dynamic>>[], error: '熔断中（${cd}s），稍后重试');
    }
    try {
      return await _serial(() async {
        final r = await body();
        if (r.error == null) {
          DataSourceHealth.recordSuccess('msg', cap);
        } else {
          DataSourceHealth.recordFailure('msg', cap, r.error!);
        }
        return r;
      });
    } catch (e) {
      DataSourceHealth.recordFailure('msg', cap, e);
      return (items: <Map<String, dynamic>>[], error: '$e');
    }
  }

  // ---------------------------------------------------------------- 7×24 快讯
  /// 东财 7×24 快讯。返回标题、摘要、时间、关联股。
  Future<({List<Map<String, dynamic>> items, String? error})> fastNews({int limit = 10}) =>
      _run('fast_news', () async {
        final url = Uri.parse(
          'https://np-listapi.eastmoney.com/comm/web/getFastNewsList'
          '?client=web&biz=web_724&fastColumn=102&sortEnd=&pageSize=$limit&req_trace=1',
        );
        final j = tryJsonDecode(await _get(url));
        final data = (j is Map) ? asMapOrNull(asMap(j)['data']) : null;
        final list = data?['fastNewsList'] ?? data?['list'];
        if (list is! List || list.isEmpty) {
          return (items: <Map<String, dynamic>>[], error: '返回为空');
        }
        final out = <Map<String, dynamic>>[];
        for (final e in list.take(limit)) {
          if (e is! Map) continue;
          final m = asMap(e);
          final summary = asStr(m['summary']);
          final stocks = <String>[];
          final sl = m['stockList'];
          if (sl is List) {
            for (final s in sl) {
              final c = _stripStockCode(asStr(s));
              if (c.isNotEmpty) stocks.add(c);
            }
          }
          out.add({
            'title': asStr(m['title']),
            if (summary.isNotEmpty) 'summary': summary.length <= 200 ? summary : '${summary.substring(0, 200)}…',
            'time': asStr(m['showTime']),
            if (stocks.isNotEmpty) 'stocks': stocks,
          });
        }
        return (items: out, error: null);
      });

  // ---------------------------------------------------------------- 公司公告
  /// 个股公告（按股）。
  Future<({List<Map<String, dynamic>> items, String? error})> notices(String symbol, {int limit = 10}) =>
      _run('notices', () async {
        final six = _six(symbol);
        if (six.isEmpty) return (items: <Map<String, dynamic>>[], error: '代码无效');
        final url = Uri.parse(
          'https://np-anotice-stock.eastmoney.com/api/security/ann'
          '?sr=-1&page_size=$limit&page_index=1&ann_type=A&client_source=web&stock_list=$six',
        );
        final j = tryJsonDecode(await _get(url, headers: {'Referer': 'https://data.eastmoney.com/'}));
        final data = (j is Map) ? asMapOrNull(asMap(j)['data']) : null;
        final list = data?['list'];
        if (list is! List || list.isEmpty) return (items: <Map<String, dynamic>>[], error: '返回为空');
        final out = <Map<String, dynamic>>[];
        for (final e in list.take(limit)) {
          if (e is! Map) continue;
          final m = asMap(e);
          out.add({'title': asStr(m['title']), 'date': _dateOnly(asStr(m['notice_date']))});
        }
        return (items: out, error: null);
      });

  // ---------------------------------------------------------------- 券商研报
  /// 个股研报（按股）。返回标题、机构、研究员、评级、目标价、预测 EPS。
  Future<({List<Map<String, dynamic>> items, String? error})> reports(String symbol, {int limit = 8}) =>
      _run('reports', () async {
        final six = _six(symbol);
        if (six.isEmpty) return (items: <Map<String, dynamic>>[], error: '代码无效');
        final yr = DateTime.now().year;
        final url = Uri.parse(
          'https://reportapi.eastmoney.com/report/list'
          '?industryCode=*&pageSize=$limit&industry=*&rating=&ratingChange='
          '&beginTime=$yr-01-01&endTime=$yr-12-31&pageNo=1&fields=&qType=0&orgCode=&code=$six&rcode=&p=1&pageNum=1',
        );
        final j = tryJsonDecode(await _get(url, headers: {'Referer': 'https://data.eastmoney.com/report/'}));
        final dataField = (j is Map) ? asMap(j)['data'] : null;
        final list = dataField is List ? dataField : const [];
        if (list.isEmpty) return (items: <Map<String, dynamic>>[], error: '返回为空');
        final out = <Map<String, dynamic>>[];
        for (final e in list.take(limit)) {
          if (e is! Map) continue;
          final m = asMap(e);
          final rating = asStr(m['emRatingName']);
          final aim = asStr(m['indvAimPriceT']);
          final eps = asStr(m['predictThisYearEps']);
          out.add({
            'title': asStr(m['title']),
            'org': asStr(m['orgSName']),
            if (asStr(m['researcher']).isNotEmpty) 'researcher': asStr(m['researcher']),
            'date': _dateOnly(asStr(m['publishDate'])),
            if (rating.isNotEmpty) 'rating': rating,
            if (aim.isNotEmpty && aim != '-') 'target': aim,
            if (eps.isNotEmpty && eps != '-') 'eps_this_year': eps,
          });
        }
        return (items: out, error: null);
      });

  // ---------------------------------------------------------------- 盘口异动
  /// 全市场盘口异动。[symbol] 非空时只保留该股。
  Future<({List<Map<String, dynamic>> items, String? error})> changes({String? symbol, int limit = 10}) =>
      _run('changes', () async {
        final six = symbol == null ? null : _six(symbol);
        final url = Uri.parse(
          'https://push2ex.eastmoney.com/getAllStockChanges'
          '?type=8201,8202,8194,4,8207,8209,8211,8215,8204,8203,8193,8208,8212,8214'
          '&ut=7eea3edcaed734bea9cbfc24409ed989&pageindex=0&pagesize=100&dpt=wzchanges',
        );
        final j = tryJsonDecode(await _get(url, headers: {'Referer': 'https://quote.eastmoney.com/'}));
        final data = (j is Map) ? asMapOrNull(asMap(j)['data']) : null;
        final list = data?['allstock'];
        if (list is! List || list.isEmpty) return (items: <Map<String, dynamic>>[], error: '返回为空');
        final out = <Map<String, dynamic>>[];
        for (final e in list) {
          if (e is! Map) continue;
          final m = asMap(e);
          final code = asStr(m['c']);
          if (six != null && code != six) continue;
          out.add({
            'time': _hhmmss(m['tm']),
            'code': code,
            'name': asStr(m['n']),
            'type': _changeTypeOf(m['t']),
          });
          if (out.length >= limit) break;
        }
        if (out.isEmpty) {
          return (items: <Map<String, dynamic>>[], error: six != null ? '该股暂无盘口异动' : '返回为空');
        }
        return (items: out, error: null);
      });

  // ---------------------------------------------------------------- 龙虎榜席位
  /// 最近交易日龙虎榜买卖席位（游资/机构）。合并买入 TOP 与卖出 TOP。
  Future<({List<Map<String, dynamic>> items, String? error})> billboardSeats({int limit = 15}) =>
      _run('billboard_seats', () async {
        final out = <Map<String, dynamic>>[];
        var anyError = false;
        for (final side in ['BUY', 'SELL']) {
          final url = Uri.parse(
            'https://datacenter-web.eastmoney.com/api/data/v1/get'
            '?reportName=RPT_BILLBOARD_DAILYDETAILS$side&columns=ALL&source=WEB&client=WEB'
            '&pageNumber=1&pageSize=$limit&sortColumns=TRADE_DATE&sortTypes=-1',
          );
          try {
            final j = tryJsonDecode(await _get(url, headers: {'Referer': 'https://data.eastmoney.com/stock/lhb.html'}));
            final result = (j is Map) ? asMapOrNull(asMap(j)['result']) : null;
            final list = result?['data'];
            if (list is List) {
              for (final e in list) {
                if (e is! Map) continue;
                final m = asMap(e);
                out.add({
                  'code': asStr(m['SECURITY_CODE']),
                  'side': side == 'BUY' ? '买' : '卖',
                  'dept': asStr(m['OPERATEDEPT_NAME']),
                  if (_num(m['CHANGE_RATE']) != null) 'change_pct': _num(m['CHANGE_RATE']),
                  if (_num(m['BUY']) != null) 'buy_yi': _yi(m['BUY']),
                  if (_num(m['SELL']) != null) 'sell_yi': _yi(m['SELL']),
                  if (_num(m['NET']) != null) 'net_yi': _yi(m['NET']),
                  if (asStr(m['EXPLANATION']).isNotEmpty) 'reason': asStr(m['EXPLANATION']),
                });
              }
            }
          } catch (_) {
            anyError = true;
          }
          await _serial(() async => null);
        }
        if (out.isEmpty) return (items: <Map<String, dynamic>>[], error: anyError ? '接口失败' : '返回为空');
        return (items: out, error: null);
      });

  // ---------------------------------------------------------------- 工具
  static String _six(String s) {
    final t = s.trim().toLowerCase().replaceAll(RegExp(r'^(sh|sz|bj)'), '');
    final m = RegExp(r'\d{6}').firstMatch(t);
    return m?.group(0) ?? '';
  }

  static String _stripStockCode(String s) {
    final i = s.indexOf('.');
    return i >= 0 ? s.substring(i + 1) : s;
  }

  static String _dateOnly(String s) => s.length >= 10 ? s.substring(0, 10) : s;

  static String _hhmmss(Object? v) {
    if (v is int) {
      final s = v.toString().padLeft(6, '0');
      return '${s.substring(0, 2)}:${s.substring(2, 4)}:${s.substring(4, 6)}';
    }
    return asStr(v);
  }

  static double? _num(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v);
    return null;
  }

  static double? _yi(Object? v) {
    final n = _num(v);
    if (n == null) return null;
    return (n / 100000000 * 100).round() / 100;
  }

  static const _changeTypes = <int, String>{
    4: '封跌停板',
    8193: '封涨停板',
    8194: '打开涨停板',
    8201: '有大买盘',
    8202: '有大卖盘',
    8203: '大笔买入',
    8204: '大笔卖出',
    8207: '火箭发射',
    8208: '快速反弹',
    8209: '高台跳水',
    8211: '加速下跌',
    8212: '竞价上涨',
    8214: '竞价下跌',
    8215: '竞价平盘',
  };

  static String _changeTypeOf(Object? t) {
    final n = t is num ? t.toInt() : int.tryParse('$t');
    if (n == null) return '异动';
    return _changeTypes[n] ?? '异动($n)';
  }
}
