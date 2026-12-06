import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/research_note.dart';

/// 个股研究档案的回归测试。
///
/// 这个模块的核心不是「存」，而是「比」。测试重点：
///  1. diff 能正确区分 强化 / 削弱 / 触发 / 新增不确定性 / 无变化
///  2. 条件触发检查按**收盘价**判定，不用盘中价
///  3. 无变化时明确说「无实质变化」，不假装有内容
///  4. 档案里**不存 AI 结论**——这是设计红线
void main() {
  ResearchNote note({
    String structure = '盘整',
    String position = '中枢内',
    double? close = 68.0,
    List<NoteBox> boxes = const [],
    List<NotePoint> points = const [],
    List<NoteOpportunity> opportunities = const [],
    String analyzedAt = '2026-12-05T10:00:00',
    String dataAsOf = '2026-12-05',
  }) => ResearchNote(
    symbol: 'sz300274',
    name: '阳光电源',
    period: 'day',
    analyzedAt: analyzedAt,
    dataAsOf: dataAsOf,
    close: close,
    structureType: structure,
    position: position,
    boxes: boxes,
    points: points,
    opportunities: opportunities,
  );

  NoteBox box(double zg, double zd) =>
      NoteBox(zg: zg, zd: zd, startDate: '2026-10-01', endDate: '2026-11-30', level: '本级别');

  NotePoint point(String kind, String date, double price) =>
      NotePoint(kind: kind, date: date, price: price, confirmed: true);

  NoteOpportunity opp(String title, double trigger, double stop, double target) => NoteOpportunity(
    title: title,
    trigger: trigger,
    stop: stop,
    target: target,
    level: '本级别中枢',
    invalidation: '跌破 $stop 则日线笔结构失效',
  );

  group('序列化', () {
    test('toJson / fromJson 往返不丢字段', () {
      final n = note(
        boxes: [box(71.74, 62.24)],
        points: [point('三买', '2026-11-18', 71.9)],
        opportunities: [opp('三买+强势底分型', 71.9, 62.24, 80.0)],
      );
      final back = ResearchNote.fromJson(n.toJson());
      expect(back, isNotNull);
      expect(back!.symbol, 'sz300274');
      expect(back.structureType, '盘整');
      expect(back.close, closeTo(68.0, 0.01));
      expect(back.boxes.length, 1);
      expect(back.boxes.first.zg, closeTo(71.74, 0.01));
      expect(back.points.first.kind, '三买');
      expect(back.opportunities.first.trigger, closeTo(71.9, 0.01));
    });

    test('缺关键字段返回 null，不造半条档案', () {
      expect(ResearchNote.fromJson({'name': 'x'}), isNull, reason: '没有 symbol');
      expect(ResearchNote.fromJson({'symbol': 'sz1', 'name': 'x'}), isNull, reason: '没有 data_as_of');
      expect(ResearchNote.fromJson(null), isNull);
      expect(ResearchNote.fromJson('不是 map'), isNull);
    });

    test('单条脏数据不影响其他条', () {
      // 模拟 JSONL 里有一行坏掉
      expect(ResearchNote.fromJson({'symbol': '', 'data_as_of': '2026-12-05'}), isNull);
    });
  });

  group('diff：结构变化', () {
    test('盘整 → 趋势 判为强化', () {
      final d = ResearchStore.diff(
        note(structure: '盘整', position: '中枢内', boxes: [box(71.74, 62.24)]),
        note(structure: '趋势', position: '中枢上方', boxes: [box(71.74, 62.24)]),
      );
      expect(d.strengthened.any((s) => s.contains('盘整 → 趋势')), isTrue);
    });

    test('趋势 → 盘整 判为削弱', () {
      final d = ResearchStore.diff(
        note(structure: '趋势', position: '中枢上方', boxes: [box(71.74, 62.24)]),
        note(structure: '盘整', position: '中枢内', boxes: [box(71.74, 62.24)]),
      );
      expect(d.weakened.any((s) => s.contains('趋势 → 盘整')), isTrue);
    });

    test('结构不变记为未变', () {
      final d = ResearchStore.diff(
        note(structure: '盘整', boxes: [box(71.74, 62.24)]),
        note(structure: '盘整', boxes: [box(71.74, 62.24)]),
      );
      expect(d.unchanged.any((s) => s.contains('走势类型仍是盘整')), isTrue);
    });
  });

  group('diff：位置变化', () {
    test('中枢内 → 中枢上方 判为强化（向上突破）', () {
      final d = ResearchStore.diff(
        note(position: '中枢内', boxes: [box(71.74, 62.24)]),
        note(position: '中枢上方', boxes: [box(71.74, 62.24)]),
      );
      expect(d.strengthened.any((s) => s.contains('向上突破')), isTrue);
    });

    test('中枢上方 → 中枢内 判为削弱（跌回中枢）', () {
      final d = ResearchStore.diff(
        note(position: '中枢上方', boxes: [box(71.74, 62.24)]),
        note(position: '中枢内', boxes: [box(71.74, 62.24)]),
      );
      expect(d.weakened.any((s) => s.contains('跌回中枢')), isTrue);
    });

    test('跌到中枢下方 判为削弱', () {
      final d = ResearchStore.diff(
        note(position: '中枢内', boxes: [box(71.74, 62.24)]),
        note(position: '中枢下方', boxes: [box(71.74, 62.24)]),
      );
      expect(d.weakened.any((s) => s.contains('跌破中枢')), isTrue);
    });
  });

  group('diff：中枢与买卖点', () {
    test('中枢未变 → 未变项', () {
      final d = ResearchStore.diff(note(boxes: [box(71.74, 62.24)]), note(boxes: [box(71.74, 62.24)]));
      expect(d.unchanged.any((s) => s.contains('未变')), isTrue);
    });

    test('中枢区间变了 → 新增不确定性', () {
      final d = ResearchStore.diff(note(boxes: [box(71.74, 62.24)]), note(boxes: [box(75.00, 65.00)]));
      expect(d.newUncertainty.any((s) => s.contains('最后中枢变了')), isTrue);
    });

    test('新增买卖点 → 强化', () {
      final d = ResearchStore.diff(
        note(points: [point('三买', '2026-11-18', 71.9)]),
        note(points: [point('三买', '2026-11-18', 71.9), point('二买', '2026-12-03', 68.0)]),
      );
      expect(d.strengthened.any((s) => s.contains('新增买卖点')), isTrue);
    });

    test('买卖点从列表消失 → 削弱', () {
      final d = ResearchStore.diff(note(points: [point('三买', '2026-11-18', 71.9)]), note(points: const []));
      expect(d.weakened.any((s) => s.contains('已不在最近列表')), isTrue);
    });
  });

  group('diff：条件触发（最关键）', () {
    test('收盘价站上触发价 → 【成立】', () {
      final d = ResearchStore.diff(
        note(close: 68.0, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
        note(close: 73.0, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
      );
      expect(d.triggered.any((s) => s.startsWith('【成立】')), isTrue);
    });

    test('收盘价跌破失效价 → 【失效】', () {
      final d = ResearchStore.diff(
        note(close: 68.0, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
        note(close: 61.0, opportunities: const []),
      );
      expect(d.triggered.any((s) => s.startsWith('【失效】')), isTrue);
    });

    test('收盘价达到目标 → 【达标】', () {
      final d = ResearchStore.diff(
        note(close: 68.0, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
        note(close: 81.0, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
      );
      expect(d.triggered.any((s) => s.startsWith('【达标】')), isTrue);
    });

    test('仍在区间内 → 未触发（不误报）', () {
      final d = ResearchStore.diff(
        note(close: 68.0, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
        note(close: 69.0, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
      );
      expect(d.triggered, isEmpty);
      expect(d.unchanged.any((s) => s.contains('未触发')), isTrue);
    });

    test('没有收盘价时不检查条件，并说明原因', () {
      final d = ResearchStore.diff(
        note(close: 68.0, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
        note(close: null, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
      );
      expect(d.triggered, isEmpty);
      expect(d.newUncertainty.any((s) => s.contains('无法检查条件')), isTrue);
    });

    test('上次无机会、本次有 → 强化', () {
      final d = ResearchStore.diff(
        note(close: 68.0, opportunities: const []),
        note(close: 68.0, opportunities: [opp('三买', 71.9, 62.24, 80.0)]),
      );
      expect(d.strengthened.any((s) => s.contains('新的买入机会')), isTrue);
    });
  });

  group('无变化与渲染', () {
    test('两次完全相同 → hasChange 为 false', () {
      final n = note(boxes: [box(71.74, 62.24)], points: [point('三买', '2026-11-18', 71.9)]);
      final d = ResearchStore.diff(n, n);
      expect(d.hasChange, isFalse);
      expect(d.triggered, isEmpty);
    });

    test('无变化时渲染文本明说「无实质变化」', () {
      final n = note(boxes: [box(71.74, 62.24)]);
      final text = renderNoteDiff(ResearchStore.diff(n, n));
      expect(text, contains('无实质变化'));
    });

    test('有变化时渲染五类分区', () {
      final d = ResearchStore.diff(
        note(
          close: 68.0,
          structure: '盘整',
          position: '中枢内',
          boxes: [box(71.74, 62.24)],
          opportunities: [opp('三买', 71.9, 62.24, 80.0)],
        ),
        note(
          close: 73.0,
          structure: '趋势',
          position: '中枢上方',
          boxes: [box(71.74, 62.24)],
          opportunities: [opp('三买', 71.9, 62.24, 80.0)],
        ),
      );
      final text = renderNoteDiff(d);
      expect(text, contains('【与上次比较】'));
      expect(text, contains('已触发'));
      expect(text, contains('强化原逻辑'));
      expect(text, contains('不是买卖建议'));
    });
  });

  group('设计红线：不存 AI 结论', () {
    test('档案字段里没有任何「判断/建议/结论」类字段', () {
      final n = note();
      final j = n.toJson();
      // 允许的键（事实）
      const allowed = {
        'symbol',
        'name',
        'period',
        'analyzed_at',
        'data_as_of',
        'close',
        'structure',
        'position',
        'boxes',
        'points',
        'opportunities',
        'source',
        'note',
      };
      for (final k in j.keys) {
        expect(allowed.contains(k), isTrue, reason: '出现了计划外的字段「$k」，档案只该存事实');
      }
      // 明确不该有的
      expect(j.containsKey('judgment'), isFalse);
      expect(j.containsKey('advice'), isFalse);
      expect(j.containsKey('conclusion'), isFalse);
    });
  });
}
