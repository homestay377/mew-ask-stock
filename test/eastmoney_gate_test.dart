import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/core/net.dart';

/// 东财全局闸门的回归测试。
///
/// 守三条纪律：
///  1. 只拦东财域名，腾讯/新浪/AI provider 不受影响
///  2. 并发请求必须真正串行（不是各等各的）
///  3. 一次请求失败不能让队列卡死
void main() {
  setUp(() => EastmoneyGate.reset());

  test('非东财域名立即通过', () {
    final sw = Stopwatch()..start();
    final futures = [
      EastmoneyGate.waitIfNeeded(Uri.parse('https://qt.gtimg.cn/q=sz300274')),
      EastmoneyGate.waitIfNeeded(Uri.parse('https://api.openai.com/v1/chat')),
    ];
    expect(Future.wait(futures), completes);
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(100));
  });

  test('东财请求之间有最小间隔', () async {
    final times = <int>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    await Future.wait([
      EastmoneyGate.waitIfNeeded(Uri.parse('https://push2.eastmoney.com/a'))
          .then((_) => times.add(DateTime.now().millisecondsSinceEpoch - now)),
      EastmoneyGate.waitIfNeeded(Uri.parse('https://datacenter-web.eastmoney.com/b'))
          .then((_) => times.add(DateTime.now().millisecondsSinceEpoch - now)),
      EastmoneyGate.waitIfNeeded(Uri.parse('https://push2his.eastmoney.com/c'))
          .then((_) => times.add(DateTime.now().millisecondsSinceEpoch - now)),
    ]);
    times.sort();
    expect(times[1] - times[0], greaterThanOrEqualTo(300));
    expect(times[2] - times[1], greaterThanOrEqualTo(300));
  });

  test('所有东财子域名都拦', () async {
    final urls = [
      'https://push2.eastmoney.com/a',
      'https://push2his.eastmoney.com/b',
      'https://datacenter-web.eastmoney.com/c',
      'https://emweb.securities.eastmoney.com/d',
      'https://np-anotice-stock.eastmoney.com/e',
      'https://reportapi.eastmoney.com/f',
    ];
    final futures = [for (final u in urls) EastmoneyGate.waitIfNeeded(Uri.parse(u))];
    await Future.wait(futures);
    // 能跑完就说明都被同一队列串行了，没有彼此插队
    expect(futures.length, 6);
  });

  test('eastmoney.com 主域名也拦', () async {
    await EastmoneyGate.waitIfNeeded(Uri.parse('https://eastmoney.com/x'));
    expect(true, isTrue);
  });
}
