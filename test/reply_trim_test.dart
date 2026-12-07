import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/chat/reply_trim.dart';

/// 正文收缩的回归测试。
///
/// 守两条：
///  1. **没有卡片时一个字都不能删**——那是用户唯一的信息来源
///  2. 有卡片时只留结论，且原结论必须还在（不能把结论本身裁掉）
void main() {
  const longBody = '''## 结论
盘整未选择方向，等回踩中枢下沿。

## 图表证据
日线处于中枢内部，ZG 13.10，ZD 11.80。最近一笔向下，力度相比上一笔衰减。
2026-11-18 出现底分型，右K收盘 11.62 高于左K最高 11.58。

## 关键位置
压力 13.10（中枢上沿），支撑 11.80（中枢下沿）、11.55（MA60）。

## 条件与风险
成立条件：站上 11.90 并放量。
失效条件：收盘跌破 11.55。''';

  group('没有卡片时原样返回', () {
    test('长文也不动', () {
      final r = trimReplyForCard(longBody, hasCard: false);
      expect(r.text, longBody);
      expect(r.dropped, isEmpty);
      expect(r.trimmed, isFalse);
    });

    test('空文本不崩', () {
      final r = trimReplyForCard('', hasCard: false);
      expect(r.text, '');
      expect(r.trimmed, isFalse);
    });
  });

  group('有卡片时只留结论', () {
    test('Markdown 二级标题「结论」之后的内容保留', () {
      final r = trimReplyForCard(longBody, hasCard: true);
      expect(r.trimmed, isTrue);
      expect(r.text, contains('盘整未选择方向'));
      expect(r.text, isNot(contains('ZG 13.10')));
      expect(r.text, isNot(contains('MA60')));
      expect(r.dropped, contains('结论'));
    });

    test('星号标题也认', () {
      final r = trimReplyForCard('''**结论**
中枢下沿获支撑，等回踩确认。

**证据**
三买成立，ZG 13.10。''', hasCard: true);
      expect(r.text, '中枢下沿获支撑，等回踩确认。');
      expect(r.trimmed, isTrue);
    });

    test('【结论】方括号标记也认', () {
      final r = trimReplyForCard('''【结论】
等回踩中枢下沿，不追高。

【证据】
现价 12.34，中枢内。''', hasCard: true);
      expect(r.text, '等回踩中枢下沿，不追高。');
    });

    test('「结论：」同行写法也认', () {
      final r = trimReplyForCard('''结论：中枢内震荡，等回踩。
补充说明一大堆，关于均线排列、量能变化、消息面发酵、基本面估值等等。''', hasCard: true);
      expect(r.text, startsWith('中枢内震荡'));
    });

    test('一句话回复没有结论标记 → 原样返回，不删字', () {
      const short = '盘整未选择方向，等回踩 11.80。';
      final r = trimReplyForCard(short, hasCard: true);
      expect(r.text, short);
      expect(r.trimmed, isFalse);
    });

    test('短的但带结论标记 → 仍然只留结论（短不等于已是结论）', () {
      const short = '**结论**\n中枢下沿获支撑。\n\n**证据**\nZG 13.10。';
      final r = trimReplyForCard(short, hasCard: true);
      expect(r.text, '中枢下沿获支撑。');
      expect(r.trimmed, isTrue);
    });

    test('结论区本身过长时截断并加省略号', () {
      final huge = '## 结论\n${List.filled(400, '这').join()}';
      final r = trimReplyForCard(huge, hasCard: true);
      expect(r.text.length, maxConclusionChars + 1);
      expect(r.text.endsWith('…'), isTrue);
    });
  });

  group('找不到结论标记时不擅自删字', () {
    test('长文但没有结论标题 → 原样返回，dropped 为空', () {
      final noMarker = List.filled(60, '这只股票今天走势很复杂，需要结合多个维度综合判断。').join();
      final r = trimReplyForCard(noMarker, hasCard: true);
      expect(r.text, noMarker.trim());
      expect(r.trimmed, isFalse);
    });

    test('结论标题下面是空的 → 不采纳，原样返回', () {
      final r = trimReplyForCard('## 结论\n\n\n${List.filled(40, '别的内容。').join()}', hasCard: true);
      expect(r.trimmed, isFalse);
    });
  });
}
