// 文档引用门禁：把「docs 里写的文件路径是否存在」从散文变成可执行检查。
// 用法：dart tool/docs_ref_check.dart [--all]
//   默认只查 docs/**（跳过 docs/releases/ 历史日志）与 README.md。
//   --all 连 docs/releases/ 一起查。
// 退出码：0 通过，1 有死引用。
// ignore_for_file: avoid_print

import 'dart:io';

/// 行内豁免写法：`tool/x.dart` <!-- docs-ref-ignore -->
const String _ignoreMarker = 'docs-ref-ignore';

final RegExp _refPattern = RegExp(r'`([A-Za-z0-9_./-]+\.(?:dart|sh|py|yaml|yml|json|png))`');

/// 代码注释里对文档的引用（路径形如 docs 目录下的 .md）：文档被删/改名时注释不能静静烂掉。
final RegExp _docRefInCode = RegExp(r'docs/[A-Za-z0-9_./-]+\.md');

/// 仓库根目录（脚本位于 tool/ 下）。
final String _root = File.fromUri(Platform.script).parent.parent.path;

Set<String> _allFileNames() {
  final Set<String> names = <String>{};
  for (final FileSystemEntity entity in Directory(_root).listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final String path = entity.path;
    if (path.contains('/.dart_tool/') || path.contains('/build/') || path.contains('/.git/')) continue;
    names.add(path.split('/').last);
  }
  return names;
}

bool _resolve(String ref, Set<String> names) {
  if (File('$_root/$ref').existsSync() || Directory('$_root/$ref').existsSync()) return true;
  // 文档常只写文件名（如 `stock_source.dart`），按文件名递归匹配，避免误报。
  return names.contains(ref.split('/').last);
}

void main(List<String> args) {
  final bool includeReleases = args.contains('--all');
  final Set<String> names = _allFileNames();
  final List<File> docs = <File>[
    File('$_root/README.md'),
    ...Directory('$_root/docs')
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.md'))
        .where((File f) => includeReleases || !f.path.contains('/docs/releases/')),
  ];

  int checked = 0;
  int refs = 0;
  final List<String> dead = <String>[];

  for (final File doc in docs) {
    checked++;
    final List<String> lines = doc.readAsLinesSync();
    for (int i = 0; i < lines.length; i++) {
      final String line = lines[i];
      if (line.contains(_ignoreMarker)) continue;
      for (final RegExpMatch m in _refPattern.allMatches(line)) {
        final String ref = m.group(1)!;
        refs++;
        if (!_resolve(ref, names)) {
          dead.add('${doc.path.substring(_root.length + 1)}:${i + 1}  $ref');
        }
      }
    }
  }

  // 代码注释里引用的文档也必须是活的：文档被删掉时注释最容易悄悄烂掉。
  for (final File code in _codeFiles()) {
    final List<String> lines = code.readAsLinesSync();
    for (int i = 0; i < lines.length; i++) {
      for (final RegExpMatch m in _docRefInCode.allMatches(lines[i])) {
        final String ref = m.group(0)!;
        refs++;
        if (!File('$_root/$ref').existsSync()) {
          dead.add('${code.path.substring(_root.length + 1)}:${i + 1}  $ref');
        }
      }
    }
  }

  for (final String d in dead) {
    print('DEAD REF  $d');
  }
  print('docs-ref-check: $checked 个文档 / $refs 处引用 / ${dead.length} 处死引用');
  if (dead.isNotEmpty) exitCode = 1;
}

List<File> _codeFiles() {
  final List<File> out = <File>[];
  for (final String dir in <String>['lib', 'tool']) {
    final Directory d = Directory('$_root/$dir');
    if (!d.existsSync()) continue;
    out.addAll(d.listSync(recursive: true).whereType<File>().where((File f) => f.path.endsWith('.dart')));
  }
  return out;
}
