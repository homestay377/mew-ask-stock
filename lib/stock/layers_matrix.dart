/// 六层事实矩阵：把「市场 / 板块 / 缠论 / 均线 / 基本面 / 消息面」摆成一张表。
///
/// ## 为什么要有这个文件
///
/// 六层是平铺叠加着看的（用户口径：没有「哪层不满足就放弃」的否决项）。
/// 以前六层是散落在六段叙述里的，用户得自己在脑子里拼。
/// 更糟的是模型会用文字模拟判断——对了不知道为什么对，错了也找不到错在哪。
///
/// 这里只做一件事：**把每层已经算出来的事实与出处摆整齐**，方向判断留给模型。
/// 代码不写「看多/看空」，只写「成交额 1.83 万亿，环比 +6.4%，数据截至 2026-12-03」。
///
/// ## 三条纪律
///
///  - **缺失即沉默**：某一层没有事实，整行不出现，不写「该层无数据」。
///  - **每行带出处**：`asOf` 必填才有值，没有时间的数据不配上表。
///  - **数字来自上游**：这里只拼装字符串，不重新计算任何指标。
library;

import 'news_signal.dart';

/// 一层的事实。`facts` 里每条都是一句可核对的陈述，带数字。
class LayerFacts {
  LayerFacts({required this.key, required this.label, required this.facts, this.asOf});

  /// 机器名：`market` / `sector` / `chan` / `ma` / `fundamental` / `news`
  final String key;

  /// 中文层名：市场 / 板块 / 缠论 / 均线 / 基本面 / 消息面
  final String label;

  /// 事实条目。空列表表示这一层没有可说的，整行不出现。
  final List<String> facts;

  /// 这层数据的时间口径（`yyyy-MM-dd`）。没有就不写上表。
  final String? asOf;

  bool get isEmpty => facts.isEmpty;

  Map<String, dynamic> toJson() => {
    'layer': key,
    'label': label,
    'facts': facts,
    if (asOf != null) 'as_of': asOf,
  };
}

/// 消息面三栏：按「钱投票」的客观结果分流，不靠模型猜利好利空。
///
/// 用户口径：所谓「支持上涨的消息」= 市场已经用钱投票认作利好的消息。
/// 那就直接按 `voted_bull` 分：
///
///  - `支持`：消息后首日涨 >2% 且放量，资金认了
///  - `反对`：消息后首日没涨或没量，资金不认（哪怕公告写得很漂亮）
///  - `待验`：消息之后还没有交易日，尚无投票结果
///
/// 反方栏是天然的：只要存在「资金不认」的语料，就一定进 `反对`，不需要配额。
class NewsTriage {
  NewsTriage({
    required this.support,
    required this.against,
    required this.pending,
    required this.verdict,
    required this.direction,
  });

  final List<String> support;
  final List<String> against;
  final List<String> pending;

  /// 发酵判定：`在发酵` / `一次性事件` / `证据不足`
  final String verdict;
  final String? direction;

  bool get isEmpty => support.isEmpty && against.isEmpty && pending.isEmpty;

  Map<String, dynamic> toJson() => {
    'verdict': verdict,
    if (direction != null) 'direction': direction,
    'support': support,
    'against': against,
    'pending': pending,
  };

  /// 从已配对的消息反应里分三栏。只保留有档位的（词库能归类的）。
  static NewsTriage from(List<NewsReaction> reactions, {int limit = 5}) {
    final sup = <String>[];
    final ag = <String>[];
    final pend = <String>[];
    for (final r in reactions) {
      if (r.tier <= 0) continue;
      final day = r.nextDayPct == null
          ? '无数据'
          : '${r.nextDayPct! >= 0 ? '+' : ''}${r.nextDayPct!.toStringAsFixed(1)}%';
      final vol = r.volumeRatio == null ? '' : '，量比 ${r.volumeRatio!.toStringAsFixed(1)}';
      final line = '${r.date} ${r.title}（次日 $day$vol）';
      final voted = r.votedBull;
      if (voted == true) {
        if (sup.length < limit) sup.add(line);
      } else if (voted == false) {
        if (ag.length < limit) ag.add(line);
      } else {
        // 消息之后还没有交易日：这是「待验」，不是「利好」也不是「利空」。
        if (pend.length < limit) pend.add(line);
      }
    }
    return NewsTriage(
      support: sup,
      against: ag,
      pending: pend,
      verdict: '证据不足',
      direction: null,
    );
  }

  NewsTriage withFermentation(FermentationResult f) => NewsTriage(
    support: support,
    against: against,
    pending: pending,
    verdict: f.verdict,
    direction: f.direction,
  );

  /// 渲染成给模型读的块。三栏永远按「支持 → 反对 → 待验」顺序出现，
  /// 缺的那栏直接不出现（缺失即沉默）。
  String render() {
    final b = StringBuffer();
    b.writeln('【消息面 · 三栏】');
    b.writeln(
      '发酵：$verdict${direction == null ? '' : '（方向 $direction）'}',
    );
    if (support.isNotEmpty) {
      b.writeln('支持（资金已投票认作利好）：');
      for (final e in support) {
        b.writeln('  · $e');
      }
    }
    if (against.isNotEmpty) {
      b.writeln('反对（消息出了但资金不认）：');
      for (final e in against) {
        b.writeln('  · $e');
      }
    }
    if (pending.isNotEmpty) {
      b.writeln('待验（消息之后还没有交易日，不能算利好也不能算利空）：');
      for (final e in pending) {
        b.writeln('  · $e');
      }
    }
    return b.toString().trimRight();
  }
}

/// 把若干层渲染成一张 markdown 表 + 一个留给模型填的结论槽。
class SixLayerMatrix {
  const SixLayerMatrix._();

  /// 表格本体。空层整行跳过。
  ///
  /// [order] 决定行的顺序，保证六层永远是同一个次序出现，方便用户形成固定的阅读习惯。
  static List<LayerFacts> ordered(List<LayerFacts> layers) {
    const order = ['market', 'sector', 'chan', 'ma', 'fundamental', 'news'];
    final out = <LayerFacts>[];
    for (final k in order) {
      for (final l in layers) {
        if (l.key == k && !l.isEmpty) out.add(l);
      }
    }
    return out;
  }

  static String render(List<LayerFacts> layers) {
    final rows = ordered(layers);
    if (rows.isEmpty) return '';
    final b = StringBuffer();
    b.writeln('【六层事实矩阵】（每格只写事实与出处；哪几层共振、哪几层打架由你判断）');
    b.writeln('| 层 | 事实 | 数据截至 |');
    b.writeln('|---|---|---|');
    for (final l in rows) {
      final facts = l.facts.join('；');
      b.writeln('| ${l.label} | $facts | ${l.asOf ?? '—'} |');
    }
    b.writeln('');
    b.writeln('共振/打架：（一句话：哪几层指向同一方向，哪几层互相矛盾。没有相反证据就明写「无相反证据」）');
    return b.toString().trimRight();
  }

  static List<Map<String, dynamic>> toJson(List<LayerFacts> layers) => [
    for (final l in ordered(layers)) l.toJson(),
  ];
}
