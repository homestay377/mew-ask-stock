import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/mainline.dart';
import 'package:mewhub/stock/rotation.dart';
import 'package:mewhub/stock/stage_crosscheck.dart';

/// 主线阶段双路径对照的回归测试。
///
/// 这个模块**不产生新的阶段判定**，只做解释：把「当日快照」和「跨日比较」
/// 两条独立路径摆在一起，判定一致还是分歧，给出采信建议。
///
/// 测试要守住：
///  1. 一致/分歧的判定方向正确（当日强+跨日延续=一致，当日强+跨日切换=分歧）
///  2. 归档不足时优先当日快照，并说明原因
///  3. 分歧时不替用户选一个，两个结论都写出来
void main() {
  MainlineSector sector(String name, {String? stage, double? share}) => MainlineSector(
    code: 'BK$name',
    name: name,
    changePct: 1.0,
    amountYi: 100,
    amountChangePct: 5.0,
    amountSharePct: share,
    upCount: 10,
    downCount: 2,
    limitUpCount: 3,
    leaderName: '中军$name',
    leaderChangePct: 2.0,
    stage: stage,
    hits: const [],
    matchMode: 'exact',
    score: 50,
    established: true,
  );

  MainlineResult mainline(List<MainlineSector> sectors) =>
      MainlineResult(market: const {'amount_yi': 10000}, sectors: sectors);

  RotationResult rotation(RotationState state, {int covered = 5}) => RotationResult(
    state: state,
    today: '2026-12-05',
    prevDay: '2026-12-04',
    marketEvidence: const ['两市成交额 10000 亿'],
    stronger: const [],
    weaker: const [],
    entered: const [],
    dropped: const [],
    supports: const ['测试用'],
    against: const [],
    unknown: const [],
    coveredDays: covered,
  );

  group('一致与分歧判定', () {
    test('当日「加速」+ 跨日「延续」→ 一致', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '加速', share: 15)]),
        rotation(RotationState.continuing),
      );
      expect(c.agreement, StageAgreement.consistent);
      expect(c.notes.any((n) => n.contains('互相印证')), isTrue);
    });

    test('当日「加速」+ 跨日「切换证据增强」→ 分歧', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '加速', share: 15)]),
        rotation(RotationState.switching),
      );
      expect(c.agreement, StageAgreement.divergent);
      expect(c.notes.any((n) => n.contains('分歧')), isTrue);
      // 必须解释「为什么矛盾」而不是只说矛盾
      expect(c.notes.any((n) => n.contains('一日反弹') || n.contains('趋势还在退')), isTrue);
    });

    test('当日「退潮」+ 跨日「切换证据增强」→ 一致', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '退潮', share: 15)]),
        rotation(RotationState.switching),
      );
      expect(c.agreement, StageAgreement.consistent);
    });

    test('当日「退潮」+ 跨日「延续」→ 分歧', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '退潮', share: 15)]),
        rotation(RotationState.continuing),
      );
      expect(c.agreement, StageAgreement.divergent);
      expect(c.notes.any((n) => n.contains('主升途中') || n.contains('分歧')), isTrue);
    });
  });

  group('单边有效', () {
    test('当日「加速」+ 跨日「市场整体影响」→ 一致（都在涨，普涨不是看跌）', () {
    final c = StageCrossChecker.check(
      mainline([sector('甲', stage: '加速', share: 15)]),
      rotation(RotationState.broadMarket, covered: 5),
    );
    expect(c.agreement, StageAgreement.consistent,
        reason: '全市场普涨 + 板块当日走强 = 一致；普涨不属于看跌一侧');
  });

  test('当日「退潮」+ 跨日「市场整体影响」→ 分歧（板块跑输大盘）', () {
    final c = StageCrossChecker.check(
      mainline([sector('甲', stage: '退潮', share: 15)]),
      rotation(RotationState.broadMarket, covered: 5),
    );
    expect(c.agreement, StageAgreement.divergent,
        reason: '全市场在放量而这个板块在退，是真分歧，不能说成一致');
  });

  test('只有当日快照（归档不足）→ partial，优先当日', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '发酵', share: 15)]),
        rotation(RotationState.insufficient, covered: 1),
      );
      expect(c.agreement, StageAgreement.partial);
      expect(c.preference, StagePreference.singleDay);
      expect(c.notes.any((n) => n.contains('不采信跨日路径')), isTrue);
      expect(c.rotationState, isNull);
    });

    test('只有跨日比较（当日无阶段）→ partial，优先跨日', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', share: 15)]), // 没有 stage
        rotation(RotationState.continuing),
      );
      expect(c.agreement, StageAgreement.partial);
      expect(c.preference, StagePreference.rotation);
    });
  });

  group('数据不足', () {
    test('两条都没有 → insufficient，不下结论', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲')]), // 无 stage
        rotation(RotationState.insufficient, covered: 0),
      );
      expect(c.agreement, StageAgreement.insufficient);
      expect(c.preference, StagePreference.none);
      expect(c.isEmpty, isTrue);
    });

    test('空结果渲染为空串（缺失即沉默）', () {
      final c = StageCrossChecker.check(
        mainline(const []),
        rotation(RotationState.insufficient, covered: 0),
      );
      expect(renderStageCrossCheck(c), '');
    });
  });

  group('归档天数的采信影响', () {
    test('归档 2 天（< 3）时即使一致也优先当日', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '加速', share: 15)]),
        rotation(RotationState.continuing, covered: 2),
      );
      expect(c.preference, StagePreference.singleDay);
      expect(c.notes.any((n) => n.contains('样本太少')), isTrue);
    });

    test('归档 5 天且一致 → 两条都引用', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '加速', share: 15)]),
        rotation(RotationState.continuing, covered: 5),
      );
      expect(c.preference, StagePreference.both);
    });

    test('归档 5 天但分歧 → 两条都写出来', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '加速', share: 15)]),
        rotation(RotationState.switching, covered: 5),
      );
      expect(c.preference, StagePreference.both);
      expect(c.notes.any((n) => n.contains('不要替用户选一个')), isTrue);
    });
  });

  group('输出', () {
    test('toJson 带 disclaimer，说明分歧不是谁错了', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '加速', share: 15)]),
        rotation(RotationState.switching),
      );
      final j = c.toJson();
      expect(j['disclaimer'], contains('不代表谁错了'));
      expect(j['agreement_label'], '分歧');
      expect(j['single_day_stages'], isA<Map<String, dynamic>>());
    });

    test('render 文本包含两条路径的依据与采信建议', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '加速', share: 15)]),
        rotation(RotationState.switching, covered: 5),
      );
      final text = renderStageCrossCheck(c);
      expect(text, contains('【主线阶段 · 双路径对照】'));
      expect(text, contains('当日快照'));
      expect(text, contains('跨日比较'));
      expect(text, contains('采信建议'));
      expect(text, contains('不是谁错了'));
    });
  });

  group('不产生第三套判定', () {
    test('单日阶段原样透传，不做任何改写', () {
      final c = StageCrossChecker.check(
        mainline([
          sector('甲', stage: '加速', share: 15),
          sector('乙', stage: '分歧', share: 10),
        ]),
        rotation(RotationState.continuing),
      );
      expect(c.singleDayStages['甲'], '加速');
      expect(c.singleDayStages['乙'], '分歧');
    });

    test('轮动状态原样透传', () {
      final c = StageCrossChecker.check(
        mainline([sector('甲', stage: '发酵', share: 15)]),
        rotation(RotationState.watching),
      );
      expect(c.rotationState, RotationState.watching);
    });
  });
}
