import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'core/attachments.dart';
import 'core/paths.dart';
import 'data/database.dart';
import 'state/app_state.dart';
import 'state/settings_store.dart';
import 'state/tts.dart';
import 'stock/life_line.dart';
import 'stock/theme_tier_store.dart';
import 'stock/theme_tags.dart';
import 'stock/stock_source.dart';
import 'ui/stock/stock_chart_panel.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  configureAndroidImagePicker();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    mewSystemUiOverlayStyle(WidgetsBinding.instance.platformDispatcher.platformBrightness),
  );

  // 缠论公式原文供 K 线面板与工具共用；面板只画中枢，不跑完整分析。
  setStockFormulaLoader(() => rootBundle.loadString('assets/stock/chan_formula.txt'));
  // 让 AI 的工具能驱动 K 线面板（stock_panel_show）。
  installStockPanelBridge();

  await AppPaths.init();

  // 题材词库：读用户改过的版本；文件不存在或坏了就用内置预填词库。
  ThemeTagger.use(await ThemeTierStore.load());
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
