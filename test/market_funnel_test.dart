import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/formula_library.dart';
import 'package:mewhub/stock/market_funnel.dart';
import 'package:mewhub/stock/tdx_formula.dart';

import 'dart:typed_data';

import 'package:mewhub/stock/chanlun.dart';

/// 两阶段漏斗与公式选股的回归测试。
///
/// 这里只测**纯逻辑**（不发网络请求）：
///  - 粗筛的每一级条件是否真的在过滤，淘汰计数是否对得上
///  - 预置公式是否都能跑通（跑不通就是用户的第一道坎）
///  - 阶段二对「K 线不足」「公式报错」「未实现函数」的处理
///
/// 真实全市场扫描（15 秒、59 批请求）不进单测——那属于集成验证，
/// 放在 `tool/` 下手工跑。
void main() {
  group('粗筛条件', () {
    SnapshotRow row(
      String code, {
      String name = '测试股',
      double changePct = 0,
      double? turnover,
      double? amountYi,
      double? floatCapYi,
      double? pe,
    }) => SnapshotRow(
      code: code,
      name: name,
      price: 10,
      changePct: changePct,
      prevClose: 10,
      turnover: turnover,
      amountYi: amountYi,
      floatCapYi: floatCapYi,
      pe: pe,
    );

    test('板块归属按代码段判定', () {
      expect(row('600000').board, '主板');
      expect(row('000001').board, '主板');
      expect(row('300274').board, '创业板');
      expect(row('301001').board, '创业板');
      expect(row('688001').board, '科创板');
      expect(row('689009').board, '科创板');
      expect(row('830001').board, '北交所');
      expect(row('430001').board, '北交所');
    });

    test('ST 与新股识别', () {
      expect(row('600003', name: 'ST东北高').isSt, isTrue);
      expect(row('600001', name: '*ST华业').isSt, isTrue);
      expect(row('600001', name: '退市海润').isSt, isTrue);
      expect(row('600000', name: '浦发银行').isSt, isFalse);
      // 新股：N 开头（首日）、C 开头（次日至第 5 日）
      expect(row('301661', name: 'N猎奇').isNew, isTrue);
      expect(row('301662', name: 'C某某').isNew, isTrue);
      expect(row('600000', name: '浦发银行').isNew, isFalse);
    });

    test('hasUserCondition 只看用户主动设的数值条件', () {
      // 默认排除 ST 是默认行为，不算「用户设了条件」
      expect(const ScreenFilter().hasUserCondition, isFalse);
      expect(const ScreenFilter(excludeSt: true).hasUserCondition, isFalse);
      expect(const ScreenFilter(minChangePct: 1).hasUserCondition, isTrue);
      expect(const ScreenFilter(boards: ['主板']).hasUserCondition, isTrue);
    });
  });

  group('预置公式', () {
    /// 造一段有涨有跌、能触发各种形态的 K 线。
    Map<String, Float64List> ohlcv({int n = 120}) {
      final o = Float64List(n),
          h = Float64List(n),
          l = Float64List(n),
          c = Float64List(n),
          v = Float64List(n);
      for (var i = 0; i < n; i++) {
        final base = 10.0 + (i % 30) * 0.2 + (i > 80 ? i * 0.05 : 0);
        o[i] = base;
        h[i] = base * 1.02;
        l[i] = base * 0.98;
        c[i] = base * 1.005;
        v[i] = 1000.0 + i * 20;
      }
      return {'o': o, 'h': h, 'l': l, 'c': c, 'v': v};
    }

    test('12 条预置公式全部零错误、零未实现函数', () {
      final data = ohlcv();
      for (final p in FormulaLibrary.presets) {
        final r = runFormula(p.formula, data);
        expect(r.errors, isEmpty, reason: '「${p.name}」公式有错误：${r.errors}');
        expect(
          r.unknownFunctions,
          isEmpty,
          reason: '「${p.name}」用了未实现的函数：${r.unknownFunctions}',
        );
      }
    });

    test('每条预置公式都定义了 XG 输出', () {
      final data = ohlcv();
      for (final p in FormulaLibrary.presets) {
        final r = runFormula(p.formula, data);
        expect(r.data.containsKey('XG'), isTrue, reason: '「${p.name}」没有定义 XG');
      }
    });

    test('id 唯一', () {
      final ids = [for (final p in FormulaLibrary.presets) p.id];
      expect(ids.toSet().length, ids.length);
    });

    test('每条都有口径说明', () {
      for (final p in FormulaLibrary.presets) {
        expect(
          p.note.length,
          greaterThan(10),
          reason: '「${p.name}」的 note 太短，说不清口径',
        );
      }
    });

    test('按 id 查找与按标签筛选', () {
      expect(FormulaLibrary.byId('ma_bull')?.name, '均线多头排列');
      expect(FormulaLibrary.byId('不存在'), isNull);
      final trend = FormulaLibrary.byTag('趋势');
      expect(trend, isNotEmpty);
      expect(trend.every((p) => p.tags.contains('趋势')), isTrue);
    });
  });

  group('阶段二深度扫描', () {
    /// 造 n 根平缓上涨的 K 线。
    List<Bar> bars(int n) => [
      for (var i = 0; i < n; i++)
        Bar(
          10 + i * 0.01,
          10.2 + i * 0.01,
          9.8 + i * 0.01,
          10.1 + i * 0.01,
          v: 1000,
          t: '2026-01-01',
        ),
    ];

    SnapshotRow row(String code) => SnapshotRow(
      code: code,
      name: code,
      price: 10,
      changePct: 1,
      prevClose: 10,
    );

    test('K 线不足 60 根时明确报错，不硬算', () async {
      final r = await DeepScanner.scan(
        rows: [row('000001')],
        formula: 'MA5:MA(C,5);XG:C>MA5;',
        loader: (_) async => bars(30),
      );
      expect(r.length, 1);
      expect(r.single.error, contains('60 根'));
      expect(r.single.bars, 30);
    });

    test('拉不到 K 线时标错，不影响其他只', () async {
      final r = await DeepScanner.scan(
        rows: [row('000001'), row('000002')],
        formula: 'MA5:MA(C,5);XG:C>MA5;',
        loader: (code) async => code == '000001' ? null : bars(120),
      );
      expect(r.length, 2);
      final failed = r.firstWhere((e) => e.row.code == '000001');
      expect(failed.error, contains('没有 K 线'));
      final ok = r.firstWhere((e) => e.row.code == '000002');
      expect(ok.error, isNull);
    });

    test('公式报错时把原始报错带出来', () async {
      final r = await DeepScanner.scan(
        rows: [row('000001')],
        // 括号不匹配
        formula: 'MA5:MA(C,5;XG:C>MA5;',
        loader: (_) async => bars(120),
      );
      expect(r.single.error, contains('公式报错'));
    });

    test('未实现函数要明说，不能静默返回 0', () async {
      final r = await DeepScanner.scan(
        rows: [row('000001')],
        formula: 'X:NOT_A_REAL_FUNC(C);XG:X>0;',
        loader: (_) async => bars(120),
      );
      expect(r.single.error, contains('未实现的函数'));
    });

    test('正常公式返回指标与命中标记', () async {
      final r = await DeepScanner.scan(
        rows: [row('000001')],
        formula: 'MA5:MA(C,5);XG:C>MA5;',
        loader: (_) async => bars(120),
      );
      final d = r.single;
      expect(d.error, isNull);
      expect(d.metrics.containsKey('MA5'), isTrue);
      expect(d.metrics.containsKey('XG'), isTrue);
      expect(d.bars, 120);
    });

    test('公式为空时只拉 K 线不算指标', () async {
      final r = await DeepScanner.scan(
        rows: [row('000001')],
        formula: null,
        loader: (_) async => bars(120),
      );
      expect(r.single.error, isNull);
      expect(r.single.metrics, isEmpty);
      expect(r.single.bars, 120);
    });

    test('limit 限制深扫只数', () async {
      final rows = [for (var i = 0; i < 10; i++) row('00000$i')];
      var calls = 0;
      final r = await DeepScanner.scan(
        rows: rows,
        formula: 'MA5:MA(C,5);XG:C>MA5;',
        loader: (_) async {
          calls++;
          return bars(120);
        },
        limit: 3,
      );
      expect(r.length, 3);
      expect(calls, 3);
    });
  });

  _barCountTests();
  _autoScanTests();
  _fastPathTests();

  group('barsToOhlcv', () {
    test('字段映射正确', () {
      final b = [
        Bar(1, 2, 0.5, 1.5, v: 100, t: '2026-01-01'),
        Bar(2, 3, 1.5, 2.5, v: 200, t: '2026-01-02'),
      ];
      final m = barsToOhlcv(b);
      expect(m['o']![0], 1);
      expect(m['h']![0], 2);
      expect(m['l']![0], 0.5);
      expect(m['c']![0], 1.5);
      expect(m['v']![0], 100);
      expect(m['c']![1], 2.5);
    });
  });
}

