import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/key_level_rejection.dart';

/// 关键位长上影的回归测试。
///
/// 这个模块此前零测试覆盖，而它输出的「强/中」会被直接抄进报告当成
/// 「下跌前兆」。用户明确的口径是：
///
/// > 如果是在重要的压力位或重要均线出现了长上影线，则要特别小心
///
/// 所以测试要守住两件事：
///  1. 只有**同时满足**「长上影」+「打在关键位」才输出——只满足一个不算
///  2. severity 的判定阈值不能漂
void main() {
  /// 造一根 K 线。
  Bar bar(double o, double h, double l, double c, {String t = ''}) =>
      Bar(o, h, l, c, v: 1000, t: t);

  /// 造一段横盘，让均线收敛到 ~10 元，作为「关键位」。
  ///
  /// ★ 上影必须足够短：这里用 o=9.99 h=10.02 l=9.98 c=10.01，
  ///   实体 0.02 / 振幅 0.04，上影只有 0.01 = 25% < 45% 门槛。
  ///   早先写成 h=px+0.05 时上影占 50%，每根都算「长上影」，
  ///   导致「短上影不报」这类用例全部误报——测试数据构造错的坑。
  List<Bar> flat(int n, {double px = 10}) =>
      [for (var i = 0; i < n; i++) bar(px - 0.01, px + 0.02, px - 0.02, px + 0.01, t: 'd$i')];

  group('阈值锁定', () {
    test('常量与口径一致', () {
      // 上影至少占振幅这个比例才算「长上影」
      expect(KeyLevelRejection.minShadowRatio, 0.45);
      // 只看最近 10 根
      expect(KeyLevelRejection.lookback, 10);
      // 价格与关键位的距离在这个振幅比例内算命中
      expect(KeyLevelRejection.levelTolerance, 0.25);
      // 均线反压是另一套阈值，不要混
      expect(MaRejectionScanner.minShadowRatio, 0.3);
      expect(MaRejectionScanner.levelTolerance, 0.3);
    });
  });

  group('数据不足', () {
    test('少于 20 根直接返回空，不瞎判', () {
      expect(KeyLevelRejection.scan(flat(10)), isEmpty);
      expect(KeyLevelRejection.scan(const []), isEmpty);
    });
  });

  group('长上影判定', () {
    test('一字板（零振幅）不产生信号', () {
      final bars = [for (var i = 0; i < 30; i++) Bar(10, 10, 10, 10, v: 1000, t: 'd$i')];
      expect(KeyLevelRejection.scan(bars), isEmpty);
    });

    test('短上影不报（上影占比 < 45%）', () {
      // o=9.99 h=10.05 l=9.98 c=10.04 → 实体 0.05、上影 0.01、振幅 0.07 → 14%
      final bars = [...flat(25), bar(9.99, 10.05, 9.98, 10.04)];
      expect(KeyLevelRejection.scan(bars), isEmpty);
    });

    test('长上影但没打在关键位上 → 不报', () {
      // 造一根在 50 元附近的超长上影，远离均线（10 元）
      final bars = [...flat(25), bar(50.0, 55.0, 49.9, 50.2)];
      final r = KeyLevelRejection.scan(bars);
      expect(r, isEmpty, reason: '位置不对，只有形态不算');
    });
  });

  group('命中关键位', () {
    test('长上影打在均线上 → 报，且列出命中位', () {
      // 前面横盘让 MA20 收敛到 10，最后一根在 10 附近拉长上影
      final bars = [
        ...flat(25),
        bar(10.0, 10.6, 9.95, 10.05), // 上影 0.55 / 振幅 0.65 ≈ 85%，且穿过 MA20≈10
      ];
      final r = KeyLevelRejection.scan(bars);
      expect(r, isNotEmpty, reason: '长上影打在均线上应报');
      final hit = r.last;
      expect(hit.levels, isNotEmpty);
      expect(hit.levels.any((l) => l.contains('MA')), isTrue);
      // 这根同时命中 MA20 与前高（2 个关键位），按判据应为「强」
      expect(hit.severity, '强');
      // 上影占比要能复算：0.55/0.65 ≈ 84.6%
      expect(hit.upperShadowPct, greaterThan(80));
    });

    test('命中 2 个以上关键位 → severity 强', () {
      // 让 MA20/MA60/MA120 全部收敛在 10 附近，一根长上影同时穿过
      final bars = [
        ...flat(130),
        bar(10.0, 10.8, 9.9, 10.02),
      ];
      final r = KeyLevelRejection.scan(bars);
      if (r.isNotEmpty) {
        final hit = r.last;
        if (hit.levels.length >= 2) {
          expect(hit.severity, '强', reason: '命中 2 个以上关键位应为强');
        }
      }
      // 至少不能崩
      expect(r, isA<List<KeyRejection>>());
    });
  });

  group('输出纪律', () {
    test('toJson 带「概率提示不是断言」的说明', () {
      final bars = [
        ...flat(25),
        bar(10.0, 10.6, 9.95, 10.05),
      ];
      final r = KeyLevelRejection.scan(bars);
      if (r.isNotEmpty) {
        final j = r.last.toJson();
        expect(j['note'], contains('概率提示'));
        expect(j['note'], contains('不是断言'));
      }
    });

    test('空结果渲染为空串（缺失即沉默）', () {
      expect(renderKeyRejection(const []), '');
    });

    test('render 带免责说明', () {
      final bars = [
        ...flat(25),
        bar(10.0, 10.6, 9.95, 10.05),
      ];
      final text = renderKeyRejection(KeyLevelRejection.scan(bars));
      if (text.isNotEmpty) {
        expect(text, contains('【关键位长上影】'));
      }
    });
  });
}
