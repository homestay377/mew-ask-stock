/// 快照 JSON 落盘：让「全市场扫描类」结果跨进程存活。
///
/// ## 为什么不引入 sqlite
///
/// 全市场日线库要 300MB 量级、还要建表/迁移/一致性校验，代价远超收益。
/// 而真正反复被调用的只是**几份聚合结果**（主线/情绪/成交额榜/板块增量），
/// 每份几十 KB，JSON 足够，且没有 schema 迁移问题、坏文件直接丢弃即可。
///
/// ## 失效策略
///  - 写入时记时间戳；读取时按 TTL 判断
///  - 过期 / 解析失败 / 版本不符 → 返回 null，调用方回退到现取
///  - 绝不让坏缓存导致分析失败（这是铁律：缺失即沉默）
library;

import 'dart:convert';
import 'dart:io';

import '../core/paths.dart';
import '../core/log.dart';

class SnapshotStore {
  SnapshotStore._();

  /// 结构版本：字段含义变了就 +1，旧文件自然作废。
  static const _version = 1;

  static File _file(String name) => File('${AppPaths.support.path}/snap_$name.json');

  /// 读一份快照。[ttl] 内有效才返回。
  static Future<Map<String, dynamic>?> read(String name, Duration ttl) async {
    try {
      final f = _file(name);
      if (!await f.exists()) return null;
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return null;
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      if (j['v'] != _version) return null;
      final at = j['at'];
      if (at is! int) return null;
      final age = DateTime.now().millisecondsSinceEpoch - at;
      if (age < 0 || age > ttl.inMilliseconds) return null;
      final data = j['data'];
      return data is Map ? data.cast<String, dynamic>() : null;
    } catch (_) {
      // 读坏了就当没有：宁可重取一次，也不要让坏文件挡住分析
      return null;
    }
  }

  /// 写一份快照。写失败静默——缓存只影响下次速度，不影响正确性。
  static Future<void> write(String name, Map<String, dynamic> data) async {
    try {
      final f = _file(name);
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({'v': _version, 'at': DateTime.now().millisecondsSinceEpoch, 'data': data}),
        flush: true,
      );
      await tmp.rename(f.path);
    } catch (_) {
      // 忽略：缓存写失败不影响本次结果
    }
  }

  /// 清掉全部快照（设置页「重置缓存」用）。
  static Future<void> clear() async {
    try {
      final dir = Directory(AppPaths.support.path);
      if (!await dir.exists()) return;
      await for (final e in dir.list()) {
        final n = e.path.split('/').last;
        if (n.startsWith('snap_') && n.endsWith('.json')) {
          try {
            await e.delete();
          } catch (e, st) {
            logCaught(e, st, 'snapshot_store.clear');
          }
        }
      }
    } catch (e, st) {
      logCaught(e, st, 'snapshot_store.clear');
    }
  }
}
