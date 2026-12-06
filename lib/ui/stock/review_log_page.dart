/// 复盘记录：只读账本。
///
/// ## 为什么要有这个页面
///
/// `review_write` 把判断写进账本后，此前只能靠模型在对话里调 `review_check` 才看得见，
/// 用户自己翻不到——等于记了账却不给账本。这页只做一件事：把账本摊开，让人拿 K 线自己核。
///
/// ## 纪律
///  - 不编辑、不删除。改记录等于改历史，那是自欺，比不准更糟。
///  - 不画图、不做趋势。图已经有了，这里只给「哪天说了什么、后来怎样了」。
///  - 命中率的分母只含成立 + 失效，待验与到期未达不进分母，和 `review_check` 口径一致。
library;

import 'package:flutter/material.dart';

import '../../stock/chanlun.dart';
import '../../stock/review_journal.dart';
import '../../stock/review_verify.dart';
import '../../stock/stock_source.dart';

/// 复盘记录页。
class ReviewLogPage extends StatefulWidget {
  const ReviewLogPage({super.key, this.symbol, this.title = '复盘记录'});

  /// 只看某只标的；为 null 时看全部。
  final String? symbol;

  final String title;

  @override
  State<ReviewLogPage> createState() => _ReviewLogPageState();
}

class _ReviewLogPageState extends State<ReviewLogPage> {
  /// 一次最多读多少条：账本按月归档，读太多会把页面拖死。
  static const _limit = 100;

  /// 回验要 K 线，按「标的|周期」复用，避免同一只票反复请求。
  final Map<String, List<Bar>> _bars = <String, List<Bar>>{};

  bool _loading = true;
  String? _error;
  List<VerifyResult> _results = const <VerifyResult>[];
  ReviewStats _stats = ReviewStats.of(const <VerifyResult>[]);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          IconButton(onPressed: _loading ? null : _load, tooltip: '重新回验', icon: const Icon(Icons.refresh_rounded)),
        ],
      ),
      body: _body(scheme),
    );
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await ReviewJournal.instance.recent(limit: _limit, symbol: widget.symbol);
      _bars.clear();
      final results = <VerifyResult>[];
      for (final e in entries) {
        final key = '${e.symbol}|${e.period}';
        var list = _bars[key];
        if (list == null) {
          list = await _barsOf(e.symbol, e.period);
          _bars[key] = list;
        }
        if (list.isEmpty) {
          // 源挂了只影响这一条，不该让整页打不开。
          results.add(
            VerifyResult(entry: e, outcome: ReviewOutcome.pending, mfe: 0, mae: 0, barsSeen: 0, note: '取不到 K 线，本条待验'),
          );
          continue;
        }
        results.add(verifyEntry(e, list));
      }
      if (!mounted) return;
      setState(() {
        _results = results;
        _stats = ReviewStats.of(results);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '读取账本失败：$e';
        _loading = false;
      });
    }
  }

  Future<List<Bar>> _barsOf(String symbol, String period) async {
    try {
      final s = await sharedStockSource.klineCached(symbol, period: period, count: 250);
      return s.bars;
    } catch (_) {
      return const <Bar>[];
    }
  }

  Widget _body(ColorScheme scheme) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final err = _error;
    if (err != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(err, style: TextStyle(fontSize: 13, color: scheme.error)),
        ),
      );
    }
    if (_results.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '账本还是空的。让 AI 分析一次、把结论记下来，这里才会有东西可核。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
      itemCount: _results.length + 1,
      itemBuilder: (ctx, i) {
        if (i == 0) return _summary(scheme);
        return _card(_results[i - 1], scheme);
      },
    );
  }

  Widget _summary(ColorScheme scheme) {
    final s = _stats;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '共 ${s.total} 条 · 成立 ${s.hits} / 失效 ${s.misses} / 到期未达 ${s.expired} / 待验 ${s.pending}',
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            s.decided == 0
                ? '还没有可判输赢的记录——分母只算成立 + 失效。'
                : '命中率 ${s.hitRate.toStringAsFixed(1)}%，分母 ${s.decided} 条（成立 + 失效，不含待验与到期未达）',
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _card(VerifyResult r, ColorScheme scheme) {
    final e = r.entry;
    final tint = _tint(r.outcome, scheme);
    final inv = e.invalidation;
    final tgt = e.target;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${e.observDate}  ${e.symbol}${e.name.isEmpty ? '' : ' ${e.name}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(color: tint.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(5)),
                child: Text(r.outcome.label, style: TextStyle(fontSize: 10.5, color: tint)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${e.direction.label} · ${e.period} · 观察价 ${e.observClose.toStringAsFixed(2)} · 窗口 ${e.horizon} 根',
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
          if (inv != null || tgt != null)
            Text(
              '失效 ${inv == null ? '—' : inv.toStringAsFixed(2)} · 目标 ${tgt == null ? '—' : tgt.toStringAsFixed(2)}',
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          Text(
            '已看 ${r.barsSeen} 根 · MFE ${r.mfe.toStringAsFixed(2)}% · MAE ${r.mae.toStringAsFixed(2)}%',
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
          if (e.basis.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              e.basis,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: scheme.onSurface.withValues(alpha: 0.8)),
            ),
          ],
          if (r.note.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(r.note, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
          ],
        ],
      ),
    );
  }

  /// 结论配色：成立用主色、失效用错误色、到期未达用中性、待验用弱化。
  Color _tint(ReviewOutcome o, ColorScheme scheme) {
    switch (o) {
      case ReviewOutcome.hit:
        return scheme.primary;
      case ReviewOutcome.miss:
        return scheme.error;
      case ReviewOutcome.expired:
        return scheme.tertiary;
      case ReviewOutcome.pending:
        return scheme.onSurfaceVariant;
    }
  }
}
