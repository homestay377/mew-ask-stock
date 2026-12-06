/// 判断账本 —— 把每一次结论写成一条**可回验**的记录。
///
/// ## 为什么要有这个文件
///
/// 在此之前，App 每天都能给出一份「结构 + 量价 + 六层」的分析，但
/// **没有任何地方留下它说过什么**。于是第二天无法回答三个最要紧的问题：
///
///  - 昨天说的那个方向，成立了吗？
///  - 说的失效位，破没破？
///  - 最近 20 次，命中率是多少？
///
/// 没有这三个答案，所谓「复盘」只能靠记忆，而记忆只会记得对的那几次。
///
/// 这个文件只做一件事：**把判断落成一条带观察价、失效位、目标位、观察窗口的记录。**
/// 它不判断、不给分、不参与缠论计算；判定交给 `review_verify.dart` 逐条复算。
///
/// ## 三条纪律
///
///  - **只写不删**：按月分文件追加，一行一条；历史是资产。
///  - **幂等**：同标的、同周期、同观察日、同方向只留一条。
///  - **可复算**：记录里存观察价的原始值，不用百分比反推。
library;

import 'dart:convert';
import 'dart:io';

import '../core/paths.dart';

/// 判断方向。
enum ReviewDirection {
  /// 看多。
  bull('bull', '看多'),

  /// 看空。
  bear('bear', '看空'),

  /// 观望：只在给定区间内成立。
  neutral('neutral', '观望');

  const ReviewDirection(this.code, this.label);

  /// 落盘用的稳定标识。
  final String code;

  /// 展示用中文。
  final String label;

  /// 解析模型传来的方向，中英文都接受。
  ///
  /// 模型有时会把枚举值写成「看多」，与其报参数错误，不如就地认下来。
  static ReviewDirection parse(String raw) {
    final v = raw.trim().toLowerCase();
    for (final d in values) {
      if (d.code == v) return d;
    }
    if (v == '看多' || v == '多' || v == 'long') return ReviewDirection.bull;
    if (v == '看空' || v == '空' || v == 'short') return ReviewDirection.bear;
    return ReviewDirection.neutral;
  }
}

/// 一条判断记录。
///
/// 字段刻意保持「人也能读、机器也能算」：观察价是原值，失效位与目标位是绝对价，
/// 这样一个月后拿任意一段 K 线都能重新判一次，不需要任何中间状态。
class ReviewEntry {
  ReviewEntry({
    required this.symbol,
    required this.direction,
    required this.observDate,
    required this.observClose,
    required this.basis,
    this.name = '',
    this.period = 'day',
    this.support = const <double>[],
    this.resistance = const <double>[],
    this.invalidation,
    this.target,
    this.horizon = 5,
    this.createdAt = '',
  });

  /// 标的代码，与行情源口径一致。
  final String symbol;

  /// 标的名称，可空。
  final String name;

  /// K 线周期，默认日线。
  final String period;

  /// 判断方向。
  final ReviewDirection direction;

  /// 做出判断那根 K 线的日期（yyyy-MM-dd）。
  final String observDate;

  /// 做出判断时的收盘价（原值）。
  final double observClose;

  /// 依据摘要：为什么这么看。写给未来的自己看。
  final String basis;

  /// 支撑位，可多个。
  final List<double> support;

  /// 压力位，可多个。
  final List<double> resistance;

  /// 失效位：价格到这里，判断即作废。
  final double? invalidation;

  /// 目标位。
  final double? target;

  /// 观察窗口（同周期 K 线根数）。
  final int horizon;

  /// 写入时间（ISO8601）。
  final String createdAt;

  /// 稳定标识：同标的、同周期、同观察日、同方向视为同一条。
  String get id => '$symbol|$period|$observDate|${direction.code}';

  /// 落盘表示。
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'symbol': symbol,
    'name': name,
    'period': period,
    'direction': direction.code,
    'observDate': observDate,
    'observClose': observClose,
    'basis': basis,
    'support': support,
    'resistance': resistance,
    'invalidation': invalidation,
    'target': target,
    'horizon': horizon,
    'createdAt': createdAt,
  };

  /// 从落盘表示还原；缺关键字段的坏行返回 null，由调用方跳过。
  static ReviewEntry? fromJson(Map<String, dynamic> m) {
    final symbol = _str(m['symbol']);
    final observDate = _str(m['observDate']);
    final close = _d(m['observClose']);
    if (symbol.isEmpty || observDate.isEmpty || close <= 0) return null;
    return ReviewEntry(
      symbol: symbol,
      name: _str(m['name']),
      period: _str(m['period']).isEmpty ? 'day' : _str(m['period']),
      direction: ReviewDirection.parse(_str(m['direction'])),
      observDate: observDate,
      observClose: close,
      basis: _str(m['basis']),
      support: _doubles(m['support']),
      resistance: _doubles(m['resistance']),
      invalidation: _dOrNull(m['invalidation']),
      target: _dOrNull(m['target']),
      horizon: _i(m['horizon'], 5),
      createdAt: _str(m['createdAt']),
    );
  }

  /// 自检：几何关系不成立的记录不允许进账本。
  ///
  /// 最典型的坏数据是「看多但失效位在观察价上方」——那种记录无论后面怎么走都能自圆其说，
  /// 进了账本只会污染命中率。
  List<String> validate() {
    final errs = <String>[];
    if (observClose <= 0) errs.add('观察价必须大于 0');
    if (horizon < 1 || horizon > 60) errs.add('观察窗口应在 1–60 根之间');
    if (basis.trim().isEmpty) errs.add('必须写依据：这条记录的价值就在于日后能对照');
    final inv = invalidation;
    if (inv != null) {
      if (direction == ReviewDirection.bull && inv >= observClose) {
        errs.add('看多的失效位必须低于观察价（$observClose）');
      }
      if (direction == ReviewDirection.bear && inv <= observClose) {
        errs.add('看空的失效位必须高于观察价（$observClose）');
      }
    }
    final tg = target;
    if (tg != null) {
      if (direction == ReviewDirection.bull && tg <= observClose) {
        errs.add('看多的目标位应高于观察价（$observClose）');
      }
      if (direction == ReviewDirection.bear && tg >= observClose) {
        errs.add('看空的目标位应低于观察价（$observClose）');
      }
    }
    for (final s in support) {
      if (s <= 0) errs.add('支撑位必须大于 0');
    }
    for (final r in resistance) {
      if (r <= 0) errs.add('压力位必须大于 0');
    }
    return errs;
  }
}

