import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/ui/chat/structured_report.dart';

/// 四段式解析的回归测试。
///
/// 这个解析器最容易出的两种错，测试里各守一条：
///  1. **把普通回复误判成四段**——正文里恰好出现「风险」两个字，
///     被当成标题切开，结果是好好的段落被撕成几块。
///  2. **认不出模型真实的写法**——它可能用 `##`、`**`、`1.` 或直接「结论：」。
void main() {
  group('认得出模型的各种写法', () {
    test('Markdown 二级标题', () {
      final r = parseStructuredReport('''
## 结论
日线处于中枢上沿震荡。

## 图表证据
2026-11-18 收 74.1，中枢 ZG 71.74。

## 关键位置
压力 76.2，支撑 71.7。

## 条件与风险
跌破 71.7 则日线笔结构失效。
''');
      expect(r, isNotNull);
      expect(r!.length, 4);
      expect(r[0].kind, ReportSectionKind.conclusion);
      expect(r[1].kind, ReportSectionKind.evidence);
      expect(r[2].kind, ReportSectionKind.levels);
      expect(r[3].kind, ReportSectionKind.risks);
    });

    test('星号包裹的标题', () {
      final r = parseStructuredReport('''
**结论**
偏多。

**证据**
三买成立。

**风险**
跌破 12.34 失效。
''');
      expect(r, isNotNull);
      expect(r!.length, 3);
      expect(r[1].kind, ReportSectionKind.evidence);
    });

    test('数字编号 + 冒号', () {
      final r = parseStructuredReport('''
1. 结论：
偏多。

2. 关键位置：
支撑 10.5。

3. 失效条件：
跌破 9.8。
''');
      expect(r, isNotNull);
      expect(r!.length, 3);
    });

    test('标题前的开场白并入结论', () {
      final r = parseStructuredReport('''
先说一句：这只是我的判断，不是建议。

## 结论
日线偏多。

## 图表证据
有三买。

## 风险
跌破 60 日线失效。
''');
      expect(r, isNotNull);
      expect(r![0].kind, ReportSectionKind.conclusion);
      expect(r[0].body, contains('先说一句'));
      expect(r[0].body, contains('日线偏多'));
    });
  });

  group('不该误判的情况', () {
    test('普通段落原样返回 null', () {
      final r = parseStructuredReport('''
这只股票今天涨了 3.2%。

成交量比昨天放大不少，但还没有到要警惕的程度。
''');
      expect(r, isNull);
    });

    test('只出现一两个关键词不当成四段', () {
      final r = parseStructuredReport('''
## 结论
偏多。

正文里顺便提一句风险：如果放量下跌就要小心。
''');
      // 只认出 1 段，不足 _minSections，应返回 null
      expect(r, isNull);
    });

    test('正文句子以「风险」开头但很长，不算标题', () {
      final r = parseStructuredReport('''
## 结论
偏多。

## 证据
三买成立。

## 风险
风险在于如果这里出现放量长上影并且次日跌穿中枢下沿那么整个结构就作废了需要重新看。
''');
      // 第三段的标题是「风险」，正文很长但标题本身很短，应该认出 3 段
      expect(r, isNotNull);
      expect(r!.length, 3);
    });

    test('空文本返回 null', () {
      expect(parseStructuredReport(''), isNull);
      expect(parseStructuredReport('   \n  '), isNull);
    });
  });

  group('小节内容', () {
    test('「数据来源」不当成小标题，会并进上一段正文', () {
      final r = parseStructuredReport('''
## 结论
偏多。

## 数据来源
腾讯，前复权。

## 关键位置
76.2。

## 风险
跌破失效。
''');
      expect(r, isNotNull);
      expect(r!.length, 3);
      // 「数据来源」被并入结论的正文，没有单独成段
      expect(r[0].body, contains('数据来源'));
      expect(r[0].body, contains('腾讯，前复权'));
    });

    test('标题保留模型自己的措辞', () {
      final r = parseStructuredReport('''
## 结论
偏多。

## 关键价位
76.2。

## 失效条件
跌破 71.7。
''');
      expect(r, isNotNull);
      expect(r!.any((s) => s.title == '关键价位'), isTrue);
      expect(r.any((s) => s.title == '失效条件'), isTrue);
    });
  });

  group('条件与风险的四个子项', () {
    test('标准写法：四个子项都能拆出来', () {
      final r = parseStructuredReport('''
## 结论
交易区间内偏多。

## 图表证据
日线 2026-11-18 收 74.1，中枢 ZG 71.74。

## 关键位置
压力 71.74，支撑 62.24。

## 条件与风险
成立条件：收盘站回 71.74 上方且次日有跟进。
失效条件：跌破 62.24 则日线笔结构失效。
删除条件：放量跌破 68.5 则区间假设不成立，整个计划作废。
不交易条件：区间中部，风险回报不清。
''');
      expect(r, isNotNull);
      final risk = r!.firstWhere((s) => s.kind == ReportSectionKind.risks);
      expect(risk.hasItems, isTrue);
      expect(risk.items.length, 4);
      expect(risk.items[0].kind, RiskSubKind.setup);
      expect(risk.items[1].kind, RiskSubKind.invalidate);
      expect(risk.items[2].kind, RiskSubKind.delete);
      expect(risk.items[3].kind, RiskSubKind.noTrade);
      expect(risk.items[2].text, contains('68.5'));
      expect(risk.items[3].text, contains('区间中部'));
    });

    test('带列表前缀与星号也能认', () {
      final r = parseStructuredReport('''
## 结论
偏多。

## 证据
三买成立。

## 条件与风险
- **成立条件**：站上 71.74。
- 失效条件：跌破 62.24。
* 删除条件：放量破 68.5。
''');
      expect(r, isNotNull);
      final risk = r!.firstWhere((s) => s.kind == ReportSectionKind.risks);
      expect(risk.items.length, 3);
      expect(risk.items.first.kind, RiskSubKind.setup);
      expect(risk.items.first.text, contains('71.74'));
    });

    test('模型没按子项写 → items 为空，正文原样保留', () {
      final r = parseStructuredReport('''
## 结论
偏多。

## 证据
三买成立。

## 条件与风险
注意风险，跌破 62 就要小心。
''');
      expect(r, isNotNull);
      final risk = r!.firstWhere((s) => s.kind == ReportSectionKind.risks);
      // 一个子项都认不出：不猜，交给原正文渲染
      expect(risk.hasItems, isFalse);
      expect(risk.body, contains('跌破 62'));
    });

    test('子项内容为空时不收录（避免空行）', () {
      final r = parseStructuredReport('''
## 结论
偏多。

## 证据
三买成立。

## 条件与风险
成立条件：
失效条件：跌破 62.24。
删除条件：破 68.5。
''');
      expect(r, isNotNull);
      final risk = r!.firstWhere((s) => s.kind == ReportSectionKind.risks);
      // 「成立条件：」后面没内容，不应收录
      expect(risk.items.length, 2);
      expect(risk.items.first.kind, RiskSubKind.invalidate);
    });

    test('非 risks 段不受子项解析影响', () {
      final r = parseStructuredReport('''
## 结论
成立条件：这句话出现在结论段，不应被拆成子项。

## 证据
三买成立。

## 条件与风险
失效条件：跌破 62.24。
''');
      expect(r, isNotNull);
      expect(r![0].items, isEmpty);
    });
  });

  group('完整性检查：缺价格行为', () {
    test('只写缠论 → 报缺价格行为', () {
      final r = parseStructuredReport('''
## 结论
日线三买成立。

## 图表证据
缠论：中枢 62.24~71.74，2026-11-18 三买 @71.9。

## 关键位置
压力 71.74，支撑 62.24。

## 条件与风险
成立条件：站回 71.74。
失效条件：跌破 62.24。
删除条件：放量破 68.5。
不交易条件：区间中部。
''');
      expect(r, isNotNull);
      final gaps = checkReportGaps(r!);
      expect(gaps.missingPriceAction, isTrue);
      expect(gaps.hint, contains('没有价格行为'));
    });

    test('缠论 + 价格行为 → 不缺', () {
      final r = parseStructuredReport('''
## 结论
交易区间内偏多。

## 图表证据
缠论：日线中枢 62.24~71.74。
价格行为：12-02 向上突破后无跟进。

## 关键位置
压力 71.74。

## 条件与风险
成立条件：站回 71.74。
失效条件：跌破 62.24。
删除条件：放量破 68.5。
不交易条件：区间中部。
''');
      expect(r, isNotNull);
      expect(checkReportGaps(r!).missingPriceAction, isFalse);
    });

    test('用「内包柱」这类术语也算写了价格行为', () {
      final r = parseStructuredReport('''
## 结论
日线三买成立。

## 图表证据
缠论：中枢 62.24~71.74。
最近 K 线：内包柱，实体 35%。

## 关键位置
压力 71.74。

## 条件与风险
成立条件：站回 71.74。
失效条件：跌破 62.24。
删除条件：放量破 68.5。
不交易条件：区间中部。
''');
      expect(r, isNotNull);
      expect(checkReportGaps(r!).missingPriceAction, isFalse);
    });

    test('没有缠论内容 → 不要求价格行为（事实类问题）', () {
      final r = parseStructuredReport('''
## 结论
这只票代码是 300274。

## 图表证据
来自腾讯行情。

## 关键位置
无。
''');
      expect(r, isNotNull);
      // 没有缠论关键词，不该被要求写价格行为
      expect(checkReportGaps(r!).missingPriceAction, isFalse);
    });

    test('「中枢区间」「下降趋势」不算价格行为（避免误判通过）', () {
      final r = parseStructuredReport('''
## 结论
偏空。

## 图表证据
缠论：中枢区间 62~71，下降趋势中。

## 关键位置
压力 71。

## 条件与风险
成立条件：站回 71。
失效条件：跌破 62。
删除条件：放量破 60。
不交易条件：中部。
''');
      expect(r, isNotNull);
      expect(checkReportGaps(r!).missingPriceAction, isTrue,
          reason: '「区间」「趋势」是缠论自己的话术，不能算价格行为证据');
    });

    test('空报告不报警', () {
      expect(checkReportGaps(const []).isEmpty, isTrue);
    });
  });
}