// ---------------------------------------------------------------------------
// 快路径与过滤（第 4 项优化）
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// 深扫根数（第 1 项优化）
// ---------------------------------------------------------------------------
//
// 这两个数字**必须不同**，而且各有各的理由：
//  - 缠论 640：BARSLAST / SUMBARS / BACKSET 依赖左侧历史，窗口短了会在
//    左沿凭空造中枢（见 chanlun.dart 顶部与 docs/chanlun-limits.md）
//  - 选股 250：公式最长只到 MA60，多拉 390 根纯属浪费（实测慢一倍）
//
// 最危险的回归是有人「统一」这两个值：
//  - 统一成 250 → 缠论结构错
//  - 统一成 640 → 选股慢一倍
// 所以这里钉死它们不相等，并且各自在合理区间。
void _barCountTests() {
  group('深扫根数', () {
    test('选股用 250，不是缠论的 640', () {
      // 缠论的 chanBarCount = 640 定义在 stock_source.dart，那里 import 了
      // core/paths（依赖 path_provider），纯 Dart 单测加载不了。
      // 所以这里用字面量钉住，并在注释里写明出处——CI 的 flutter test
      // 环境能加载完整依赖，必要时可改成直接引用常量。
      const chanBars = 640; // stock_source.dart: chanBarCount
      expect(DeepScanner.screenBarCount, 250);
      expect(
        DeepScanner.screenBarCount,
        isNot(chanBars),
        reason: '两个值混用会出事：选股用 640 慢一倍，缠论用 250 结构会错',
      );
    });

    test('250 根足够覆盖最长的选股公式（MA60）', () {
      // 所有预置公式里最长的回看窗口是 MA60，250 根留了 4 倍余量
      expect(DeepScanner.screenBarCount, greaterThan(60 * 2));
    });

    test('深扫的 limit 不超过上限', () {
      expect(DeepScanner.maxDeep, 50);
      expect(DeepScanner.deepConcurrency, greaterThan(0));
    });
  });
}