/// 账本读写：按月一个 JSONL 文件，只追加。
///
/// 注入 [dir] 只为测试；App 内直接用 [instance]。
class ReviewJournal {
  ReviewJournal([this._dir]);

  /// App 内共享实例。
  static final ReviewJournal instance = ReviewJournal();

  final Directory? _dir;

  Directory get _root => _dir ?? Directory('${AppPaths.support.path}/stock/review');

  File _fileOf(String month) => File('${_root.path}/$month.jsonl');

  String _monthOf(String date) => date.length >= 7 ? date.substring(0, 7) : date;

  /// 全部记录，按观察日升序（同一天按写入顺序）。
  Future<List<ReviewEntry>> all() async {
    final out = <ReviewEntry>[];
    final root = _root;
    try {
      if (!await root.exists()) return out;
      final files = <File>[];
      await for (final e in root.list()) {
        if (e is File && e.path.endsWith('.jsonl')) files.add(e);
      }
      files.sort((a, b) => a.path.compareTo(b.path));
      for (final f in files) {
        out.addAll(await _readFile(f));
      }
    } on FileSystemException {
      return out;
    }
    // 稳定排序：日期相同保持写入顺序，避免统计口径随读取顺序漂移。
    final order = List<int>.generate(out.length, (i) => i);
    order.sort((a, b) {
      final c = out[a].observDate.compareTo(out[b].observDate);
      return c != 0 ? c : a.compareTo(b);
    });
    return <ReviewEntry>[for (final i in order) out[i]];
  }

  Future<List<ReviewEntry>> _readFile(File f) async {
    final out = <ReviewEntry>[];
    try {
      final lines = await f.readAsLines();
      for (final line in lines) {
        final t = line.trim();
        if (t.isEmpty) continue;
        try {
          final m = jsonDecode(t);
          if (m is Map<String, dynamic>) {
            final e = ReviewEntry.fromJson(m);
            if (e != null) out.add(e);
          }
        } on FormatException {
          // 单行坏掉不该让整本账打不开。
          continue;
        }
      }
    } on FileSystemException {
      return out;
    }
    return out;
  }

  /// 追加一条；同 [ReviewEntry.id] 已存在时返回 false（幂等）。
  ///
  /// 调用方应先跑 [ReviewEntry.validate]，这里不再重复报错原因。
  Future<bool> append(ReviewEntry e) async {
    final month = _monthOf(e.observDate);
    final existing = await _readFile(_fileOf(month));
    for (final old in existing) {
      if (old.id == e.id) return false;
    }
    try {
      await _root.create(recursive: true);
      await _fileOf(month).writeAsString('${jsonEncode(e.toJson())}\n', mode: FileMode.append, flush: true);
    } on FileSystemException {
      return false;
    }
    return true;
  }

  /// 最近 [limit] 条，可按标的过滤。新记录在尾部。
  Future<List<ReviewEntry>> recent({int limit = 20, String? symbol}) async {
    final all = await this.all();
    final key = (symbol ?? '').trim();
    final filtered = key.isEmpty
        ? all
        : <ReviewEntry>[
            for (final e in all)
              if (e.symbol == key) e,
          ];
    if (filtered.length <= limit) return filtered;
    return filtered.sublist(filtered.length - limit);
  }

  /// 仅测试使用。
  Future<void> clear() async {
    final root = _root;
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on FileSystemException {
      return;
    }
  }
}

String _str(Object? v) => v == null ? '' : v.toString();

double _d(Object? v) => _dOrNull(v) ?? 0;

double? _dOrNull(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim());
  return null;
}

int _i(Object? v, int def) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? def;
  return def;
}

List<double> _doubles(Object? v) {
  if (v is List) {
    final out = <double>[];
    for (final e in v) {
      final d = _dOrNull(e);
      if (d != null) out.add(d);
    }
    return out;
  }
  final d = _dOrNull(v);
  return d == null ? const <double>[] : <double>[d];
}
