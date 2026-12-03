/// 题材影响量级分级。
///
/// ## 用户口径（2026-12-01）
/// 不是「离本股越近越重要」，而是**这条语料如果成立，会改变多少家公司的预期**：
///  1 改变世界（科技进步，全球产业级）
///  2 改变国家（国家战略/民生政策）
///  3 改变行业（行业政策/供需格局）
///  4 改变个股（公司自身事件）
///
/// ## 纪律
/// - 匹配不到就标「未分类」，**不猜**
/// - 词库由用户维护，这里只是预填的起点
/// - 匹配结果是可复算的：给定同一条语料，永远得到同一个档位
library;

/// 一档题材。
class ThemeTier {
  const ThemeTier(this.level, this.label, this.keywords);
  final int level;
  final String label;
  final List<String> keywords;

  String get name => '$level·$label';
}

/// 一条语料的分级结果。
class ThemeHit {
  const ThemeHit({required this.tier, required this.matched, required this.keyword});
  final int tier;

  /// 档位名称，如 `1·改变世界`。未分类时为 `未分类`。
  final String matched;

  /// 命中的关键词；未分类时为 null。
  final String? keyword;

  bool get classified => keyword != null;

  Map<String, dynamic> toJson() => {'tier': tier, 'tier_label': matched, if (keyword != null) 'keyword': keyword};
}

class ThemeTagger {
  ThemeTagger._();

  /// 当前生效的词库。启动时由 [ThemeTierStore.load] 注入；
  /// 没注入时就是内置预填词库，行为与改造前完全一致。
  static List<ThemeTier> _active = tiers;

  /// 注入用户词库（从 support/stock/theme_tiers.json 读出来的）。
  static void use(List<ThemeTier> custom) {
    if (custom.isNotEmpty) _active = custom;
  }

  /// 恢复内置预填词库。
  static void reset() => _active = tiers;

  /// 当前生效档位。设置页也用它来显示。
  static List<ThemeTier> get active => _active;

  /// 预填词库。用户可以随时改——这是起点不是定稿。
  static const tiers = <ThemeTier>[
    ThemeTier(1, '改变世界', [
      '人工智能',
      '算力',
      '大模型',
      'AIGC',
      '人形机器人',
      '减速器',
      '灵巧手',
      '可控核聚变',
      '固态电池',
      '钙钛矿',
      '氢能',
      '脑机接口',
      '量子',
      '量子计算',
      '低空经济',
      '商业航天',
      '卫星互联网',
      '6G',
      '光模块',
      'CPO',
      '硅光',
      '创新药',
      '基因编辑',
      '合成生物',
      '细胞治疗',
      '室温超导',
    ]),
    ThemeTier(2, '改变国家', [
      '半导体',
      '芯片',
      '国产替代',
      '自主可控',
      '信创',
      '数据要素',
      '东数西算',
      '军工',
      '大飞机',
      '航母',
      '粮食安全',
      '种业',
      '水利',
      '电力改革',
      '一带一路',
      '央企改革',
      '中特估',
      '统一大市场',
      '新型城镇化',
      '国家安全',
    ]),
    ThemeTier(3, '改变行业', [
      '光伏',
      '储能',
      '风电',
      '新能源车',
      '锂电',
      '稀土',
      '有色',
      '化工',
      '钢铁',
      '煤炭',
      '水泥',
      '猪产业',
      '生猪',
      '白酒',
      '医药集采',
      '集采',
      '房地产',
      '券商',
      '银行',
      '保险',
      '航运',
      '港口',
      '快递',
      '行业标准',
    ]),
    ThemeTier(4, '改变个股', [
      '业绩预告',
      '高送转',
      '回购',
      '增持',
      '减持',
      '股权激励',
      '重大合同',
      '中标',
      '并购',
      '重组',
      '借壳',
      '定增',
      '解禁',
      '问询函',
      '立案',
    ]),
  ];

  /// 给一段文本打档。取命中的最高档（数字最小）。
  static ThemeHit tag(String text) {
    if (text.isEmpty) return const ThemeHit(tier: 0, matched: '未分类', keyword: null);
    ThemeHit? best;
    for (final t in _active) {
      for (final k in t.keywords) {
        if (text.contains(k)) {
          if (best == null || t.level < best.tier) {
            best = ThemeHit(tier: t.level, matched: t.name, keyword: k);
          }
        }
      }
    }
    return best ?? const ThemeHit(tier: 0, matched: '未分类', keyword: null);
  }

  /// 给一组语料打档，返回按档位分组的结果。
  static Map<int, List<T>> groupByTier<T>(List<T> items, String Function(T) textOf) {
    final out = <int, List<T>>{};
    for (final it in items) {
      final hit = tag(textOf(it));
      out.putIfAbsent(hit.tier, () => <T>[]).add(it);
    }
    return out;
  }
}
