/// 公司概况 / 主营构成 / 所属行业与核心题材。
///
/// 数据源：东财 F10（emweb.securities.eastmoney.com），免登录。
///   · 公司概况 CompanySurvey
///   · 核心题材 / 所属板块 CoreConception
///   · 主营构成 BusinessAnalysis
///
/// 纯只读、best-effort：每个接口独立 try/catch，失败只返回 error，不阻断其他块。
/// 主营构成营收为报告期口径，单位统一为「亿」。
library;

import 'dart:async';

import '../core/net.dart';
import '../core/util.dart';
import 'source_health.dart';
import 'ttl_cache.dart';

/// 三块合并后的公司资料。
class CompanyProfileData {
  CompanyProfileData({
    this.overview,
    this.boards = const [],
    this.themes = const [],
    this.segments = const [],
    this.segmentDate,
    this.errors = const {},
  });

  final Map<String, dynamic>? overview;
  final List<Map<String, dynamic>> boards;
  final List<Map<String, dynamic>> themes;

  /// 每项形如 `{'type': '按产品', 'items': [...]}`。
  final List<Map<String, dynamic>> segments;
  final String? segmentDate;
  final Map<String, String> errors;

  bool get isEmpty => overview == null && boards.isEmpty && themes.isEmpty && segments.isEmpty;
}

class CompanyProfileSource {
  CompanyProfileSource();

  static const _ua =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';
  static const _ref = 'https://emweb.securities.eastmoney.com/';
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

  Future<String> _get(Uri url) =>
      Net.text('GET', url, headers: {'User-Agent': _ua, 'Referer': _ref}, timeout: const Duration(seconds: 12));

  Future<CompanyProfileData> full(String symbol) async {
    final key = 'cp|$symbol';
    final cached = TtlCache.get<CompanyProfileData>(key, const Duration(minutes: 30));
    if (cached != null) return cached;
    final errors = <String, String>{};
    final ov = await _overview(symbol);
    if (ov.error != null) errors['overview'] = ov.error!;
    final cc = await _concepts(symbol);
    if (cc.error != null) errors['concepts'] = cc.error!;
    final sg = await _segments(symbol);
    if (sg.error != null) errors['segments'] = sg.error!;
    final data = CompanyProfileData(
      overview: ov.data,
      boards: cc.boards,
      themes: cc.themes,
      segments: sg.groups,
      segmentDate: sg.date,
      errors: errors,
    );
    if (data.errors.length < 3) TtlCache.put(key, data);
    return data;
  }

  Future<({Map<String, dynamic>? data, String? error})> _overview(String symbol) async {
    final code = _emCode(symbol);
    if (code == null) return (data: null, error: '代码无效');
    if (!DataSourceHealth.isAvailable('f10', 'overview')) return (data: null, error: '熔断中');
    try {
      final res = await _serial(() async {
        final j = tryJsonDecode(
          await _get(Uri.parse('https://emweb.securities.eastmoney.com/PC_HSF10/CompanySurvey/PageAjax?code=$code')),
        );
        final raw = (j is Map) ? asMap(j)['jbzl'] : null;
        final m = raw is List && raw.isNotEmpty ? asMap(raw.first) : (raw is Map ? asMap(raw) : null);
        if (m == null) return (data: null, error: '返回为空');
        return (
          data: <String, dynamic>{
            'name': asStr(m['ORG_NAME']),
            'security_type': asStr(m['SECURITY_TYPE']),
            'industry_em': asStr(m['EM2016']),
            'industry_csrc': asStr(m['INDUSTRYCSRC1']),
            'chairman': asStr(m['CHAIRMAN']),
            'emp_num': m['EMP_NUM'],
            'reg_capital_wan': m['REG_CAPITAL'],
            'province': asStr(m['PROVINCE']),
            'address': asStr(m['ADDRESS']),
            'web': asStr(m['ORG_WEB']),
            'profile': asStr(m['ORG_PROFILE']),
            'business_scope': asStr(m['BUSINESS_SCOPE']),
          },
          error: null,
        );
      });
      if (res.error == null) {
        DataSourceHealth.recordSuccess('f10', 'overview');
      } else {
        DataSourceHealth.recordFailure('f10', 'overview', res.error!);
      }
      return res;
    } catch (e) {
      DataSourceHealth.recordFailure('f10', 'overview', e);
      return (data: null, error: '$e');
    }
  }

