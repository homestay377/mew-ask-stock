// ignore_for_file: avoid_print
/// 仓库文本护栏：体积上限 + 常驻指令层禁入。
///
/// 为什么是检查而不是文档规范：agent-facing 文本一旦膨胀，没人会主动读第二遍，
/// 只能靠门禁在合入前拦。规则只有两条，都是上轮审计里被实际违反过的。
///
/// 用法：`dart tool/repo_guard_check.dart`
///   - README.md 不得超过 6 KB；
///   - docs/ 根目录每份 md 不得超过 10 KB（docs/releases/ 是历史发布记录，不计入）；
///   - 仓库根不得出现 AGENTS.md、CLAUDE.md、.cursor/rules —— 常驻注入层会让每次
///     请求都带上一段无人复读的 prose，要加必须先拿到消融证据。
library;

import 'dart:io';

const int _readmeLimit = 6 * 1024;
const int _docLimit = 10 * 1024;

const List<String> _forbiddenPaths = <String>['AGENTS.md', 'CLAUDE.md', '.cursor/rules', '.cursorrules'];

/// 返回所有违规项；空列表表示通过。
List<String> repoGuardViolations(Directory root) {
  final List<String> bad = <String>[];

  final File readme = File('${root.path}/README.md');
  if (readme.existsSync()) {
    final int size = readme.lengthSync();
    if (size > _readmeLimit) bad.add('README.md 体积 ${_kb(size)} 超过 ${_kb(_readmeLimit)}');
  }

  final Directory docs = Directory('${root.path}/docs');
  if (docs.existsSync()) {
    final List<FileSystemEntity> entries = docs.listSync();
    for (final FileSystemEntity e in entries) {
      if (e is! File) continue;
      final String name = e.path.split('/').last;
      if (!name.endsWith('.md')) continue;
      final int size = e.lengthSync();
      if (size > _docLimit) bad.add('docs/$name 体积 ${_kb(size)} 超过 ${_kb(_docLimit)}（超限先删死 prose，别拆成两份）');
    }
  }

  for (final String p in _forbiddenPaths) {
    if (FileSystemEntity.typeSync('${root.path}/$p') != FileSystemEntityType.notFound) {
      bad.add('仓库根出现常驻指令层 $p：除非同 PR 附带消融证据，否则不得新增');
    }
  }

  return bad;
}

String _kb(int bytes) => '${(bytes / 1024).toStringAsFixed(1)} KB';

void main(List<String> args) {
  final Directory root = Directory(args.isEmpty ? '.' : args.first);
  final List<String> bad = repoGuardViolations(root);
  if (bad.isEmpty) {
    print('repo-guard-check: 全部通过');
    return;
  }
  for (final String b in bad) {
    print('VIOLATION  $b');
  }
  print('repo-guard-check: ${bad.length} 项违规');
  exitCode = 1;
}
