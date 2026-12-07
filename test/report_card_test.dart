import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/report_card.dart';

/// 报告卡片的回归测试。
///
/// 这个文件守的是**一条**不变量：模型只能写一句话结论和至多 3 条补充，
/// 碰任何数据字段就整份作废。用户验收红线是「AI 说的话和图上数据对不上」，
/// 所以这里每个「模型试图改数据」的用例都必须证明数据没被改掉。
void main() {
  group('空数据不出空卡', () {
    test('空 JSON → isEmpty', () {
      final c = ReportCard.fromTool({});
      expect(c.isEmpty, isTrue);
      expect(c.hasModelText, isFalse);
    });

    test('只有 verdict 没有数据槽位，仍然 isEmpty（不画空壳）', () {
      final c = ReportCard.fromTool({}, override: {'verdict': '偏多'});
      expect(c.isEmpty, isTrue);
      expect(c.verdict, '偏多');
    });

    test('六层里事实为空的层被丢弃', () {
      final c = ReportCard.fromTool({
        'layers': [
          {
            'layer': 'market',
            'label': '市场',
            'facts': ['两市成交额 18300 亿'],
            'as_of': '2026-12-05',
          },
          {'layer': 'sector', 'label': '板块', 'facts': <String>[]},
          {
            'layer': 'chan',
            'label': '缠论',
            'facts': ['  '],
          },
        ],
      });
      expect(c.layers.length, 1);
      expect(c.layers.single.key, 'market');
      expect(c.isEmpty, isFalse);
    });

    test('价位没有价格条目时不进清单', () {
      final c = ReportCard.fromTool({
        'levels': {
          'last_price': 12.34,
          'resistances': [
            {'label': '无价格的脏行'},
            {'price': 13.0, 'label': '中枢上沿 ZG', 'basis': '红[388-486]', 'strong': true},
          ],
        },
      });
      expect(c.levels!.resistances.length, 1);
      expect(c.levels!.resistances.single.price, 13.0);
    });
  });

  group('模型只能写 verdict 与 notes', () {
    final toolCard = {
      'symbol': '600000',
      'price': 12.34,
      'as_of': '2026-12-05',
      'structure': {'type': '盘整', 'position': '中枢内', 'box': '红[388-486] ZG=13.10 ZD=11.80'},
      'plan': {
        'summary': '等回踩中枢下沿',
        'opportunities': [
          {
            'grade_label': '观察',
            'title': '中枢下沿强势底分型',
            'trigger': 11.90,
            'stop': 11.55,
            'target': 13.10,
            'level': '日线笔',
            'invalidation': '收盘跌破 11.55',
          },
        ],
      },
    };

    test('只给 verdict/notes 时被采纳，数据原样保留', () {
      final c = ReportCard.fromTool(
        toolCard,
        override: {
          'verdict': '盘整未选择方向，等回踩',
          'notes': ['消息面与结构方向相反', '基本面缺最近一期财报'],
        },
      );
      expect(c.notesRejected, isFalse);
      expect(c.verdict, '盘整未选择方向，等回踩');
      expect(c.notes.length, 2);
      // 数据字段没有被覆盖
      expect(c.price, 12.34);
      expect(c.structure!.box, '红[388-486] ZG=13.10 ZD=11.80');
      expect(c.plan!.stop, 11.55);
    });

    test('模型改写 price → 整份 override 作废，数据保持工具原值', () {
      final c = ReportCard.fromTool(toolCard, override: {'price': 99.99, 'verdict': '要涨了'});
      expect(c.notesRejected, isTrue);
      expect(c.price, 12.34);
      expect(c.verdict, isNull, reason: '作废是整份作废，连 verdict 也不采纳');
    });

    test('模型改写嵌套数据（structure/plan/layers）同样作废', () {
      for (final bad in [
        {
          'structure': {'box': 'ZG=20 ZD=19'},
        },
        {
          'plan': {'summary': '满仓'},
        },
        {'levels': <String, dynamic>{}},
        {'layers': <dynamic>[]},
        {'news': <String, dynamic>{}},
        {'symbol': '000001'},
        {'as_of': '1999-01-01'},
      ]) {
        final c = ReportCard.fromTool(toolCard, override: bad);
        expect(c.notesRejected, isTrue, reason: '$bad 应被判为越权');
        expect(c.price, 12.34);
        expect(c.structure!.box, contains('ZG=13.10'));
      }
    });

    test('notes 超过 3 条被截断；重复项被去掉', () {
      final c = ReportCard.fromTool(
        toolCard,
        override: {
          'notes': ['A', 'A', 'B', 'C', 'D', 'E'],
        },
      );
      expect(c.notes, ['A', 'B', 'C']);
    });

    test('notes 传成单个字符串时当成一条', () {
      final c = ReportCard.fromTool(toolCard, override: {'notes': '只此一条'});
      expect(c.notes, ['只此一条']);
    });

    test('verdict 换行被压成一行', () {
      final c = ReportCard.fromTool(toolCard, override: {'verdict': '中枢内\n\n等回踩'});
      expect(c.verdict, '中枢内 等回踩');
    });

    test('verdict 过长被截断并加省略号', () {
      final long = List.filled(200, '这').join();
      final c = ReportCard.fromTool(toolCard, override: {'verdict': long});
      expect(c.verdict!.length, maxVerdictChars + 1);
      expect(c.verdict!.endsWith('…'), isTrue);
    });

    test('modelMayOverride=false 时忽略 override', () {
      final c = ReportCard.fromTool(toolCard, override: {'verdict': '不该出现'}, modelMayOverride: false);
      expect(c.verdict, isNull);
      expect(c.notesRejected, isFalse);
    });
  });

  group('从 BuyingPlan / Levels / News 的真源 JSON 直读', () {
    test('BuyPlan.toJson 的 opportunities 取第一条，且带级别与失效条件', () {
      final plan = PlanSlot.fromPlanJson({
        'summary': '有一只可买',
        'opportunities': [
          {
            'grade': 'buy',
            'grade_label': '可买',
            'title': '三买 + 强势底分型',
            'trigger': 11.9,
            'stop': 11.55,
            'target': 13.1,
            'level': '本级别',
            'invalidation': '收盘跌破 11.55',
            'chase': false,
          },
          {'grade': 'watch', 'grade_label': '观察', 'title': '第二条不该上卡'},
        ],
      });
      expect(plan!.grade, '可买');
      expect(plan.level, '本级别');
      expect(plan.invalidation, '收盘跌破 11.55');
      expect(plan.title, isNot('第二条不该上卡'));
    });

    test('BuyPlan 为空时不生成计划槽位', () {
      expect(PlanSlot.fromPlanJson({'summary': null, 'opportunities': <dynamic>[]}), isNull);
    });

    test('消息面三栏保序，空栏不出现', () {
      final n = NewsSlot.fromJson({
        'verdict': '在发酵',
        'direction': '机器人',
        'support': ['工信部发文（次日 +3.2%）'],
        'against': <String>[],
        'pending': <String>[],
      });
      final j = n.toJson();
      expect(j.containsKey('against'), isFalse);
      expect(j.containsKey('pending'), isFalse);
      expect(j['support'], hasLength(1));
    });

    test('没有任何消息时不出现消息块', () {
      final c = ReportCard.fromTool({
        'news': {'support': <String>[], 'against': <String>[], 'pending': <String>[]},
      });
      expect(c.news, isNull);
      expect(c.isEmpty, isTrue);
    });
  });

  group('组装器：只搬运上游 JSON，不重算', () {
    Map<String, dynamic> detail() => {
      'symbol': '600000',
      'name': '浦发银行',
      'period': 'day',
      'data': {'source': '腾讯', 'as_of': '2026-12-05'},
      'last': {'close': 12.34, 'is_intraday': false},
      'structure_type': '盘整',
      'position': '中枢内',
      'boxes': [
        {'tag': '红', 'start': 388, 'end': 486, 'zg': 183.86, 'zd': 158.95, 'level': '本级别', 'height': 24.91},
        {'tag': '绿', 'start': 500, 'end': 560, 'zg': 13.10, 'zd': 11.80, 'level': '线段级别'},
      ],
      'divergences': [
        {'label': '顶背驰', 'price': 13.2, 'level': '盘整', 'strength': 0.23},
      ],
      'points': [
        {'kind': '三买', 'price': 11.95, 'confirmed': true},
        {'kind': '二买', 'price': 11.60, 'confirmed': false},
      ],
    };

    test('标头取 last.close 与 data.as_of，不改精度', () {
      final c = ReportCardAssembler.fromDetail(detail: detail());
      expect(c.symbol, '600000');
      expect(c.price, 12.34);
      expect(c.asOf, '2026-12-05');
      expect(c.source, '腾讯');
    });

    test('结构块取最后一个中枢，带级别与跨度', () {
      final c = ReportCardAssembler.fromDetail(detail: detail());
      final s = c.structure!;
      expect(s.structureType, '盘整');
      expect(s.position, '中枢内');
      expect(s.box, '绿[500-560] ZG=13.10 ZD=11.80（线段级别，跨度 60 根）');
    });

    test('背驰与买卖点取最后一条，未确认要标出来', () {
      final c = ReportCardAssembler.fromDetail(detail: detail());
      expect(c.structure!.divergence, '顶背驰 13.20（盘整，力度 0.23）');
      expect(c.structure!.point, '二买 11.60（未确认）');
    });

    test('没有中枢/背驰/买卖点时对应字段为 null，不出空串', () {
      final c = ReportCardAssembler.fromDetail(detail: {'structure_type': '无中枢', 'boxes': <dynamic>[]});
      expect(c.structure!.box, isNull);
      expect(c.structure!.divergence, isNull);
      expect(c.structure!.point, isNull);
      expect(c.structure!.structureType, '无中枢');
    });

    test('价位块读 PriceLevelSheet 的合并位，无价位的脏行丢弃', () {
      final c = ReportCardAssembler.fromDetail(
        detail: detail(),
        priceLevels: {
          'last_price': 12.34,
          'resistances': [
            {'price': 13.1, 'kind_label': '压力', 'basis': '中枢：绿[500-560] ZG', 'strong': true},
            {'kind_label': '压力', 'basis': '没有价格的脏行'},
          ],
          'supports': [
            {'price': 11.8, 'kind_label': '支撑', 'basis': '均线：MA60'},
          ],
        },
      );
      expect(c.levels!.resistances.length, 1);
      expect(c.levels!.resistances.single.strong, isTrue);
      expect(c.levels!.supports.single.basis, '均线：MA60');
    });

    test('六层矩阵的层原样搬运，空层丢弃', () {
      final c = ReportCardAssembler.fromDetail(
        detail: detail(),
        layers: [
          {
            'layer': 'market',
            'label': '市场',
            'facts': ['两市成交额 18300 亿'],
            'as_of': '2026-12-05',
          },
          {'layer': 'sector', 'label': '板块', 'facts': <String>[]},
        ],
      );
      expect(c.layers.length, 1);
      expect(c.layers.single.label, '市场');
    });

    test('plan 走 BuyPlan JSON，取第一条机会', () {
      final c = ReportCardAssembler.fromDetail(
        detail: detail(),
        plan: {
          'summary': '等回踩中枢下沿',
          'opportunities': [
            {
              'grade_label': '观察',
              'title': '中枢下沿强势底分型',
              'trigger': 11.90,
              'stop': 11.55,
              'target': 13.10,
              'level': '日线笔',
              'invalidation': '收盘跌破 11.55',
              'chase': true,
            },
          ],
        },
      );
      expect(c.plan!.grade, '观察');
      expect(c.plan!.stop, 11.55);
      expect(c.plan!.chase, isTrue);
    });

    test('只有标头没有槽位时仍是空卡', () {
      final c = ReportCardAssembler.fromDetail(
        detail: {
          'symbol': '600000',
          'last': {'close': 12.34},
        },
      );
      expect(c.isEmpty, isTrue);
    });
  });

  group('计划槽位的两种形态', () {
    test('扁平卡片 JSON（无 opportunities）也能读到档位与价位', () {
      final c = ReportCard.fromTool({
        'symbol': '600000',
        'plan': {
          'summary': '等回踩中枢下沿',
          'grade': '观察',
          'title': '中枢下沿强势底分型',
          'trigger': 11.9,
          'stop': 11.55,
          'level': '日线笔',
          'invalidation': '收盘跌破 11.55',
        },
      });
      expect(c.plan!.grade, '观察');
      expect(c.plan!.title, '中枢下沿强势底分型');
      expect(c.plan!.stop, 11.55);
    });

    test('嵌套 opportunities 优先，扁平字段补空缺', () {
      final c = ReportCard.fromTool({
        'symbol': '600000',
        'plan': {
          'summary': '有一只可买',
          'level': '本级别',
          'opportunities': [
            {'grade_label': '可买', 'title': '三买', 'trigger': 11.9, 'stop': 11.55},
          ],
        },
      });
      expect(c.plan!.grade, '可买');
      expect(c.plan!.title, '三买');
      // 嵌套里没有 level，用扁平的
      expect(c.plan!.level, '本级别');
    });

    test('两者都为空时不生成计划槽位', () {
      final c = ReportCard.fromTool({'symbol': '600000', 'plan': <String, dynamic>{}});
      expect(c.plan, isNull);
    });
  });
}