  Future<({List<Map<String, dynamic>> boards, List<Map<String, dynamic>> themes, String? error})> _concepts(
    String symbol,
  ) async {
    final code = _emCode(symbol);
    if (code == null) return (boards: <Map<String, dynamic>>[], themes: <Map<String, dynamic>>[], error: '代码无效');
    if (!DataSourceHealth.isAvailable('f10', 'concepts')) {
      return (boards: <Map<String, dynamic>>[], themes: <Map<String, dynamic>>[], error: '熔断中');
    }
    try {
      final res = await _serial(() async {
        final j = tryJsonDecode(
          await _get(Uri.parse('https://emweb.securities.eastmoney.com/PC_HSF10/CoreConception/PageAjax?code=$code')),
        );
        final boards = <Map<String, dynamic>>[];
        final themes = <Map<String, dynamic>>[];
        if (j is Map) {
          final ss = asMap(j)['ssbk'];
          if (ss is List) {
            for (final e in ss) {
              if (e is! Map) continue;
              final m = asMap(e);
              boards.add({'name': asStr(m['BOARD_NAME']), 'rank': m['BOARD_RANK']});
            }
          }
          final hx = asMap(j)['hxtc'];
          if (hx is List) {
            for (final e in hx) {
              if (e is! Map) continue;
              final m = asMap(e);
              final content = asStr(m['MAINPOINT_CONTENT']);
              themes.add({
                'keyword': asStr(m['KEYWORD']),
                'content': content.length <= 120 ? content : '${content.substring(0, 120)}…',
              });
            }
          }
        }
        if (boards.isEmpty && themes.isEmpty) {
          return (boards: <Map<String, dynamic>>[], themes: <Map<String, dynamic>>[], error: '返回为空');
        }
        return (boards: boards, themes: themes, error: null);
      });
      if (res.error == null) {
        DataSourceHealth.recordSuccess('f10', 'concepts');
      } else {
        DataSourceHealth.recordFailure('f10', 'concepts', res.error!);
      }
      return res;
    } catch (e) {
      DataSourceHealth.recordFailure('f10', 'concepts', e);
      return (boards: <Map<String, dynamic>>[], themes: <Map<String, dynamic>>[], error: '$e');
    }
  }

  Future<({List<Map<String, dynamic>> groups, String? date, String? error})> _segments(String symbol) async {
    final code = _emCode(symbol);
    if (code == null) return (groups: <Map<String, dynamic>>[], date: null, error: '代码无效');
    if (!DataSourceHealth.isAvailable('f10', 'segments')) {
      return (groups: <Map<String, dynamic>>[], date: null, error: '熔断中');
    }
    try {
      final res = await _serial(() async {
        final j = tryJsonDecode(
          await _get(Uri.parse('https://emweb.securities.eastmoney.com/PC_HSF10/BusinessAnalysis/PageAjax?code=$code')),
        );
        final raw = (j is Map) ? asMap(j)['zygcfx'] : null;
        if (raw is! List || raw.isEmpty) return (groups: <Map<String, dynamic>>[], date: null, error: '返回为空');
        final dates = <String>{};
        for (final e in raw) {
          if (e is Map) {
            final d = asStr(asMap(e)['REPORT_DATE']);
            if (d.isNotEmpty) dates.add(d);
          }
        }
        if (dates.isEmpty) return (groups: <Map<String, dynamic>>[], date: null, error: '返回为空');
        final latest = (dates.toList()..sort()).last;
        final byType = <String, List<Map<String, dynamic>>>{};
        for (final e in raw) {
          if (e is! Map) continue;
          final m = asMap(e);
          if (asStr(m['REPORT_DATE']) != latest) continue;
          final t = asStr(m['MAINOP_TYPE']);
          final inc = m['MAIN_BUSINESS_INCOME'];
          final ratio = m['MBI_RATIO'];
          final gm = m['GROSS_RPOFIT_RATIO'];
          byType.putIfAbsent(t, () => <Map<String, dynamic>>[]).add({
            'name': asStr(m['ITEM_NAME']),
            'rank': m['RANK'],
            'income_yi': inc is num ? ((inc / 1e8) * 100).round() / 100 : null,
            'ratio_pct': ratio is num ? ((ratio * 100) * 10).round() / 10 : null,
            'gross_margin_pct': gm is num ? ((gm * 100) * 10).round() / 10 : null,
          });
        }
        final groups = <Map<String, dynamic>>[];
        for (final ent in byType.entries) {
          final label = ent.key == '1'
              ? '按行业'
              : ent.key == '2'
              ? '按产品'
              : '按地区';
          final items = ent.value..sort((a, b) => ((a['rank'] as num?) ?? 99).compareTo((b['rank'] as num?) ?? 99));
          groups.add({'type': label, 'items': items});
        }
        groups.sort((a, b) {
          int p(Map<String, dynamic> m) => m['type'] == '按产品' ? 0 : (m['type'] == '按行业' ? 1 : 2);
          return p(a).compareTo(p(b));
        });
        return (groups: groups, date: _dateOnly(latest), error: null);
      });
      if (res.error == null) {
        DataSourceHealth.recordSuccess('f10', 'segments');
      } else {
        DataSourceHealth.recordFailure('f10', 'segments', res.error!);
      }
      return res;
    } catch (e) {
      DataSourceHealth.recordFailure('f10', 'segments', e);
      return (groups: <Map<String, dynamic>>[], date: null, error: '$e');
    }
  }

