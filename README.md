<div align="center">

<h1>mew 问股</h1>

<p>基于 <a href="https://github.com/mizaawa/mewhub">MewHub</a> 的股票分析客户端，内置自研缠论引擎。</p>
<p>Flutter · Android / iOS · 本地计算 · 零云端</p>

</div>

---

## 这是什么

MewHub 的产品化分支。上游功能（多供应商 AI 对话、工具调用、MCP、世界书、记忆、多模态、后台生成、坐标绘图）一行未改；新增能力集中在 `lib/stock/`、`lib/ui/stock/`、`lib/tools/`、`lib/agents/`。

- **缠论引擎**：自解析通达信公式后计算笔、中枢、背驰、三类买卖点，不调库，口径完全可控。
- **行情数据层**：腾讯 → 新浪 → 东财 三级降级，分时、搜索、估值、财报、龙虎榜。降级链与限流口径见 `docs/data-source-priority.md`。
- **K 线面板**：自绘 Canvas，多周期、MA/BOLL/中枢与笔叠加、成交量/MACD/KDJ/RSI 副图多选、手势与十字光标、离线缓存先出图。
- **AI 工具**：K 线、缠论分析、快照、多周期对照、批量扫描、基本面、画线、切换面板、读当前图表。
- **复盘闭环**：把「说过的判断」落成可核对的账，见 `docs/review-loop.md`。
- **子智能体**：分派、DAG 任务板、只读闸门，见 `docs/subagents.md`。

**工具设计原则：让模型自己决定。** 早期试过用正则从用户原话里猜股票代码，实测会漏判；后来删掉整套路，改成模型主动调用工具确认标的。

## 构建与验证

```bash
flutter pub get
flutter build apk --release            # 需 Flutter 3.47+ / Dart 3.13+
dart format --page-width 120 lib test  # 与 analysis_options.yaml 的 formatter.page_width 一致
dart run tool/verify_golden.dart            # 缠论回归，纯 Dart，无需 Flutter
dart run tool/truncation_replay_check.dart  # 截断回放：信号不许依赖后面的 K 线
dart run tool/docs_ref_check.dart           # docs 里的文件路径引用是否还有效
dart run tool/repo_guard_check.dart         # README/doc 体量上限，仓库根不许有常驻指令层
```

`flutter test` 里另有 `review_rules_test`（复盘判定口径）、`threshold_guard_test`（缠论/回测/关键位阈值）、
`truncation_replay_test`（未来数据泄漏）：口径被改动会直接红。

CI（`.github/workflows/ci.yml`）在任意分支推送时执行 `dart format` 检查、`flutter analyze --fatal-infos`、`flutter test`，然后双端出包。

**注意**：Flutter 官方只提供 x64 Linux SDK，arm64 Linux 上无法本地构建，只能靠 CI。

## 已知限制

1. 境外品种（美股 / 指数 / 伦敦金）能取数做缠论，但 **K 线面板只支持 A 股**
2. `get_fundamental` 不含研发投入、分红、股东结构、一致预期
3. 分时没有磁盘缓存（当天数据，隔天失效）
4. 舆情 / 情绪面未做
5. 缠论是 O(L²)：640 根约 30ms，2000 根以上需要优化

## 文档索引

| 文档 | 内容 |
|---|---|
| `docs/chanlun-limits.md` | 缠论口径与已验证的限制（含复现方法） |
| `docs/data-source-priority.md` | 数据源优先级总表、限流、降级留痕口径（唯一权威） |
| `docs/review-loop.md` | 复盘闭环的判定口径与记录格式 |
| `docs/subagents.md` | 子智能体设计取舍与已知边界 |
| `docs/virtual-display.md` | 虚拟屏结构、建屏参数、数据口径 |
| `docs/mini-phone.md` | 手机操控：组成、工具、开启步骤、边界 |
| `docs/mika-alignment.md` | 对标 Mika 的基线与差距清单 |
| `docs/port-to-other-base.md` | 迁移到另一底座的条件、顺序与坑 |
| `docs/sync-upstream.md` | 跟随上游 MewHub 的同步流程 |
| `docs/releases/` | 历史发布记录（不作为 agent 上下文，按需查） |

## 许可

基于 [MewHub](https://github.com/mizaawa/mewhub)，沿用 **AGPL-3.0**。

<details>
<summary>原版 MewHub 说明</summary>

多供应商 AI 聊天客户端（参考 RikkaHub，Flutter 重写）。原生实现 OpenAI Chat Completions / Responses、Anthropic Messages、Google Gemini 四种协议流式输出；任意第三方 API、多 Key 轮询；工具调用、MCP（Streamable HTTP / SSE）、多模态、世界书、模式注入、角色卡、后台会话、分支与分叉。

详见 [原仓库](https://github.com/mizaawa/mewhub)。

</details>
