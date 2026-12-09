/// 持仓台账抽屉：把台账从「只有 AI 能用」变成用户能直接看和改。
///
/// ## 为什么必须有界面
///
/// 台账原本只有 7 个 AI 工具（`ledger_view` / `ledger_open` / …）。
/// 用户想「看一眼我这几只赚了多少」也得先跟 AI 说一句话，等它调工具。
/// 这不合常理——持仓是用户自己的账，应该随时能翻开。
///
/// ## 三条交互纪律
///
///  1. **没有现价就说没有，不显示 0%**。台账刚记完还没刷新时，
///     浮盈是 null。这时显示「—」而不是「0.00%」——后者会被读成「不赚不亏」。
///  2. **成本价不能被悄悄改**。加权平均成本是台账的核心，
///     用户手动改成本必须走「编辑」并明确保存，不做就地输入。
///  3. **清仓要二次确认**。清仓会写进历史、不可撤销，误触代价高。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../stock/stock_ledger.dart';
import '../../stock/stock_source.dart';

/// 持仓台账抽屉。
class LedgerDrawer extends StatefulWidget {
  const LedgerDrawer({super.key, required this.onPick, required this.onClose});

  /// 点某只持仓时回调（通常是切到它的 K 线）。
  final void Function(String code, String name) onPick;

  final VoidCallback onClose;

  @override
  State<LedgerDrawer> createState() => _LedgerDrawerState();
}

class _LedgerDrawerState extends State<LedgerDrawer> {
  StockLedger get _ledger => StockLedger.instance;

