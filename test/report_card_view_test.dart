import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/report_card.dart';
import 'package:mewhub/stock/report_card_view.dart';

/// 报告卡片的渲染测试。
///
/// 这里守的是「**数字真的上屏了**」：卡片不崩不够，用户要能在屏幕上
/// 读到现价、止损位、六层事实。空壳卡片必须被证明是空的。
void main() {
  Future<void> pump(WidgetTester tester, ReportCard card) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: ReportCardView(card: card)),
        ),
      ),
    );
  }

  ReportCard full() => ReportCard.fromTool(
    {
      'symbol': '600000',
      'name': '浦发银行',
      'period': 'day',
      'price': 12.34,
      'change_pct': -1.23,
      'as_of': '2026-12-05',
      'source': '腾讯',
      'structure': {
        'type': '盘整',
        'position': '中枢内',
        'box': '绿[500-560] ZG=13.10 ZD=11.80（线段级别，跨度 60 根）',
        'divergence': '顶背驰 13.20（盘整，力度 0.23）',
        'point': '二买 11.60（未确认）',
      },
      'levels': {
        'last_price': 12.34,
        'resistances': [
          {'price': 13.1, 'label': '压力', 'basis': '中枢：绿 ZG', 'strong': true},
        ],
        'supports': [
          {'price': 11.8, 'label': '支撑', 'basis': '均线：MA60'},
        ],
      },
      'plan': {
        'summary': '等回踩中枢下沿',
        'grade': '观察',
        'grade_label': '观察',
        'title': '中枢下沿强势底分型',
        'trigger': 11.9,
        'stop': 11.55,
        'target': 13.1,
        'level': '日线笔',
        'invalidation': '收盘跌破 11.55',
      },
      'layers': [
        {
          'layer': 'market',
          'label': '市场',
          'facts': ['两市成交额 18300 亿'],
          'as_of': '2026-12-05',
        },
        {
          'layer': 'sector',
          'label': '板块',
          'facts': ['所属板块 银行', '板块内涨停 1 家'],
        },
      ],
      'news': {
        'verdict': '在发酵',
        'direction': '机器人',
        'support': ['工信部发文（次日 +3.2%）'],
        'against': ['定增公告（次日 -1.1%）'],
      },
    },
    override: {
      'verdict': '盘整未选择方向，等回踩',
      'notes': ['消息面与结构方向相反'],
    },
  );

  group('数字上屏', () {
    testWidgets('标头显示名称、代码、现价、涨跌幅、截至日', (tester) async {
      await pump(tester, full());
      expect(find.text('浦发银行'), findsOneWidget);
      expect(find.text('600000'), findsOneWidget);
      expect(find.text('12.34'), findsOneWidget);
      expect(find.text('-1.23%'), findsOneWidget);
      expect(find.textContaining('截至 2026-12-05'), findsOneWidget);
    });

    testWidgets('结构块的走势、中枢、背驰、买卖点都在', (tester) async {
      await pump(tester, full());
      expect(find.textContaining('盘整'), findsWidgets);
      expect(find.textContaining('ZG=13.10'), findsOneWidget);
      expect(find.textContaining('顶背驰'), findsOneWidget);
      expect(find.textContaining('二买 11.60'), findsOneWidget);
    });

    testWidgets('关键价位显示压力与支撑，带依据', (tester) async {
      await pump(tester, full());
      expect(find.text('压力'), findsOneWidget);
      expect(find.text('支撑'), findsOneWidget);
      // 13.10 同时出现在压力位与目标价，两处都该上屏。
      expect(find.text('13.10'), findsWidgets);
      expect(find.text('11.80'), findsOneWidget);
      expect(find.textContaining('中枢：绿 ZG'), findsOneWidget);
    });

    testWidgets('操作建议显示档位、触发、失效、目标与失效条件原文', (tester) async {
      await pump(tester, full());
      expect(find.text('观察'), findsOneWidget);
      expect(find.text('触发'), findsOneWidget);
      expect(find.text('11.90'), findsOneWidget);
      expect(find.text('11.55'), findsOneWidget);
      expect(find.text('13.10'), findsWidgets);
      expect(find.textContaining('收盘跌破 11.55'), findsOneWidget);
    });

    testWidgets('六层逐层显示，事实用分号连起来', (tester) async {
      await pump(tester, full());
      expect(find.text('市场'), findsOneWidget);
      expect(find.text('板块'), findsOneWidget);
      expect(find.textContaining('所属板块 银行；板块内涨停 1 家'), findsOneWidget);
    });

    testWidgets('消息三栏分别显示', (tester) async {
      await pump(tester, full());
      expect(find.text('支持'), findsOneWidget);
      expect(find.text('反对'), findsOneWidget);
      expect(find.textContaining('工信部发文'), findsOneWidget);
      expect(find.textContaining('定增公告'), findsOneWidget);
      expect(find.textContaining('在发酵'), findsOneWidget);
    });

    testWidgets('结论与补充在最下方', (tester) async {
      await pump(tester, full());
      expect(find.text('盘整未选择方向，等回踩'), findsOneWidget);
      expect(find.text('消息面与结构方向相反'), findsOneWidget);
    });
  });

  group('缺什么不画什么', () {
    testWidgets('只有标头时不出现任何块标题', (tester) async {
      await pump(tester, ReportCard.fromTool({'symbol': '600000', 'price': 12.34}));
      expect(find.text('结构'), findsNothing);
      expect(find.text('关键价位'), findsNothing);
      expect(find.text('操作建议'), findsNothing);
      expect(find.text('六层'), findsNothing);
      expect(find.text('消息面'), findsNothing);
    });

    testWidgets('只有压力没有支撑时，支撑那一行不出现', (tester) async {
      await pump(
        tester,
        ReportCard.fromTool({
          'symbol': '600000',
          'levels': {
            'resistances': [
              {'price': 13.1, 'basis': '中枢 ZG'},
            ],
          },
        }),
      );
      expect(find.text('压力'), findsOneWidget);
      expect(find.text('支撑'), findsNothing);
    });

    testWidgets('chase=true 时给出追高提醒', (tester) async {
      await pump(
        tester,
        ReportCard.fromTool({
          'symbol': '600000',
          'plan': {
            'summary': '机会成立',
            'opportunities': [
              {'grade_label': '可买', 'title': '三买', 'trigger': 11.9, 'stop': 11.55, 'chase': true},
            ],
          },
        }),
      );
      expect(find.textContaining('别追'), findsOneWidget);
    });

    testWidgets('notesRejected 时给出中性提示，不报警', (tester) async {
      final c = ReportCard.fromTool(
        {
          'symbol': '600000',
          'price': 12.34,
          'structure': {'type': '盘整'},
        },
        override: {'price': 99.99},
      );
      await pump(tester, c);
      expect(find.textContaining('沿用工具原始数据'), findsOneWidget);
      // 数据仍是原值：没有被模型改写成 99.99
      expect(find.text('99.99'), findsNothing);
    });

    testWidgets('没有 verdict 和 notes 时不画结论分隔线', (tester) async {
      await pump(tester, ReportCard.fromTool({'symbol': '600000', 'price': 12.34}));
      expect(find.text('12.34'), findsOneWidget);
      expect(find.textContaining('盘整'), findsNothing);
    });
  });
}
