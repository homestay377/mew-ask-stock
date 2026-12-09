/// 公式选股面板：全市场两阶段漏斗的前端。
///
/// ## 交互设计的三条取舍
///
///  1. **先给结果，再给条件。** 打开面板立刻用默认条件扫一遍并显示结果，
///     而不是让用户先填一堆筛选条件再点「开始」。用户想的是「今天有什么
///     值得看的」，不是「我要配置一个筛选器」。
///  2. **漏斗必须可见。** 顶部常驻一行「6186 → 1079 → 50」，
///     点开能看到每一级淘汰了多少。筛选不透明等于黑箱，
///     用户没法判断「是不是漏掉了我的票」。
///  3. **公式错误必须原文显示。** 用户写错公式时，把 `line 3 [MA5:MA(C,5]`
///     这种原始报错直接摆出来，不要翻译成「公式有误，请检查」。
///     前者能定位，后者只能猜。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../stock/formula_library.dart';
import '../../stock/market_funnel.dart';
import '../../stock/stock_source.dart';

/// 公式选股面板。
class FormulaScreenerPanel extends StatefulWidget {
  const FormulaScreenerPanel({super.key, required this.onPick, this.onClose});

  /// 点某只股票时回调（通常是打开 K 线面板看它）。
  final void Function(String code, String name) onPick;

  final VoidCallback? onClose;

  @override
  State<FormulaScreenerPanel> createState() => _FormulaScreenerPanelState();
}

class _FormulaScreenerPanelState extends State<FormulaScreenerPanel> {
  /// 当前公式。
  String _formula = FormulaLibrary.presets.first.formula;
  String _formulaName = FormulaLibrary.presets.first.name;

  /// 公式输入框控制器。
  late final TextEditingController _input = TextEditingController(
    text: _formula,
  );

  /// 粗筛条件。
  double? _minChange;
  double? _maxChange;
  double? _minAmount;
  bool _excludeSt = true;
  bool _excludeGem = false;
  bool _excludeStar = false;

  /// 运行状态。
  bool _running = false;
  String? _error;

  /// 阶段一结果。
  ScreenResult? _screen;

  /// 阶段二结果。
  List<DeepRow> _deep = const [];

  /// 展开漏斗明细。
  bool _showFunnel = false;

  /// 展开公式库。
  bool _showLibrary = false;

