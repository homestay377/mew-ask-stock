/// 题材词库编辑页。
///
/// 用户口径（2026-12-01）：四档词库「先预填再改」。
/// 这里就是那个「改」——每一档的关键词可以增删，写回
/// support/stock/theme_tiers.json，下次启动自动生效。
///
/// 改词库不改判定：档位含义（1改变世界→4改变个股）固定，
/// 变的只是「哪些词算这一档」。改完消息面分档立刻按新词库走。
library;

import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../stock/theme_tags.dart';
import '../../stock/theme_tier_store.dart';
import '../widgets/common.dart';

class ThemeTiersPage extends StatefulWidget {
  const ThemeTiersPage({super.key});

  @override
  State<ThemeTiersPage> createState() => _ThemeTiersPageState();
}

class _ThemeTiersPageState extends State<ThemeTiersPage> {
  late List<ThemeTier> _tiers;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    // 深拷贝一份，改完才写回，避免编辑中污染正在生效的词库。
    _tiers = [
      for (final t in ThemeTagger.active) ThemeTier(t.level, t.label, [...t.keywords]),
    ];
  }

  Future<void> _save() async {
    final ok = await ThemeTierStore.save(_tiers);
    if (!mounted) return;
    if (ok) {
      ThemeTagger.use(_tiers);
      setState(() => _dirty = false);
      toast(context, t('词库已保存，下次分析消息面即生效', 'Saved — takes effect on next analysis'));
    } else {
      toast(context, t('保存失败', 'Save failed'), error: true);
    }
  }

  Future<void> _reset() async {
    final yes = await confirm(
      context,
      t('恢复成内置预填词库？你改过的词会全部丢失。', 'Restore built-in tiers? Your edits will be lost.'),
      destructive: true,
    );
    if (!yes || !mounted) return;
    await ThemeTierStore.reset();
    ThemeTagger.reset();
    setState(() {
      _tiers = [for (final t in ThemeTagger.tiers) ThemeTier(t.level, t.label, [...t.keywords])];
      _dirty = true;
    });
    await _save();
  }

  Future<void> _addWord(int idx) async {
    final w = await promptText(context, t('新增关键词', 'Add keyword'), hint: t('如：固态电池', 'e.g. solid-state battery'));
    if (w == null || !mounted) return;
    final word = w.trim();
    if (word.isEmpty || _tiers[idx].keywords.contains(word)) return;
    setState(() {
      final t = _tiers[idx];
      _tiers[idx] = ThemeTier(t.level, t.label, [...t.keywords, word]);
      _dirty = true;
    });
  }

  void _removeWord(int idx, String word) {
    setState(() {
      final t = _tiers[idx];
      _tiers[idx] = ThemeTier(
        t.level,
        t.label,
        t.keywords.where((k) => k != word).toList(),
      );
      _dirty = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // 先抓住 Navigator，避免 await 之后再碰 State.context。
        final nav = Navigator.of(context);
        final save = await confirm(
          context,
          t('词库有未保存的改动，要保存吗？', 'Unsaved changes. Save?'),
        );
        if (!mounted) return;
        if (save) await _save();
        if (mounted) nav.pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(t('题材词库', 'Theme tiers')),
          actions: [
            IconButton(
              tooltip: t('恢复预填', 'Reset'),
              icon: const Icon(Icons.restore_rounded),
              onPressed: _reset,
            ),
            IconButton(
              tooltip: t('保存', 'Save'),
              icon: Icon(_dirty ? Icons.save_rounded : Icons.check_rounded),
              onPressed: _dirty ? _save : null,
            ),
          ],
        ),
        body: ListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          itemCount: _tiers.length,
          itemBuilder: (context, i) {
            final tier = _tiers[i];
            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(
                        backgroundColor: scheme.primaryContainer,
                        child: Text('${tier.level}', style: TextStyle(color: scheme.onPrimaryContainer)),
                      ),
                      title: Text(tier.name),
                      subtitle: Text(t('${tier.keywords.length} 个关键词', '${tier.keywords.length} keywords')),
                      trailing: IconButton(
                        tooltip: t('新增', 'Add'),
                        icon: const Icon(Icons.add_rounded),
                        onPressed: () => _addWord(i),
                      ),
                    ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      children: [
                        for (final w in tier.keywords)
                          Chip(
                            label: Text(w, style: const TextStyle(fontSize: 12)),
                            visualDensity: VisualDensity.compact,
                            onDeleted: () => _removeWord(i, w),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        floatingActionButton: _dirty
            ? FloatingActionButton.extended(
                onPressed: _save,
                icon: const Icon(Icons.save_rounded),
                label: Text(t('保存词库', 'Save tiers')),
              )
            : null,
      ),
    );
  }
}
