# mew 问股 · 交接文档

> 生成时间：2026-12-09 12:45（北京时间）
> 写给下一个 agent：读完这份就能接手，不用再问人。

---

## 0. 一句话现状

分支 `feat/market-router` 上新增了 **11 个文件、约 6000 行**：交易日历、持仓台账、
价格预警、两阶段选股漏斗、市场数据卡片，以及 3 个界面。

**功能能跑，但交互设计有明确缺陷，这是下一个 agent 要解决的第一件事。**

---

## 1. 仓库与分支

| 项 | 值 |
|---|---|
| 仓库 | https://github.com/homestay377/mew-ask-stock |
| 分支 | `feat/market-router`（不是 main） |
| 当前 HEAD | `b3a3d7f` |
| 最新 tag | `v1.14.0` |
| 版本号 | `pubspec.yaml` 里是 `1.12.3+11203`（**注意：tag 与 pubspec 不同步，历史遗留**） |

### 拉代码

```bash
git clone -b feat/market-router https://github.com/homestay377/mew-ask-stock.git
```

### 推送（需要写权限的 token）

**上一个 token 只有读权限，push 会被拒。** 必须是有 Contents: Read and write 的 fine-grained PAT。

```bash
git push https://oauth2:<TOKEN>@github.com/homestay377/mew-ask-stock.git feat/market-router
```

### 发 APK

```bash
git tag -a v1.15.0 -m "说明"
git push origin v1.15.0
```

`.github/workflows/release.yml` 由 tag 触发，自动跑 analyze + test，然后出 4 个 ABI 的 APK
+ AAB + iOS IPA，挂到 GitHub Release。**签名 secrets 已经配好，不用管。**

单次构建约 12-18 分钟。

---

## 2. ⚠️ 第一个要解决的问题：交互设计

### 用户的原话

> 公式选股是不是要有一个专门的股票页面呢？不然的话，我点进去之后再退出来，
> 公式选股的那些股票都没了……我希望整个交互方式你要统筹考虑，
> 不要想到哪儿做到哪儿，最后交互乱成一锅粥。

> 并且这两栏怎么点进去了没有反应呢（指「分析走势」「扫描自选」）

### 现状与根因（已查证）

**根因 1：把页面级功能做成了浮层。**

`lib/ui/stock/stock_chart_panel.dart` 里，公式选股 / 持仓 / 预警三个界面是
用 `Positioned.fill` 叠在 K 线面板**内部**的（第 626-650 行附近）。

而 K 线面板本身只占屏幕 54%（`maxHeight: 380`，实际取 `min(380, screenH*0.54)`）。
浮层再叠上去，空间极度局促。

**根因 2：状态在组件 State 里，退出即销毁。**

`formula_screener_panel.dart:60` 的 `ScreenResult? _screen` 和 `List<DeepRow> _deep`
都是 `State` 局部变量。关掉浮层 = 组件销毁 = 结果丢失。

**根因 3（待确认）：「更多」菜单可能弹不出来。**

**根因 4：入口层级错了。** 项目里「页面级」功能都走命名路由
（`lib/app.dart` 第 70-84 行），我却把三个页面级功能塞进了面板浮层。

用的是 `PopupMenuButton<String>`（`stock_chart_panel.dart:1548`）。
在嵌套 `Positioned`/`Stack` 结构里，`PopupMenuButton` 的菜单理论上可能被裁掉。
**用户还没确认点「更多」有没有弹出菜单，这是下一个 agent 要问的第一件事。**

### 「扫描自选」其实是通的

用户说「点了没反应」，但截图里出现了消息：

> 请扫描我的自选股（共 1 只），挑出值得深入看的几只，说明触发原因和风险。

这条正是 `_scanWatchlist()`（`stock_chart_panel.dart:1006`）发出去的。
所以**它执行了**，只是消息发到对话区、被面板挡住，用户没看见。

「分析走势」需要 `_series != null` 才可点，截图里图表有数据，应该也是通的。

**结论：不是功能没接，是反馈不可见 + 入口藏太深。**

### 建议方案（未实施）

按功能性质分三层，不要全都塞进浮层：

| 层级 | 放什么 | 理由 |
|---|---|---|
| **独立全屏页** | 公式选股、我的持仓、价格预警 | 都是「进去做事」的，需要完整屏幕 + 返回后保留状态 |
| **面板内浮层** | 自选抽屉（已有） | 「边看图边挑股票」，属于面板内辅助 |
| **面板内动作** | 分析走势、多周期、扫描自选 | 立刻作用于当前图表 |

具体：

