/// 预警管理抽屉：规则的增删与状态展示。
///
/// ## 为什么这个界面必须存在
///
/// 预警的价值在于「不用盯着」。但在此之前，加规则必须跟 AI 说一句话
/// （`alert_manage` 工具）。用户想知道「我设了哪些预警」也要问一次。
/// 一个「替你盯着」的功能，自己却需要你盯着去配置，逻辑上是拧的。
///
/// ## 三条交互纪律
///
///  1. **规则没有「停用」开关**。存在即评估，删除就是停用。
///     加一个启停开关就会出现「看得见却永远不响」的规则——
///     用户以为在监控，其实没有。这条在 `stock_alert.dart` 里就定下了，
///     界面必须保持一致。
///  2. **成本类规则要显示实际用的成本**。规则里 threshold 是 0
///     （自动取台账成本），界面不能显示「跌破 0 元」。
///  3. **每交易日只响一次，要说出来**。用户看到「今天已经响过」时
///     不该以为功能坏了。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../stock/stock_alert.dart';
import '../../stock/stock_ledger.dart';

/// 预警管理抽屉。
class AlertDrawer extends StatefulWidget {
  const AlertDrawer({super.key, required this.onClose});

  final VoidCallback onClose;

  @override
  State<AlertDrawer> createState() => _AlertDrawerState();
}

class _AlertDrawerState extends State<AlertDrawer> {
  AlertEngine get _engine => AlertEngine.instance;

  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await _engine.load();
    await StockLedger.instance.load();
    if (!mounted) return;
    setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.surface,
      child: Column(
        children: [
          _header(scheme),
          const Divider(height: 1),
          Expanded(child: _body(scheme)),
        ],
      ),
    );
  }

  Widget _header(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Row(
        children: [
          Icon(
            Icons.notifications_active_outlined,
            size: 18,
            color: scheme.primary,
          ),
          const SizedBox(width: 6),
          const Text('价格预警', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(width: 8),
          Text(
            '${_engine.rules.length} 条',
            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
          ),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.add, size: 20),
            tooltip: '添加预警',
            onPressed: _addRule,
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 20),
            onPressed: widget.onClose,
          ),
        ],
      ),
    );
  }

  Widget _body(ColorScheme scheme) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_engine.rules.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.notifications_none,
                size: 32,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 8),
              Text(
                '还没有预警规则',
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 4),
              Text(
                '点右上角 + 添加，或在对话里说「给茅台加个跌破 68.2 的预警」',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    final grouped = _engine.byCode;
    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Text(
            '每交易日每条规则只提醒一次；触发过就不再重复。',
            style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
          ),
        ),
        for (final e in grouped.entries) _codeGroup(scheme, e.key, e.value),
      ],
    );
  }

  Widget _codeGroup(ColorScheme scheme, String code, List<AlertRule> rules) {
    return ExpansionTile(
      dense: true,
      initiallyExpanded: true,
      title: Row(
        children: [
          Text(
            rules.first.name,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          ),
          const SizedBox(width: 6),
          Text(
            code,
            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text(
              '${rules.length}',
              style: TextStyle(fontSize: 10, color: scheme.onPrimaryContainer),
            ),
          ),
        ],
      ),
      children: [for (final r in rules) _ruleTile(scheme, r)],
    );
  }

  Widget _ruleTile(ColorScheme scheme, AlertRule r) {
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.only(left: 32, right: 8),
      title: Text(_describeRule(r), style: const TextStyle(fontSize: 12)),
      subtitle: Text(
        r.kind.label,
        style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
      ),
      trailing: IconButton(
        icon: Icon(Icons.delete_outline, size: 18, color: scheme.error),
        tooltip: '删除（这就是停用）',
        onPressed: () async {
          await _engine.remove(r.id);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  /// 规则的展示文案。
  ///
  /// ★ 成本类规则要显示**实际取的成本价**，不能显示 threshold（那是 0）。
  String _describeRule(AlertRule r) {
    if (r.kind.needsCost) {
      final p = StockLedger.instance.positions
          .where((x) => x.code == r.code)
          .firstOrNull;
      final cost = p?.cost;
      if (cost == null) {
        return '${r.kind.label}（台账里没有成本，不会触发）';
      }
      return '${r.kind.label} ${cost.toStringAsFixed(2)}';
    }
    return r.describe();
  }

  /// 添加规则。分两步：选类型 → 填阈值。
  Future<void> _addRule() async {
    final codeCtl = TextEditingController();
    final thCtl = TextEditingController();
    var kind = AlertKind.priceBelow;

    final result =
        await showDialog<({String code, AlertKind kind, double threshold})>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setLocal) => AlertDialog(
              title: const Text('添加预警', style: TextStyle(fontSize: 15)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: codeCtl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '6 位代码',
                      hintText: '600519',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<AlertKind>(
                    initialValue: kind,
                    isDense: true,
                    decoration: const InputDecoration(
                      labelText: '条件',
                      isDense: true,
                    ),
                    items: [
                      for (final k in AlertKind.values)
                        DropdownMenuItem(
                          value: k,
                          child: Text(
                            k.label,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                    ],
                    onChanged: (v) => setLocal(() => kind = v ?? kind),
                  ),
                  if (!kind.needsCost) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: thCtl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: kind.needsPrevClose ? '阈值（%）' : '阈值（元）',
                        isDense: true,
                      ),
                    ),
                  ] else
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        '成本类条件自动取台账里的成本价，不需要填阈值。',
                        style: TextStyle(
                          fontSize: 10,
                          color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final code = codeCtl.text.trim();
                    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
                      _toast('代码必须是 6 位数字', bad: true);
                      return;
                    }
                    final th = kind.needsCost
                        ? 0.0
                        : (double.tryParse(thCtl.text.trim()) ?? 0);
                    if (!kind.needsCost && th <= 0) {
                      _toast('阈值必须大于 0', bad: true);
                      return;
                    }
                    Navigator.pop(ctx, (code: code, kind: kind, threshold: th));
                  },
                  child: const Text('添加'),
                ),
              ],
            ),
          ),
        );
    if (result == null || !mounted) return;

    // 成本类必须有持仓，否则永远评估不了
    if (result.kind.needsCost) {
      final has = StockLedger.instance.positions.any(
        (p) => p.code == result.code,
      );
      if (!has) {
        _toast('台账里没有 ${result.code}，成本类预警无法评估', bad: true);
        return;
      }
    }

    final rule = AlertRule(
      id: AlertRule.makeId(result.code, result.kind, result.threshold),
      code: result.code,
      name: _nameOf(result.code),
      kind: result.kind,
      threshold: result.threshold,
      createdAt: DateTime.now().toIso8601String(),
    );
    final added = await _engine.add(rule);
    if (!mounted) return;
    setState(() {});
    _toast(added ? '已添加' : '这条规则已存在');
  }

  /// 从台账或自选里找名称，找不到就用代码。
  String _nameOf(String code) {
    for (final p in StockLedger.instance.positions) {
      if (p.code == code) return p.name;
    }
    return code;
  }

  void _toast(String msg, {bool bad = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(fontSize: 12)),
        backgroundColor: bad ? Theme.of(context).colorScheme.error : null,
        duration: const Duration(seconds: 2),
      ),
    );
  }
}
