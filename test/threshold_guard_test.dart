import 'package:flutter_test/flutter_test.dart';

import '../tool/threshold_guard_check.dart';

/// 口径阈值门禁：缠论背驰、中枢分档、回测、关键位、均线、复盘死区、取数窗口。
///
/// 断言本体在 `tool/threshold_guard_check.dart`，本地可用
/// `dart tool/threshold_guard_check.dart` 单独跑。
void main() {
  test('口径阈值与契约一致', () {
    final List<String> violations = thresholdViolations();
    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}
