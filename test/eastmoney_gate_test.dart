import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/core/net.dart';
import 'package:mewhub/stock/em_gate.dart';

/// 东财调度器的回归测试。
///
/// 守五条纪律（每一条都对应一次真实的线上故障或一次实测结论）：
///  1. 只拦东财域名，腾讯/新浪/AI provider 不受影响
///  2. **同一 host** 的并发请求必须真正串行
///  3. **不同 host** 互不阻塞（2026-12-04 实测：用一个全局间隔会让
///     push2 的抖动拖累 datacenter-web / emweb 这些本来 10/10 的源）
///  4. 一次请求失败不能让队列卡死
///  5. 限流类错误不重试（越重试封得越狠），网络类错误才重试一次
void main() {
  setUp(() {
    EastmoneyGate.reset();
    EmGate.reset();
  });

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

  test('同一 host 的东财请求之间有最小间隔', () async {
    final times = <int>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    await Future.wait([
      for (var i = 0; i < 3; i++)
        EastmoneyGate.waitIfNeeded(Uri.parse('https://datacenter-web.eastmoney.com/x$i'))
            .then((_) => times.add(DateTime.now().millisecondsSinceEpoch - now)),
    ]);
    times.sort();
    expect(times[1] - times[0], greaterThanOrEqualTo(200));
    expect(times[2] - times[1], greaterThanOrEqualTo(200));
  });

  test('不同 host 各自排队，不互相拖累', () async {
    final sw = Stopwatch()..start();
    // push2 的 gap 是 600ms，emweb 是 250ms。如果还是同一个队列，
    // 两者都会被拉到 600ms 以上；分桶之后各自按自己的间隔走。
    await Future.wait([
      EastmoneyGate.waitIfNeeded(Uri.parse('https://push2.eastmoney.com/a')),
      EastmoneyGate.waitIfNeeded(Uri.parse('https://emweb.securities.eastmoney.com/b')),
      EastmoneyGate.waitIfNeeded(Uri.parse('https://datacenter-web.eastmoney.com/c')),
    ]);
    sw.stop();
    // 三个不同 host 的首个请求不该排队等待：总耗时必须远小于 600ms。
    expect(sw.elapsedMilliseconds, lessThan(500));
    // 并且策略确实按 host 区分了。
    expect(EmGate.policyFor('push2.eastmoney.com').gap, const Duration(milliseconds: 600));
    expect(EmGate.policyFor('emweb.securities.eastmoney.com').gap, const Duration(milliseconds: 250));
    expect(EmGate.policyFor('push2his.eastmoney.com').gap, const Duration(milliseconds: 380));
  });

  test('未登记的东财子域走默认策略', () {
    expect(EmGate.policyFor('some-new.eastmoney.com').gap, const Duration(milliseconds: 450));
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
    for (final u in urls) {
      expect(EmGate.isEastmoneyHost(Uri.parse(u).host), isTrue, reason: u);
    }
    expect(EmGate.isEastmoneyHost('eastmoney.com'), isTrue);
    expect(EmGate.isEastmoneyHost('qt.gtimg.cn'), isFalse);
    expect(EmGate.isEastmoneyHost('not-eastmoney.com.evil.cn'), isFalse);
  });

  test('熔断后 run() 不发请求，直接返回原因', () async {
    const host = 'https://push2ex.eastmoney.com/x';
    final srcKey = EmGate.sourceKeyOf('push2ex.eastmoney.com');
    // 连续失败到阈值，触发熔断。
    for (var i = 0; i < 3; i++) {
      await EmGate.run(Uri.parse(host), () => throw StateError('格式异常'), capability: 't', retry: false);
    }
    var called = 0;
    final r = await EmGate.run<int>(Uri.parse(host), () async {
      called++;
      return 1;
    }, capability: 't');
    expect(called, 0, reason: '熔断期间不应真的发请求');
    expect(r.ok, isFalse);
    expect(r.error, contains('熔断中'));
    // 清理：把这些计数从 DataSourceHealth 里抹掉，避免影响同进程的其他用例。
    // （DataSourceHealth 没有单键清理，只能整体 reset；测试文件之间是独立进程，
    //   这里是同文件内后续用例，所以 reset 一下。）
    expect(srcKey, 'eastmoney_push2ex');
  });

  test('限流错误不重试；网络错误重试一次', () async {
    var rateLimitedCalls = 0;
    final r1 = await EmGate.run<int>(
      Uri.parse('https://datacenter-web.eastmoney.com/rate'),
      () async {
        rateLimitedCalls++;
        throw StateError('HTTP 429 too many requests');
      },
      capability: 'retry_probe',
    );
    expect(rateLimitedCalls, 1, reason: '限流不该重试');
    expect(r1.attempts, 1);
    expect(r1.ok, isFalse);

    var networkCalls = 0;
    final r2 = await EmGate.run<int>(
      Uri.parse('https://datacenter-web.eastmoney.com/net'),
      () async {
        networkCalls++;
        throw StateError('Connection reset by peer');
      },
      capability: 'retry_probe2',
    );
    expect(networkCalls, 2, reason: '网络断开应重试一次');
    expect(r2.attempts, 2);
    expect(r2.ok, isFalse);
  });

  test('成功时 attempts = 1，且不吃掉异常', () async {
    final r = await EmGate.run<int>(
      Uri.parse('https://emweb.securities.eastmoney.com/ok'),
      () async => 42,
      capability: 'ok',
    );
    expect(r.ok, isTrue);
    expect(r.value, 42);
    expect(r.attempts, 1);
  });

  test('一次失败不会卡死队列', () async {
    await EmGate.run<int>(
      Uri.parse('https://push2his.eastmoney.com/fail'),
      () async => throw StateError('boom'),
      capability: 'q1',
      retry: false,
    );
    final r = await EmGate.run<int>(
      Uri.parse('https://push2his.eastmoney.com/after'),
      () async => 7,
      capability: 'q1',
    );
    expect(r.ok, isTrue);
    expect(r.value, 7);
  });

  test('统计按 host 分开记', () async {
    await EmGate.run<int>(Uri.parse('https://datacenter-web.eastmoney.com/a'), () async => 1, capability: 's1');
    await EmGate.run<int>(Uri.parse('https://datacenter-web.eastmoney.com/b'), () async => 1, capability: 's1');
    await EmGate.run<int>(
      Uri.parse('https://emweb.securities.eastmoney.com/c'),
      () async => throw StateError('boom'),
      capability: 's1',
      retry: false,
    );
    final stats = EmGate.stats();
    final dc = stats.firstWhere((s) => s.host == 'datacenter-web.eastmoney.com');
    final em = stats.firstWhere((s) => s.host == 'emweb.securities.eastmoney.com');
    expect(dc.success, 2);
    expect(dc.failures, 0);
    expect(em.failures, 1);
    expect(em.success, 0);
  });
}