1. **新建三个全屏页**：`StockScreenerPage` / `LedgerPage` / `AlertPage`
2. **用项目的命名路由注册**（不是 `Navigator.push` 裸调）。
   `lib/app.dart` 里有现成的路由表（第 70-84 行），照着加：

   ```dart
   '/stock/screener': (_) => const StockScreenerPage(),
   '/stock/ledger': (_) => const LedgerPage(),
   '/stock/alert': (_) => const AlertPage(),
   ```

   已有页面（`HistoryPage`、`SettingsPage` 等）都是这个模式，
   跟着走就不会破坏一致性。

3. **状态提到页面之外**（`ChangeNotifier` 单例，挂在 `MultiProvider` 上，
   和 `StockPanelState` 同一层），退出再进来结果还在
4. **入口**：K 线面板「更多」菜单保留（它是就近入口），
   同时在设置页或主菜单加一个常驻入口（具体放哪需要跟用户确认）

---

## 3. 已完成的工作

### 3.1 交易日历 `lib/stock/trading_calendar.dart`（448 行）

**解决的问题**：全项目此前判断「今天」「已收盘」全靠 `DateTime.now()` 和硬编码 15:00。

**核心设计：不内置节假日表。** 表一定会过期，过期的表会让程序「自信地」判错。
改用上证指数日线的日期序列反推——行情里有的日期就是交易日。

实测 640 根反推出 640 个交易日，周末 0 混入，国庆/春节/元旦全部正确排除。

**一个真实 bug 的修复（v1.13.1）**：

用户报障「周三早上被判休市」。根因是**当天日线要到收盘后才有**，
早上 8:53 查时集合里没有今天，`isTradingDay` 返回 false。

修复三处：
1. `isTradingDay` 区分三种情况：晚于数据末尾 → `null`（不知道）；
   早于开头 → `null`；区间内缺失 → `false`（真节假日）
2. 新增实时行情时间戳证据（`setQuoteTimeLoader`），快照 9:15 起就有今天日期
3. **判不出来时按交易日处理**——这个选择是不对称的：
   - 真交易日误判成休市 → 用户错过一整天
   - 真休市误判成交易日 → 只显示「盘前」，数据本来就是上一交易日的

### 3.2 持仓台账 `lib/stock/stock_ledger.dart`（689 行）

三条口径（照搬 `dsh-stock-tracker` 的踩坑经验）：
- **加权平均成本**，不是简单平均
- **减仓不动成本均价**，已实现盈亏累加——这是「做 T 赚没赚」唯一算得清的口径
- **清仓不删记录**，保留成本/清仓价/持有天数供复盘

**一个自己抓到并修掉的 bug**：清仓收益率的基数必须是**实际投入现金**，
不是「加权成本 × 总股数」。分批建仓再做 T 之后两者会分叉：
实测一轮总投入 27000、加权成本 10.75×2500=26875，
用后者算收益率会偏高 0.02 个点（5.58% vs 正确的 5.56%）。
单笔看不出来，复盘几十笔后胜率会被系统性拉高。

### 3.3 预警 `lib/stock/stock_alert.dart` + `alert_runner.dart`（901 行）

四条纪律：
- 每交易日每规则只提示一次
- 休市不评估，且要求「报价日 == 市场本地当日」
- 缺数据宁可不报
- **规则没有「停用」开关**：存在即评估，删除就是停用

**送达与记账分离**：送达成功才记账。通知被系统拦掉时返回 false，不写状态，
下一轮重试——宁可重复提醒，也不要静默丢掉。

循环退避：没有规则/休市/总开关关闭时退到 60 秒一次，**一次上游请求都不打**。

### 3.4 两阶段选股漏斗 `lib/stock/market_funnel.dart`（1076 行）

```
阶段一（便宜）批量快照 5900 只 → 截面粗筛到几十只    约 15 秒
阶段二（昂贵）只对几十只拉 250 根日线跑公式          每只 0.7 秒
```

**关键技术决策（都有实测支撑）**：

| 决策 | 依据 |
|---|---|
| 用腾讯 `qt.gtimg.cn` 批量行情，**不碰东财 push2** | `em_gate.dart` 记着 push2 成功率仅 3/10；实测连续 `http=000` |
| 并发 12 | 串行 2126ms → 并发 8 2092ms → **并发 12 1458ms** → 并发 16 1454ms |
| 必须 `gbk_bytes.decode` | 第一版用 `String.fromCharCodes` 兜底，实测 **5744/6186 只名称全乱码** |
| 深扫 250 根而非 640 | 640 根 1.42s/44KB vs 250 根 0.72s/19KB。选股公式最长只到 MA60 |
| 涨停池快路径 | 0.17 秒 vs 全市场 15 秒 |

**★ 250 和 640 不能混用**：
- 缠论分析必须 640（`chanBarCount`，`BARSLAST`/`SUMBARS` 依赖左侧历史）
- 选股用 250（`DeepScanner.screenBarCount`）

### 3.5 市场卡片 `lib/stock/market_card.dart`（331 行）

