#!/bin/bash
# mew 问股 · 本地跑测试（无需 Flutter SDK）
#
# 用法：把本文件和 flutter_test_shim.dart 放进项目根目录，然后：
#   bash run_tests.sh /path/to/dart
#
# 前置：需要 gbk_codec 包（见 HANDOFF.md 第 4 节）

set -e
DART="${1:-dart}"
PROJ="$(cd "$(dirname "$0")" && pwd)"
cd "$PROJ"

echo "=== 准备 shim ==="
mkdir -p tool
cp flutter_test_shim.dart tool/flutter_test.dart

echo "=== 准备 package_config（gbk_codec）==="
if [ ! -f .dart_tool/package_config.json ]; then
  echo "缺少 .dart_tool/package_config.json"
  echo "请先按 HANDOFF.md 第 4 节创建（dart pub add gbk_codec）"
  exit 1
fi

echo "=== 跑四套测试 ==="
FAIL=0
for t in market_funnel market_card trading_calendar minute_cache; do
  if [ ! -f "test/${t}_test.dart" ]; then
    echo "跳过 $t（文件不存在）"
    continue
  fi
  sed -e "s|package:mewhub/stock/|../lib/stock/|g" \
      -e "s|package:flutter_test/flutter_test.dart|flutter_test.dart|" \
      "test/${t}_test.dart" > "tool/_${t}_local.dart"
  cat > "tool/_run_${t}.dart" <<EOF
// ignore_for_file: avoid_print
import 'flutter_test.dart' as ft;
import '_${t}_local.dart' as t;
void main() async {
  t.main();
  final f = await ft.runRegistered();
  if (f > 0) throw StateError('${t}: \$f failed');
}
EOF
  echo ""
  echo "--- $t ---"
  if ! "$DART" run "tool/_run_${t}.dart"; then
    FAIL=1
  fi
done

echo ""
echo "=== 清理 ==="
rm -f tool/_*.dart tool/flutter_test.dart

if [ "$FAIL" -ne 0 ]; then
  echo "有测试失败"
  exit 1
fi
echo "全部通过"