  static String? _emCode(String symbol) {
    final t = symbol.trim().toUpperCase().replaceAll(RegExp(r'^(SH|SZ|BJ)'), '');
    final m = RegExp(r'\d{6}').firstMatch(t);
    if (m == null) return null;
    final six = m.group(0)!;
    String mk;
    if (six.startsWith('6')) {
      mk = 'SH';
    } else if (six.startsWith('8') || six.startsWith('4') || six.startsWith('920') || six.startsWith('92')) {
      mk = 'BJ';
    } else {
      mk = 'SZ';
    }
    return '$mk$six';
  }

  static String _dateOnly(String s) => s.length >= 10 ? s.substring(0, 10) : s;
}

/// 渲染成给模型读的中文块。空资料返回空串，调用方据此回退。
String renderCompanyProfile(CompanyProfileData d) {
  final b = StringBuffer();
  final ov = d.overview;
  if (ov != null) {
    b.writeln('【公司概况】');
    final name = asStr(ov['name']);
    final type = asStr(ov['security_type']);
    if (name.isNotEmpty) b.writeln('$name${type.isNotEmpty ? ' · $type' : ''}');
    final inds = <String>[];
    final ind = asStr(ov['industry_em']);
    if (ind.isNotEmpty) inds.add('东财行业 $ind');
    final csrc = asStr(ov['industry_csrc']);
    if (csrc.isNotEmpty) inds.add('证监会 $csrc');
    if (inds.isNotEmpty) b.writeln(inds.join(' · '));
    final meta = <String>[];
    final chair = asStr(ov['chairman']);
    if (chair.isNotEmpty) meta.add('董事长 $chair');
    final emp = ov['emp_num'];
    if (emp != null) meta.add('员工 $emp');
    final rc = ov['reg_capital_wan'];
    if (rc is num) meta.add('注册资本 ${(rc / 10000).toStringAsFixed(2)}亿');
    final prov = asStr(ov['province']);
    if (prov.isNotEmpty) meta.add(prov);
    if (meta.isNotEmpty) b.writeln(meta.join(' · '));
    final web = asStr(ov['web']);
    if (web.isNotEmpty) b.writeln('官网 $web');
    final profile = asStr(ov['profile']);
    if (profile.isNotEmpty) {
      b.writeln('简介：${profile.length <= 160 ? profile : '${profile.substring(0, 160)}…'}');
    }
  }
  if (d.segments.isNotEmpty) {
    b.writeln('主营构成（${d.segmentDate ?? ''}）：');
    for (final g in d.segments) {
      final type = asStr(g['type']);
      final items = g['items'];
      if (items is! List) continue;
      final segs = <String>[];
      for (final it in items.take(3)) {
        if (it is! Map) continue;
        final name = asStr(it['name']);
        final income = it['income_yi'];
        final ratio = it['ratio_pct'];
        final gm = it['gross_margin_pct'];
        var s = '$name ${income ?? '—'}亿';
        if (ratio != null) s += '($ratio%)';
        if (gm != null) s += ' 毛利$gm%';
        segs.add(s);
      }
      if (segs.isNotEmpty) b.writeln('  $type：${segs.join(' / ')}');
    }
  }
  if (d.boards.isNotEmpty) {
    final shown = d.boards.take(12).map((e) => '${asStr(e['name'])}#${e['rank'] ?? '—'}').join(' · ');
    b.writeln('所属行业/概念：$shown');
  }
  if (d.themes.isNotEmpty) {
    final kws = d.themes.map((e) => asStr(e['keyword'])).where((s) => s.isNotEmpty).join(' · ');
    if (kws.isNotEmpty) b.writeln('核心题材：$kws');
  }
  return b.toString().trimRight();
}