把市场数据摆进 `ReportCard` 的 `layers` 槽位，让模型不用复述数字。

四条纪律：只搬已算好的数、缺的模块不产生空层、空 payload 返回 null、
大额资金保留 1 位小数（两融 18420.5 取整成 18421 是半个亿误差）。

### 3.6 公式库 `lib/stock/formula_library.dart`（201 行）

12 条预置通达信公式，每条带口径说明和**局限**。
例：「超跌反抽」明写「这是逆势条件，风险很高，筛出的是跌得多不是该反弹了」。

### 3.7 三个界面（有设计缺陷，见第 2 节）

- `lib/ui/stock/ledger_drawer.dart`（686 行）
- `lib/ui/stock/alert_drawer.dart`（354 行）
- `lib/ui/stock/formula_screener_panel.dart`（618 行）

### 3.8 新增的 10 个 AI 工具

| 文件 | 工具 |
|---|---|
| `stock_tools_position.dart` | `session_status`、`ledger_view`、`ledger_open`、`ledger_reduce`、`ledger_close`、`ledger_review`、`alert_manage` |
| `stock_tools_screen.dart` | `screen_market`、`screen_formula`、`formula_presets` |

原有 15 个工具未改动，合计 25 个（`stock_tools.dart` 里按顺序注册）。

---

## 4. 测试

### 统计

| 文件 | 断言数 |
|---|---|
| `test/trading_calendar_test.dart` | 48 |
| `test/market_funnel_test.dart` | 30 |
| `test/market_card_test.dart` | 13 |
| `test/minute_cache_test.dart` | 9 |
| **合计** | **100** |

### 本地怎么跑（没有 Flutter SDK 也能跑）

这台机器（`/root/workspace`）**没有 Flutter SDK**，`flutter test` 跑不了。
办法是用一个 shim 替代 `flutter_test`：

```bash
# 1. 把 shim 放进项目
mkdir -p tool && cp flutter_test_shim.dart tool/flutter_test.dart

# 2. 改写 import 路径（package:mewhub → 相对路径）
sed -e "s|package:mewhub/stock/|../lib/stock/|g" \
    -e "s|package:flutter_test/flutter_test.dart|flutter_test.dart|" \
    test/market_funnel_test.dart > tool/_mf_local.dart

# 3. 写一个 runner
cat > tool/_run.dart <<'EOF'
import 'flutter_test.dart' as ft;
import '_mf_local.dart' as t;
void main() async {
  t.main();
  final f = await ft.runRegistered();
  if (f > 0) throw StateError('$f failed');
}
EOF

# 4. 跑（需要 gbk_codec 包，见下）
dart run tool/_run.dart
```

**`gbk_codec` 依赖**：`market_funnel.dart` 用了它，纯 Dart 环境需要先装：

```bash
mkdir -p /tmp/sp && cd /tmp/sp
printf 'name: sp\nenvironment:\n  sdk: ^3.13.0\n' > pubspec.yaml
dart pub add gbk_codec
# 然后把 /tmp/sp/.dart_tool/package_config.json 复制到项目 .dart_tool/，
# 并补一条 mewhub 指向项目根目录
```

**Dart SDK**：这台机器上装在 `/tmp/dartsdk/dart-sdk/bin/dart`（3.14.3 arm64）。
如果没有，从 `https://storage.googleapis.com/dart-archive/channels/stable/release/latest/sdk/dartsdk-linux-arm64-release.zip` 下载。

### 真实 CI 怎么跑

`release.yml` 里：`flutter analyze --fatal-infos` + `flutter test --concurrency=1`。
**`--fatal-infos` 意味着 info 级 lint 也算失败**，这是最容易被卡住的地方。

---

## 5. 踩过的坑（务必看，能省你几小时）

### 坑 1：本地 formatter 与 CI 不一致 ★最坑

本地 Dart 3.14 的 formatter 与 CI 的 Flutter 3.47.9 自带版本**风格不同**。

对已有文件跑 `dart format` 会重排几百行无关代码，既污染 diff，
又会让 CI 的 `dart format --set-exit-if-changed` 失败。

**规则：只对新建文件跑 formatter，已有文件手工改。**

### 坑 2：`curly_braces_in_flow_control_structures`

formatter 会把单行 `if (x) return;` 折成两行，折行后的无大括号 if
会被 `--fatal-infos` 报错。

**不要写脚本批量修**——我试过，误伤了 21 处语法，只能回滚。
正确做法：只针对 CI 日志里明确报出的行号逐个改。

检查命令：

```bash
grep -E "error •|warning •|info •" <CI日志> | head -20
```

### 坑 3：`gbk_bytes.decode` 而不是 `gbk.decode`