// ---------------------------------------------------------------------------
// 面板自动扫描（第 2 项优化）
// ---------------------------------------------------------------------------
void _autoScanTests() {
  group('面板自动扫描判定', () {
    test('首次打开（无结果、未在跑、无错误）→ 扫', () {
      expect(
        shouldAutoScan(hasResult: false, running: false, hadError: false),
        isTrue,
      );
    });

    test('已有结果时不重扫（15 秒的等待不该重复付）', () {
      expect(
        shouldAutoScan(hasResult: true, running: false, hadError: false),
        isFalse,
      );
    });

    test('正在扫描时不重复请求', () {
      expect(
        shouldAutoScan(hasResult: false, running: true, hadError: false),
        isFalse,
      );
    });

    test('上次失败时不自动重试（避免一进来就反复打网络）', () {
      expect(
        shouldAutoScan(hasResult: false, running: false, hadError: true),
        isFalse,
      );
    });
  });
}

void _fastPathTests() {
  group('快路径判定', () {
    test('无条件时可用涨停池', () {
      expect(FastPath.canUseLimitUpPool(const ScreenFilter()), isTrue);
    });

    test('涨跌幅区间排除涨停时不可用', () {
      // 涨停股涨幅 ≈10%，上限设 3% 会把它们全排除
      expect(
        FastPath.canUseLimitUpPool(
          const ScreenFilter(minChangePct: -3, maxChangePct: 3),
        ),
        isFalse,
      );
      // 下限设 12% 也够不到
      expect(
        FastPath.canUseLimitUpPool(const ScreenFilter(minChangePct: 12)),
        isFalse,
      );
    });

    test('成交额/市值这类条件可用（涨停池带这些字段）', () {
      expect(
        FastPath.canUseLimitUpPool(const ScreenFilter(minAmountYi: 5)),
        isTrue,
      );
      expect(
        FastPath.canUseLimitUpPool(const ScreenFilter(minMarketCapYi: 50)),
        isTrue,
      );
    });
  });

  group('applyScreenFilter（快路径与全市场共用同一套过滤）', () {
    SnapshotRow row(
      String code, {
      String name = '测试股',
      double changePct = 10,
      double? turnover,
      double? amountYi,
      double? floatCapYi,
      double? pe,
    }) => SnapshotRow(
      code: code,
      name: name,
      price: 10,
      changePct: changePct,
      prevClose: 10,
      turnover: turnover,
      amountYi: amountYi,
      floatCapYi: floatCapYi,
      pe: pe,
    );

    test('成交额过滤', () {
      final rows = [row('600000', amountYi: 1), row('600001', amountYi: 5)];
      final out = applyScreenFilter(rows, const ScreenFilter(minAmountYi: 2));
      expect(out.length, 1);
      expect(out.first.code, '600001');
    });

    test('字段缺失时不通过（缺数据不能假装满足条件）', () {
      final rows = [row('600000', amountYi: null)];
      final out = applyScreenFilter(rows, const ScreenFilter(minAmountYi: 1));
      expect(out, isEmpty);
    });

    test('排除 ST / 创业板 / 科创板', () {
      final rows = [
        row('600000'),
        row('600003', name: 'ST东北高'),
        row('300274'),
        row('688001'),
      ];
      final out = applyScreenFilter(
        rows,
        const ScreenFilter(
          excludeSt: true,
          excludeGem: true,
          excludeStar: true,
        ),
      );
      expect(out.length, 1);
      expect(out.first.code, '600000');
    });

    test('涨跌幅区间', () {
      final rows = [row('600000', changePct: 1), row('600001', changePct: 5)];
      final out = applyScreenFilter(rows, const ScreenFilter(minChangePct: 3));
      expect(out.length, 1);
      expect(out.first.code, '600001');
    });
  });
}
