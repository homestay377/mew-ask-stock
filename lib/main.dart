import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'core/attachments.dart';
import 'core/paths.dart';
import 'data/database.dart';
import 'state/app_state.dart';
import 'state/notifications.dart';
import 'state/settings_store.dart';
import 'state/tts.dart';
import 'stock/alert_runner.dart';
import 'stock/life_line.dart';
import 'stock/market_funnel.dart';
import 'stock/stock_alert.dart';
import 'stock/stock_ledger.dart';
import 'stock/stock_source.dart';
import 'stock/theme_tags.dart';
import 'stock/theme_tier_store.dart';
import 'stock/trading_calendar.dart';
import 'ui/stock/stock_chart_panel.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  configureAndroidImagePicker();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    mewSystemUiOverlayStyle(
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    ),
  );

  // 缠论公式原文供 K 线面板与工具共用；面板只画中枢，不跑完整分析。
  setStockFormulaLoader(
    () => rootBundle.loadString('assets/stock/chan_formula.txt'),
  );
  // 让 AI 的工具能驱动 K 线面板（stock_panel_show）。
  installStockPanelBridge();

  await AppPaths.init();

  // 题材词库：读用户改过的版本；文件不存在或坏了就用内置预填词库。
  ThemeTagger.use(await ThemeTierStore.load());

  // ---- 交易日历 / 持仓台账 / 预警 ----
  // 三件都必须在 AppPaths.init() 之后接：support 目录是 late 变量，
  // 提前访问会抛 LateInitializationError（和 stockPanel.restore 是同一个坑）。
  //
  // 交易日历的取数函数在这里接上：用上证指数日线的日期序列反推交易日。
  // 为什么不内置节假日表——表一定会过期，而过期的表会让程序「自信地」
  // 把交易日判成休市。指数日线里有的日期就是交易日，这是事实。
  // 实时行情时间戳：判断「今天是不是交易日」时，日线还没生成（早上 8 点），
  // 但指数快照已经有今天的日期。这是比日线更及时的证据。
  TradingCalendar.setQuoteTimeLoader(() async {
    try {
      final q = await sharedStockSource.quote('sh000001');
      return q.time;
    } catch (_) {
      return null;
    }
  });
  TradingCalendar.setDayLoader((index) async {
    final series = await StockSource().kline(index, period: 'day');
    final days = <String>[];
    for (final b in series.bars) {
      final t = parseQuoteTime(b.t);
      if (t != null) days.add(fmtDate(t));
    }
    return days;
  });
  StockLedger.setSupportDir(() => AppPaths.support.path);
  AlertEngine.setSupportDir(() => AppPaths.support.path);
  // 全市场快照落盘：一次扫描约 15 秒，落盘后冷启动/切会话都能秒开。
  MarketFunnel.cacheDir = AppPaths.support.path;

  // 预警循环：把「评估」和「送达」接起来。
  //
  // 送达函数刻意只做一件事——弹通知，并如实返回有没有发出去。
  // 只有真发出去了才记账（今天不再重复提示）；返回 false 或抛异常都不记账，
  // 下一轮重试。宁可重复提醒一次，也不要静默丢掉一件该提醒的事。
  // 预警的取数函数：一次只取一只，交给 runner 决定什么时候取。
  // 单只失败返回 null，runner 会跳过它继续下一只，不会因为一只停牌拖垮整轮。
  AlertRunner.instance.setQuoteLoader((code) async {
    try {
      final q = await sharedStockSource.quote(code);
      if (q.price <= 0) return null;
      return AlertQuote(
        code: code,
        name: q.name,
        price: q.price,
        prevClose: q.prevClose,
        quoteTime: q.time,
      );
    } catch (_) {
      return null;
    }
  });
  AlertRunner.instance.setDeliver((hits) async {
    if (hits.isEmpty) return false;
    final first = hits.first;
    final title = hits.length == 1
        ? '${first.rule.name} ${first.rule.kind.label}'
        : '${hits.length} 条预警触发';
    final body = hits.length == 1
        ? first.reason
        : hits.map((h) => '${h.rule.name} ${h.reason}').join('；');
    return Notifier.showAlert(title, body, accent: const Color(0xFFD9534F));
  });
  // 启用 K 线磁盘缓存：冷启动先显示上次的图，再后台刷新。
  StockSource.diskRoot = AppPaths.support;
  // ★ 恢复上次看的标的必须放在 AppPaths.init() 之后：
  //   AppPaths.support 是 late 变量，提前访问会抛 LateInitializationError，
  //   被 restore() 里的 try-catch 吞掉，表现就是「怎么都记不住上次的股票」。
  await stockPanel.restore();
  await Attachments.recoverLostChatPhotos();
  final store = await SettingsStore.load();
  final db = await AppDatabase.open();
  await db.recordAppLaunch();
  final app = AppState(store: store, db: db);
  await app.init();

  // 主线生命线：打开 App 时检查最近一个已收盘交易日有没有归档。
  //
  // 刻意不 await：这是一次要串行打十几个接口的后台任务，
  // 让启动卡在这里是不可接受的。也刻意不引入 workmanager——
  // 代价是「那天没打开 App 就没有那天的记录」，这是明确接受的取舍。
  // 延迟 8 秒再跑，把启动和首屏的带宽先让出去。
  unawaited(
    Future<void>.delayed(const Duration(seconds: 8), () async {
      try {
        await LifeLine.ensureRecent();
      } catch (_) {
        // 归档失败不影响任何功能：最多是明天少一行可比较的历史。
      }
    }),
  );

  // 预警循环：延迟 12 秒再起，把启动和首屏的带宽先让出去（和主线归档同理）。
  // 循环内部会自己判断交易时段、有没有规则——不需要在这里做条件分支。
  unawaited(
    Future<void>.delayed(const Duration(seconds: 12), () {
      AlertRunner.instance.start();
    }),
  );

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: store),
        ChangeNotifierProvider.value(value: app),
        ChangeNotifierProvider(create: (_) => TtsService()),
      ],
      child: const MewHubApp(),
    ),
  );
}