`docs/data-sources.md` 记着：`gbk.decode` 实测输出仍是乱码。
`String.fromCharCodes` 更糟（5744/6186 只名称全废）。

### 坑 4：东财 `push2` 不能用

`em_gate.dart` 里记着成功率 3/10，且「间隔越大反而越差」——
是连接层在抖，不是速率阈值。全市场扫描用它必然失败。

### 坑 5：`AppPaths.support` 是 `late` 变量

在 `AppPaths.init()` 之前访问会抛 `LateInitializationError`。
所有依赖 support 目录的模块都用 `setSupportDir(() => ...)` 注入，启动时接上。

### 坑 6：测试隔离

`flutter_test` 的 `setUp` 是**按组作用域**的。我早期写的 shim 做成全局累积，
掩盖了一个真实 bug（日历缓存跨组泄漏，CI 抓到了、本地没抓到）。
现在的 shim 已修正。

---

## 6. 代码约定（跟着写就行）

### 注释风格

这个项目的注释密度很高，而且**写「为什么」不写「是什么」**。例如：

```dart
// ★ 这个值是错的，因为 XXX。实测 A 是 1.42s、B 是 0.72s。
//   不要改成 640——那是缠论的口径，两者不能混。
static const screenBarCount = 250;
```

### 「缺失即沉默」原则

拿不到数据就不产生那一行/那一层，**不要补「无数据」占位**。
也不要为了对称硬凑内容。

### 「只报事实，不给结论」

分析类工具只输出可复算的数字，不给「该买该卖」。
`buy_opportunity.dart` 里连分数都不进正文。

### 降级必须留痕

走备源时要在输出里标 `degraded_reason`，否则模型会把不复权数据当复权。

---

## 7. 用户偏好（重要）

从这几轮对话总结：

1. **交付物是 APK，走 GitHub**，不要本地构建。用户明确说过两次。
2. **讨厌长篇大论**。要卡片式、重点清晰。市场数据已经做成卡片了。
3. **讨厌零散打补丁**。要统筹考虑交互，别「想到哪做到哪」。
4. 中文回复，简洁，代码块不要太宽（手机屏）。

---

## 8. 建议的下一步

按优先级：

1. **问用户「更多」菜单到底弹不弹出来**（这是当前唯一未确认的 bug）
2. **把三个界面改成独立全屏页**（第 2 节的方案）
3. 状态外置，退出再进不丢结果
4. 入口移到抽屉菜单
5. 给「分析走势」「扫描自选」加可见反馈（比如面板内显示「已发送」）

再往后可以考虑（来自我之前的分析）：

- 预警只在 App 前台跑（`Timer`，进程被杀就停），要后台得用 workmanager
- 分时磁盘缓存已做，但只按交易日失效，没有容量上限
- `scan_stocks` 仍硬编码 `.take(20)`，可以用新的漏斗替代

---

## 9. 文件清单

### 新增

```
lib/stock/trading_calendar.dart        448   交易日历
lib/stock/stock_ledger.dart            689   持仓台账
lib/stock/stock_alert.dart             611   预警引擎
lib/stock/alert_runner.dart            290   预警循环
lib/stock/market_funnel.dart          1076   两阶段漏斗 + 快路径
lib/stock/market_card.dart             331   市场卡片
lib/stock/formula_library.dart         201   12 条预置公式
lib/tools/stock_tools_position.dart    417   7 个持仓/预警工具
lib/tools/stock_tools_screen.dart      320   3 个选股工具
lib/ui/stock/ledger_drawer.dart        686   持仓界面（浮层，待改页面）
lib/ui/stock/alert_drawer.dart         354   预警界面（浮层，待改页面）
lib/ui/stock/formula_screener_panel.dart 618 选股界面（浮层，待改页面）
test/trading_calendar_test.dart        48 断言
test/market_funnel_test.dart           30 断言
test/market_card_test.dart             13 断言
test/minute_cache_test.dart             9 断言
```

### 修改

```
lib/main.dart                    接入三个模块的启动注入
lib/tools/stock_tools.dart       注册 10 个新工具
lib/tools/stock_tools_market.dart 三个市场工具加卡片 + 收紧提示词
lib/stock/stock_source.dart      分时磁盘缓存
lib/ui/stock/stock_chart_panel.dart 挂载三个浮层 + 「更多」菜单
lib/state/notifications.dart     加 showAlert（预警通知）
```

---

## 10. 交接时的已知状态

- ✅ 代码已推送，HEAD = `b3a3d7f`
- ✅ v1.14.0 已发布，APK 可下载
- ✅ CI 最近一次 `completed success`
- ✅ 100 个断言本地跑通
- ⚠️ 交互设计有缺陷（第 2 节）
- ⚠️ 「更多」菜单行为未确认
- ⚠️ `pubspec.yaml` 版本号与 tag 不同步