  @override
  void initState() {
    super.initState();
    // ★ 打开就扫一遍，不让用户面对一个空列表。
    //
    // 交互上想的是「今天有什么值得看的」，不是「我要配置一个筛选器」。
    // 让他先填条件再点运行，等于把配置负担甩给用户。
    //
    // 用 addPostFrameCallback 而不是直接在 initState 里调：
    // 扫描会 setState，首帧还没画完就 setState 会报错。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (shouldAutoScan(
        hasResult: _screen != null,
        running: _running,
        hadError: _error != null,
      )) {
        _run();
      }
    });
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  ScreenFilter get _filter => ScreenFilter(
    minChangePct: _minChange,
    maxChangePct: _maxChange,
    minAmountYi: _minAmount,
    excludeSt: _excludeSt,
    excludeGem: _excludeGem,
    excludeStar: _excludeStar,
  );

  /// 跑一次完整的两阶段扫描。
  Future<void> _run({bool forceRefresh = false}) async {
    if (_running) return;
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final screen = await MarketFunnel.screen(
        filter: _filter,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() => _screen = screen);

      // 阶段二：只对粗筛结果的前 N 只跑公式
      final deep = await DeepScanner.scan(
        rows: screen.rows,
        formula: _formula,
        loader: (code) async {
          try {
            // 与工具层同一口径：选股只要 250 根
            final s = await sharedStockSource.kline(
              code,
              period: 'day',
              count: DeepScanner.screenBarCount,
            );
            return s.bars;
          } catch (_) {
            return null;
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _deep = deep;
        _running = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.surface,
      child: Column(
        children: [
          _header(scheme),
          if (_showFunnel && _screen != null) _funnelBar(scheme),
          if (_showLibrary) _libraryList(scheme),
          const Divider(height: 1),
          Expanded(child: _body(scheme)),
        ],
      ),
    );
  }

  Widget _header(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.filter_alt_outlined, size: 18, color: scheme.primary),
              const SizedBox(width: 6),
              const Text('公式选股', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(width: 6),
              // 当前用的哪条公式：用户从公式库点了一条之后，输入框里是长串
              // 原文，光看输入框不知道选的是哪条。
              Flexible(
                child: Text(
                  _formulaName,
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              if (_screen != null)
                GestureDetector(
                  onTap: () => setState(() => _showFunnel = !_showFunnel),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '${_screen!.totalScanned} → ${_screen!.rows.length}'
                      '${_deep.isNotEmpty ? ' → ${_deep.length}' : ''}',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                ),
              const Spacer(),
              if (_running)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                IconButton(
                  icon: const Icon(Icons.refresh, size: 20),
                  tooltip: '重新扫描',
                  onPressed: () => _run(forceRefresh: true),
                ),
              if (widget.onClose != null)
                IconButton(
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: widget.onClose,
                ),
            ],
          ),
          const SizedBox(height: 6),
          // 公式输入 + 公式库入口
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                  maxLines: 2,
                  minLines: 1,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '通达信公式，如 MA5:MA(C,5);XG:C>MA5;',
                    border: const OutlineInputBorder(),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.library_books_outlined, size: 18),
                      tooltip: '公式库',
                      onPressed: () =>
                          setState(() => _showLibrary = !_showLibrary),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              FilledButton(
                onPressed: _running
                    ? null
                    : () {
                        setState(() {
                          _formula = _input.text;
                          _formulaName = '自定义';
                        });
                        _run();
                      },
                child: const Text('运行', style: TextStyle(fontSize: 13)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // 粗筛条件（一行放得下，手机小屏也够）
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _numChip(
                '涨幅≥',
                _minChange,
                (v) => setState(() => _minChange = v),
              ),
              _numChip(
                '涨幅≤',
                _maxChange,
                (v) => setState(() => _maxChange = v),
              ),
              _numChip(
                '成交额≥(亿)',
                _minAmount,
                (v) => setState(() => _minAmount = v),
              ),
              FilterChip(
                label: const Text('排除ST', style: TextStyle(fontSize: 11)),
                selected: _excludeSt,
                onSelected: (v) => setState(() => _excludeSt = v),
                visualDensity: VisualDensity.compact,
              ),
              FilterChip(
                label: const Text('排除创业', style: TextStyle(fontSize: 11)),
                selected: _excludeGem,
                onSelected: (v) => setState(() => _excludeGem = v),
                visualDensity: VisualDensity.compact,
              ),
              FilterChip(
                label: const Text('排除科创', style: TextStyle(fontSize: 11)),
                selected: _excludeStar,
                onSelected: (v) => setState(() => _excludeStar = v),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 一个小数字输入芯片。
  Widget _numChip(
    String label,
    double? value,
    void Function(double?) onChange,
  ) {
    return ActionChip(
      label: Text(
        value == null
            ? label
            : '$label${value.toStringAsFixed(value % 1 == 0 ? 0 : 1)}',
        style: const TextStyle(fontSize: 11),
      ),
      visualDensity: VisualDensity.compact,
      onPressed: () async {
        final ctl = TextEditingController(text: value?.toString() ?? '');
        final v = await showDialog<double?>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(label, style: const TextStyle(fontSize: 15)),
            content: TextField(
              controller: ctl,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              autofocus: true,
              decoration: const InputDecoration(hintText: '留空表示不限'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, -999999.0),
                child: const Text('清除'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.pop(ctx, double.tryParse(ctl.text.trim()) ?? 0),
                child: const Text('确定'),
              ),
            ],
          ),
        );
        if (v == null) return;
        onChange(v == -999999.0 ? null : v);
      },
    );
  }

  Widget _funnelBar(ColorScheme scheme) {
    final s = _screen!;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      child: Wrap(
        spacing: 8,
        runSpacing: 2,
        children: [
          for (final f in s.funnel)
            Text(
              '${f.label} ${f.count}${f.dropped != null ? '（−${f.dropped}）' : ''}',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          if (s.errors.isNotEmpty)
            Text(
              '${s.errors.length} 批失败',
              style: TextStyle(fontSize: 11, color: scheme.error),
            ),
        ],
      ),
    );
  }

  Widget _libraryList(ColorScheme scheme) {
    return Container(
      constraints: const BoxConstraints(maxHeight: 200),
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.3),
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final p in FormulaLibrary.presets)
            ListTile(
              dense: true,
              title: Text(p.name, style: const TextStyle(fontSize: 13)),
              subtitle: Text(
                p.tags.join(' · '),
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
              onTap: () {
                setState(() {
                  _formula = p.formula;
                  _formulaName = p.name;
                  _input.text = p.formula;
                  _showLibrary = false;
                });
                _run();
              },
            ),
        ],
      ),
    );
  }

  Widget _body(ColorScheme scheme) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: scheme.error, size: 32),
              const SizedBox(height: 8),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () => _run(forceRefresh: true),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (_running && _deep.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('正在扫描全市场…', style: TextStyle(fontSize: 12)),
            SizedBox(height: 4),
            Text(
              '第一次约 15 秒，之后会走缓存',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ],
        ),
      );
    }
    if (_deep.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_off, size: 32, color: scheme.onSurfaceVariant),
              const SizedBox(height: 8),
              Text(
                _screen == null ? '点右上角刷新开始扫描' : '当前条件下没有命中的股票',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              if (_screen != null && _screen!.rows.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '粗筛有 ${_screen!.rows.length} 只，但公式没有命中',
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return _resultList(scheme);
  }

  Widget _resultList(ColorScheme scheme) {
    // 命中的排前面，其次是公式报错的，最后是没命中的
    final sorted = [..._deep]
      ..sort((a, b) {
        final sa = a.error != null ? 2 : (a.signals.isNotEmpty ? 0 : 1);
        final sb = b.error != null ? 2 : (b.signals.isNotEmpty ? 0 : 1);
        if (sa != sb) return sa.compareTo(sb);
        return b.row.changePct.compareTo(a.row.changePct);
      });

    return ListView.separated(
      itemCount: sorted.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (ctx, i) {
        final d = sorted[i];
        final hit = d.error == null && d.signals.isNotEmpty;
        return ListTile(
          dense: true,
          onTap: () => widget.onPick(d.row.code, d.row.name),
          leading: Container(
            width: 3,
            height: 32,
            decoration: BoxDecoration(
              color: hit ? scheme.primary : scheme.outlineVariant,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          title: Row(
            children: [
              Text(
                d.row.name,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                d.row.code,
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
              if (hit) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Text(
                    '命中',
                    style: TextStyle(
                      fontSize: 10,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                ),
              ],
            ],
          ),
          subtitle: d.error != null
              ? Text(
                  d.error!,
                  style: TextStyle(fontSize: 11, color: scheme.error),
                )
              : Text(
                  _metricLine(d),
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: Text(
            '${d.row.changePct >= 0 ? '+' : ''}${d.row.changePct.toStringAsFixed(2)}%',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: d.row.changePct >= 0
                  ? const Color(0xFFD9534F)
                  : const Color(0xFF2E9E5B),
            ),
          ),
        );
      },
    );
  }

  /// 指标摘要行：只显示前 3 个非布尔变量。
  String _metricLine(DeepRow d) {
    final parts = <String>[];
    for (final e in d.metrics.entries) {
      if (e.value == null) continue;
      final v = e.value!;
      // 布尔信号（0/1）不放进指标行，已经在「命中」标签里体现了
      if (v == 0 || v == 1) continue;
      parts.add('${e.key}=${v.toStringAsFixed(2)}');
      if (parts.length >= 3) break;
    }
    if (parts.isEmpty) {
      return d.signals.isNotEmpty ? '命中：${d.signals.join("、")}' : '无指标输出';
    }
    return parts.join('  ');
  }
}

