import 'package:flutter_test/flutter_test.dart';

import '../tool/review_rules_check.dart';

/// 复盘判定纪律的门禁：规则被改松、改严或悄悄失效，这里先红。
///
/// 断言本体在 `tool/review_rules_check.dart`，同一份代码也能用
/// `dart tool/review_rules_check.dart` 单独跑，避免散文与测试各写一套。
void main() {
  test('复盘判定纪律全部成立', () {
    final List<String> violations = reviewRuleViolations();
    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}