  bool _loading = true;
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await _ledger.load();
      if (!mounted) return;
      setState(() => _loading = false);
      // 进来自动刷一次现价，否则盈亏永远是记账那天的
      unawaited(_refreshPrices());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// 刷新现价。单只失败不影响其他。
  Future<void> _refreshPrices() async {
    if (_refreshing || _ledger.positions.isEmpty) return;
    setState(() => _refreshing = true);
    final prices = <String, double>{};
    for (final p in _ledger.positions) {
      try {
        final q = await sharedStockSource.quote(p.code);
        if (q.price > 0) prices[p.code] = q.price;
      } catch (_) {
        // 单只失败继续下一只
      }
    }
    if (prices.isNotEmpty) await _ledger.refreshPrices(prices);
    if (!mounted) return;
    setState(() => _refreshing = false);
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
          if (_ledger.closed.isNotEmpty) _closedBar(scheme),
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
            Icons.account_balance_wallet_outlined,
            size: 18,
            color: scheme.primary,
          ),
          const SizedBox(width: 6),
          const Text('我的持仓', style: TextStyle(fontWeight: FontWeight.w600)),
          const Spacer(),
          if (_refreshing)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.refresh, size: 20),
              tooltip: '刷新现价',
              onPressed: _refreshPrices,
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
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: scheme.error, size: 32),
              const SizedBox(height: 8),
              // 台账读坏是严重问题（用户真实持仓），原文显示不美化
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
            ],
          ),
        ),
      );
    }
    if (_ledger.positions.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.inbox_outlined,
                size: 32,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 8),
              Text(
                '还没有持仓',
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 4),
              Text(
                '在对话里说「记一下，我 10 块买了 1000 股平安银行」',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    final s = _ledger.summary();
    return ListView(
      children: [
        _summaryCard(scheme, s),
        for (final p in _ledger.positions) _positionTile(scheme, p),
      ],
    );
  }

  Widget _summaryCard(ColorScheme scheme, Map<String, dynamic> s) {
    final unrealized = s['unrealized_pnl'] as double?;
    final unrealizedPct = s['unrealized_pct'] as double?;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _kv(scheme, '市值', _money(s['total_value'] as double?)),
              const SizedBox(width: 14),
              _kv(scheme, '成本', _money(s['total_cost'] as double?)),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _kv(
                scheme,
                '浮盈',
                unrealized == null
                    ? '—'
                    : '${_sign(unrealized)}${_money(unrealized)}',
                color: unrealized == null ? null : _pnlColor(unrealized),
              ),
              const SizedBox(width: 14),
              _kv(
                scheme,
                '浮盈率',
                unrealizedPct == null
                    ? '—'
                    : '${unrealizedPct >= 0 ? '+' : ''}${unrealizedPct.toStringAsFixed(2)}%',
                color: unrealizedPct == null ? null : _pnlColor(unrealizedPct),
              ),
              if (s['realized_pnl'] != null &&
                  (s['realized_pnl'] as double) != 0) ...[
                const SizedBox(width: 14),
                _kv(
                  scheme,
                  '已实现',
                  '${_sign(s['realized_pnl'] as double)}${_money(s['realized_pnl'] as double)}',
                  color: _pnlColor(s['realized_pnl'] as double),
                ),
              ],
            ],
          ),
          if (s['note'] != null) ...[
            const SizedBox(height: 6),
            // 「没刷新」和「不赚不亏」是两件事，必须说清
            Text(
              '${s['note']}',
              style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  Widget _kv(ColorScheme scheme, String label, String value, {Color? color}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label ',
          style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _positionTile(ColorScheme scheme, Position p) {
    final pnl = p.unrealizedPnl;
    final pct = p.unrealizedPct;
    return ListTile(
      dense: true,
      onTap: () => widget.onPick(p.code, p.name),
      title: Row(
        children: [
          Flexible(
            child: Text(
              p.name,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            p.code,
            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
      subtitle: Text(
        '成本 ${p.cost.toStringAsFixed(2)} × ${p.quantity} 股'
        '${p.lastPrice == null ? ' · 现价未刷新' : ' · 现价 ${p.lastPrice!.toStringAsFixed(2)}'}',
        style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            pnl == null ? '—' : '${_sign(pnl)}${_money(pnl)}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: pnl == null ? scheme.onSurfaceVariant : _pnlColor(pnl),
            ),
          ),
          Text(
            pct == null
                ? '—'
                : '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(2)}%',
            style: TextStyle(
              fontSize: 11,
              color: pct == null ? scheme.onSurfaceVariant : _pnlColor(pct),
            ),
          ),
        ],
      ),
      onLongPress: () => _showActions(scheme, p),
    );
  }

  /// 长按弹出操作：加仓 / 减仓 / 清仓 / 编辑 / 删记录。
  Future<void> _showActions(ColorScheme scheme, Position p) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                '${p.name} ${p.code}',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                '成本 ${p.cost.toStringAsFixed(2)} · ${p.quantity} 股',
                style: const TextStyle(fontSize: 12),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.add_circle_outline),
              title: const Text('加仓'),
              onTap: () => Navigator.pop(ctx, 'open'),
            ),
            ListTile(
              leading: const Icon(Icons.remove_circle_outline),
              title: const Text('减仓'),
              onTap: () => Navigator.pop(ctx, 'reduce'),
            ),
            ListTile(
              leading: const Icon(Icons.exit_to_app),
              title: const Text('清仓'),
              onTap: () => Navigator.pop(ctx, 'close'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('编辑成本/股数'),
              onTap: () => Navigator.pop(ctx, 'edit'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: scheme.error),
              title: Text('删除这条记录', style: TextStyle(color: scheme.error)),
              subtitle: const Text(
                '不记入历史，用于删错账',
                style: TextStyle(fontSize: 11),
              ),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    await _doAction(action, p);
  }

  Future<void> _doAction(String action, Position p) async {
    switch (action) {
      case 'open':
      case 'reduce':
        final r = await _askTrade(action == 'open' ? '加仓' : '减仓', p);
        if (r == null) return;
        final res = action == 'open'
            ? await _ledger.open(code: p.code, price: r.price, quantity: r.qty)
            : await _ledger.reduce(
                code: p.code,
                price: r.price,
                quantity: r.qty,
              );
        _toast(
          res.ok ? '${res.data?['action'] ?? '已记录'}' : (res.error ?? '失败'),
          bad: !res.ok,
        );
      case 'close':
        final price = await _askPrice(
          '清仓 ${p.name}',
          '清仓价',
          p.lastPrice ?? p.cost,
        );
        if (price == null) return;
        // 清仓不可撤销，二次确认
        if (!mounted) return;
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('确认清仓？', style: TextStyle(fontSize: 15)),
            content: Text(
              '${p.name} ${p.code}\n${p.quantity} 股 @ ${price.toStringAsFixed(2)}\n\n'
              '会记入历史（保留成本与持有天数），不可撤销。',
              style: const TextStyle(fontSize: 13),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('清仓'),
              ),
            ],
          ),
        );
        if (ok != true) return;
        final res = await _ledger.close(code: p.code, closePrice: price);
        _toast(res.ok ? '已清仓' : (res.error ?? '失败'), bad: !res.ok);
      case 'edit':
        final r = await _askTrade('编辑', p, isEdit: true);
        if (r == null) return;
        final res = await _ledger.edit(
          code: p.code,
          cost: r.price,
          quantity: r.qty,
        );
        _toast(res.ok ? '已修改' : (res.error ?? '失败'), bad: !res.ok);
      case 'delete':
        if (!mounted) return;
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('删除这条持仓？', style: TextStyle(fontSize: 15)),
            content: const Text(
              '不会记入历史，仅用于删除记错的账。',
              style: TextStyle(fontSize: 13),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        if (ok != true) return;
        final res = await _ledger.remove(p.code);
        _toast(res.ok ? '已删除' : (res.error ?? '失败'), bad: !res.ok);
    }
    if (mounted) setState(() {});
  }

  /// 弹出「价格 + 股数」表单。
  Future<({double price, int qty})?> _askTrade(
    String title,
    Position p, {
    bool isEdit = false,
  }) async {
    final priceCtl = TextEditingController(
      text: (p.lastPrice ?? p.cost).toStringAsFixed(2),
    );
    final qtyCtl = TextEditingController(text: isEdit ? '${p.quantity}' : '');
    return showDialog<({double price, int qty})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: priceCtl,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: isEdit ? '成本价' : '成交价',
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: qtyCtl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '股数', isDense: true),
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
              final price = double.tryParse(priceCtl.text.trim());
              final qty = int.tryParse(qtyCtl.text.trim());
              if (price == null || price <= 0) {
                _toast('价格必须大于 0', bad: true);
                return;
              }
              if (qty == null || qty <= 0) {
                _toast('股数必须是正整数', bad: true);
                return;
              }
              Navigator.pop(ctx, (price: price, qty: qty));
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<double?> _askPrice(String title, String label, double initial) async {
    final ctl = TextEditingController(text: initial.toStringAsFixed(2));
    return showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label, isDense: true),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final v = double.tryParse(ctl.text.trim());
              if (v == null || v <= 0) {
                _toast('价格必须大于 0', bad: true);
                return;
              }
              Navigator.pop(ctx, v);
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Widget _closedBar(ColorScheme scheme) {
    return InkWell(
      onTap: () => _showReview(scheme),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.3),
        child: Row(
          children: [
            Icon(Icons.history, size: 14, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Text(
              '已清仓 ${_ledger.closed.length} 笔 · 查看复盘',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
            const Spacer(),
            Icon(Icons.chevron_right, size: 16, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  void _showReview(ColorScheme scheme) {
    final r = _ledger.review();
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '交易复盘',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              if (r['closed_count'] == 0)
                const Text('还没有已清仓的记录', style: TextStyle(fontSize: 12))
              else ...[
                _reviewRow('清仓笔数', '${r['closed_count']}'),
                _reviewRow('胜率', '${r['win_rate_pct']}%'),
                _reviewRow('总已实现', _money(r['total_realized_pnl'] as double?)),
                _reviewRow('平均收益率', '${r['avg_pnl_pct']}%'),
                _reviewRow('平均持有', '${r['avg_hold_days']} 天'),
                if (r['note'] != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '${r['note']}',
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _reviewRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 12)),
        Text(
          value,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );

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

  // ---- 格式化 ----

  /// 红涨绿跌（A 股习惯）。
  Color _pnlColor(double v) =>
      v >= 0 ? const Color(0xFFE5484D) : const Color(0xFF30A46C);

  String _sign(double v) => v >= 0 ? '+' : '';

  String _money(double? v) {
    if (v == null) return '—';
    final a = v.abs();
    if (a >= 10000) return '${(v / 10000).toStringAsFixed(2)}万';
    return v.toStringAsFixed(2);
  }
}
