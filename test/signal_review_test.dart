import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/chan_analysis.dart';
import 'package:mewhub/stock/chanlun.dart';
import 'package:mewhub/stock/signal_review.dart';

/// 历史信号事后检验的回归测试。
///
/// 守三条纪律：
///  1. 未来根数不够的整条不输出（缺失即沉默）
///  2. 只描述已经发生的事，不给预测
///  3. 不修改任何判定
void main() {
  // 单调上涨的假 K 线：最高价、收盘价都随时间变高，方便断言「之后涨了多少」。
  List<Bar> bars(int n) => [
    for (var i = 0; i < n; i++)
      Bar(
        10 + i * 0.1,
        10.2 + i * 0.1,
        9.8 + i * 0.1,
        10 + i * 0.1,
        v: 1000,
        t: '2026-11-01',
      ),
  ];

  ChanBox box() => ChanBox(tag: '红', s: 0, e: 5, zg: 11, zd: 9, mid: 10);

  test('未来根数不够：整条跳过', () {
    final b = bars(30);
    final p = TradePoint(idx: 20, kind: '三买', price: 10, box: box());
    // 20 + 20 = 40 > 29，未来还没走完
    expect(SignalReview.review(b, [p]), isEmpty);
  });

  test('走完了就给出最高/最低/收盘，全部是相对信号价的百分比', () {
    final b = bars(60);
    final p = TradePoint(idx: 10, kind: '三买', price: 10, box: box());
    final list = SignalReview.review(b, [p]);
    expect(list.length, 1);
    final o = list.single;
    expect(o.holdBars, 20);
    expect(o.maxPct, greaterThan(0));
    expect(o.endPct, greaterThan(0));
    expect(o.endDate, isNotEmpty);
  });

  test('只取最近的几条，且按时间倒序', () {
    final b = bars(120);
    final ps = [
      TradePoint(idx: 10, kind: '三买', price: 10, box: box()),
      TradePoint(idx: 50, kind: '二买', price: 10, box: box()),
      TradePoint(idx: 90, kind: '一买', price: 10, box: box()),
    ];
    final list = SignalReview.review(b, ps, holdBars: 10, limit: 2);
    expect(list.length, 2);
    expect(list.first.idx, 90);
    expect(list.last.idx, 50);
  });

  test('渲染为空时返回空串，不输出空标题', () {
    expect(SignalReview.render(const []), '');
  });

  test('渲染文本里带「不是信号」的免责说明', () {
    final b = bars(60);
    final p = TradePoint(idx: 10, kind: '三买', price: 10, box: box());
    final text = SignalReview.render(SignalReview.review(b, [p]));
    expect(text, contains('不是信号'));
    expect(text, contains('三买'));
  });
}
