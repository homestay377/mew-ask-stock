import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/weak_to_strong.dart';

/// 弱转强识别回归测试。
///
/// 重点是**必要条件不能糊弄**：任何一条不过就必须判「不成立」，
/// 不能因为加分项多就把结论拉成「弱转强」。
void main() {
  /// 扫描器要求至少 8 根（要算 5 日均量 + 前一日对比），
  /// 所以用例里统一在前面补平盘垫底，保证「最后一根」就是被测信号。
  List<Bar> bars(List<List<double>> rows) {
    final pad = [
      for (var i = 0; i < (8 - rows.length).clamp(0, 8); i++) [10.5, 10.6, 10.4, 10.5],
    ];
    final all = [...pad, ...rows];
    return [
      for (var i = 0; i < all.length; i++)
        Bar(
          all[i][0],
          all[i][1],
          all[i][2],
          all[i][3],
          v: all[i].length > 4 ? all[i][4] : 1000,
          t: '202611${(i + 1).toString().padLeft(2, '0')}',
        ),
    ];
  }

  test('标准弱转强：昨收阴低位 → 今高开高走放量吞没', () {
    final k = bars([
      [10.5, 10.6, 10.4, 10.5],
      [10.5, 10.55, 10.3, 10.35],
      [10.35, 10.4, 10.05, 10.1],
      [10.1, 10.15, 9.9, 9.95], // 昨：收阴，收盘在振幅 20% 处
      [10.15, 10.6, 10.1, 10.55, 2200], // 今：高开，收阳，收在振幅 90%
    ]);
    final r = WeakToStrongScanner.latest(k);
    expect(r, isNotNull);
    expect(r!.ok, isTrue, reason: '必要条件应全过：${r.gateFailed}');
    expect(r.gateFailed, isEmpty);
    expect(r.grade, anyOf('强', '中'));
    expect(r.score, greaterThanOrEqualTo(35));
    // 止损必须是昨日最低
    expect(r.stop, closeTo(9.9, 1e-9));
    expect(r.entry, greaterThan(10.0));
  });

  test('昨日不弱（收阳且收盘在高位）→ 判不成立', () {
    final k = bars([
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.55, 9.95, 10.5], // 昨：大阳，收盘在 83% 处
      [10.6, 10.9, 10.5, 10.85, 2000],
    ]);
    final r = WeakToStrongScanner.latest(k);
    expect(r, isNotNull);
    expect(r!.ok, isFalse);
    expect(r.grade, '不成立');
    expect(r.gateFailed.join(), contains('昨日不弱'));
  });

  test('今日收阴 → 判不成立', () {
    final k = bars([
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.1, 10.15, 9.9, 9.95],
      [10.0, 10.05, 9.6, 9.7, 2000],
    ]);
    final r = WeakToStrongScanner.latest(k);
    expect(r, isNotNull);
    expect(r!.ok, isFalse);
    expect(r.gateFailed.join(), contains('未收强阳'));
  });

  test('今日没收复昨日实体中点 → 判不成立', () {
    final k = bars([
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.4, 10.45, 9.9, 9.95], // 昨实体 10.4~9.95，中点 10.175
      [9.98, 10.2, 9.95, 10.15, 2000], // 今收 10.15 < 10.175
    ]);
    final r = WeakToStrongScanner.latest(k);
    expect(r, isNotNull);
    expect(r!.ok, isFalse);
    expect(r.gateFailed.join(), contains('未收复'));
  });

  test('一字板（无振幅）→ 判不成立，因为看不到承接', () {
    final k = bars([
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.1, 10.15, 9.9, 9.95],
      [11.0, 11.0, 11.0, 11.0, 500], // 一字
    ]);
    final r = WeakToStrongScanner.latest(k);
    expect(r, isNotNull);
    expect(r!.ok, isFalse);
    expect(r.gateFailed.join(), contains('无振幅'));
  });

  test('低开拉回也算弱转强，且被识别为洗盘型', () {
    final k = bars([
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.0, 10.1, 9.9, 10.0],
      [10.1, 10.15, 9.9, 9.95],
      [9.7, 10.2, 9.65, 10.15, 2200], // 低开 9.7，收 10.15
    ]);
    final r = WeakToStrongScanner.latest(k);
    expect(r, isNotNull);
    expect(r!.ok, isTrue);
    expect(r.evidence.join(), contains('低开'));
    expect(r.stop, closeTo(9.9, 1e-9));
  });

  test('数据不足返回 null', () {
    expect(WeakToStrongScanner.latest(const []), isNull);
    expect(WeakToStrongScanner.latest([Bar(10, 10.1, 9.9, 10, v: 100, t: 'd0')]), isNull);
  });

  test('toJson 字段完整且盈亏比可算', () {
    final k = bars([
      [10.5, 10.6, 10.4, 10.5],
      [10.5, 10.55, 10.3, 10.35],
      [10.35, 10.4, 10.05, 10.1],
      [10.1, 10.15, 9.9, 9.95],
      [10.15, 10.6, 10.1, 10.55, 2200],
    ]);
    final r = WeakToStrongScanner.latest(k)!;
    final j = r.toJson();
    expect(j['independent_of_chan'], isTrue);
    expect(j['gate_passed'], isA<List<dynamic>>());
    expect(j['evidence'], isA<List<dynamic>>());
    expect(j['entry'], isNotNull);
    expect(j['stop'], isNotNull);
    expect(j['target'], isNotNull);
  });
}
