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
}
