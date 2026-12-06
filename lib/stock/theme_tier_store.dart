/// 题材词库的持久化层。
///
/// 用户口径（2026-12-01）：四档词库「先由助手预填，之后由用户自己改」。
/// 但此前词库硬编码在 theme_tags.dart 的 `static const tiers`，没有修改入口——
/// 这条欠账让「预填再改」只完成了前半句。
///
/// 这里把词库落成一个 JSON 文件：
///   support/stock/theme_tiers.json
/// 结构：
///   [{"level":1,"label":"改变世界","keywords":["人工智能",...]}, ...]
///
/// 纪律：
///  - 文件不存在 / 读坏了 → 用内置预填词库（缺失即沉默，不让分析崩）
///  - 用户改完写回文件，下次启动自动生效
///  - 不碰任何判定口径，只换「从哪读词」
library;

import 'dart:convert';
import 'dart:io';

import '../core/paths.dart';
import 'theme_tags.dart';
import '../core/log.dart';

class ThemeTierStore {
  ThemeTierStore._();

  static File get _file => File('${AppPaths.support.path}/stock/theme_tiers.json');

  /// 读用户词库。没有就用内置的预填词库。
  static Future<List<ThemeTier>> load() async {
    try {
      if (!await _file.exists()) return ThemeTagger.tiers;
      final j = jsonDecode(await _file.readAsString());
      if (j is! List) return ThemeTagger.tiers;
      final out = <ThemeTier>[];
      for (final e in j) {
        if (e is! Map) continue;
        final level = e['level'];
        final label = e['label'];
        final kws = e['keywords'];
        if (level is! int || label is! String || kws is! List) continue;
        final words = [for (final k in kws) '$k'].where((k) => k.isNotEmpty).toList();
        out.add(ThemeTier(level, label, words));
      }
      // 至少要有一档，否则视为坏文件
      return out.isEmpty ? ThemeTagger.tiers : out;
    } catch (_) {
      return ThemeTagger.tiers;
    }
  }

  /// 写回用户词库。原子写，避免中途断电留下半个文件。
  static Future<bool> save(List<ThemeTier> tiers) async {
    try {
      await _file.parent.create(recursive: true);
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(
        jsonEncode([
          for (final t in tiers) {'level': t.level, 'label': t.label, 'keywords': t.keywords},
        ]),
        flush: true,
      );
      await tmp.rename(_file.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 恢复成内置预填词库（删文件即可）。
  static Future<void> reset() async {
    try {
      if (await _file.exists()) await _file.delete();
    } catch (e, st) {
      logCaught(e, st, 'theme_tier_store.reset');
    }
  }
}
