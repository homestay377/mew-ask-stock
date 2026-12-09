/// 预置选股公式库。
///
/// ## 为什么要有预置
///
/// 公式选股的门槛不在解释器，在「想不出写什么」。通达信公式的语法对
/// 大多数人来说是陌生的，让人对着空白输入框从零写 `MA5:MA(C,5)` 并不现实。
///
/// 所以这里预置一批**能直接用、且口径写清楚**的公式。每条都带：
///  - `formula`：可直接运行的公式原文
///  - `note`：这条公式在筛什么，以及**它的局限**
///
/// ## 一条硬规矩：不写「推荐」
///
/// 这些是**筛选条件**，不是「买入信号」。比如「均线多头排列」只说明
/// 短期均线在长期均线上方，不说明它还会涨。note 里必须写清这一点，
/// 否则用户会把筛选结果当成荐股。
///
/// 这也和项目一贯的克制一致：`buy_opportunity.dart` 里连分数都不进正文。
library;

/// 一条预置公式。
class PresetFormula {
  const PresetFormula({
    required this.id,
    required this.name,
    required this.formula,
    required this.note,
    this.tags = const [],
  });

  final String id;
  final String name;

  /// 公式原文（通达信语法）。
  final String formula;

  /// 这条公式在筛什么，以及局限。
  final String note;

  /// 分类标签，如「趋势」「量能」「超跌」。
  final List<String> tags;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'formula': formula,
    'note': note,
    'tags': tags,
  };
}

/// 预置公式库。
class FormulaLibrary {
  FormulaLibrary._();

  /// 全部预置公式。
  ///
  /// 顺序即展示顺序：从最常用的（趋势）到最投机的（超跌反弹）。
  static const presets = <PresetFormula>[
    PresetFormula(
      id: 'ma_bull',
      name: '均线多头排列',
      formula:
          'MA5:MA(C,5);MA10:MA(C,10);MA20:MA(C,20);MA60:MA(C,60);'
          'XG:MA5>MA10 AND MA10>MA20 AND MA20>MA60 AND C>MA5;',
      note:
          '短中长期均线依次向上排列，且收盘价在 5 日线上方。'
          '只说明当前排列状态，**不说明还会涨**——多头排列也可以随时被一根大阴线打断。',
      tags: ['趋势'],
    ),
    PresetFormula(
      id: 'ma_golden_cross',
      name: '均线金叉（5/20）',
      formula: 'MA5:MA(C,5);MA20:MA(C,20);XG:CROSS(MA5,MA20);',
      note:
          '5 日线上穿 20 日线的那一根。金叉只发生在一天，'
          '所以命中数通常很少；想放宽可以改成「近 3 日内金叉」。',
      tags: ['趋势', '拐点'],
    ),
    PresetFormula(
      id: 'macd_golden',
      name: 'MACD 金叉',
      formula:
          'DIF:EMA(C,12)-EMA(C,26);DEA:EMA(DIF,9);'
          'MACD:(DIF-DEA)*2;XG:CROSS(DIF,DEA);',
      note:
          'DIF 上穿 DEA。注意 MACD 是滞后指标，'
          '金叉时价格往往已经涨了一段——它确认趋势，不预测趋势。',
      tags: ['趋势', '拐点'],
    ),
    PresetFormula(
      id: 'volume_breakout',
      name: '放量上攻',
      formula: 'MA5V:MA(V,5);XG:V>MA5V*1.5 AND C>REF(C,1) AND C>O;',
      note:
          '成交量超过 5 日均量 1.5 倍，且收阳。放量可能是主升，'
          '也可能是出货——**必须再结合位置看**（高位放量与低位放量含义完全相反）。',
      tags: ['量能'],
    ),
    PresetFormula(
      id: 'new_high_20',
      name: '20 日新高',
      formula: 'HH:HHV(H,20);XG:H>=HH;',
      note:
          '当日最高价创 20 日新高。注意用的是最高价不是收盘价，'
          '盘中冲高回落也会命中。',
      tags: ['趋势', '突破'],
    ),
    PresetFormula(
      id: 'new_high_60',
      name: '60 日新高',
      formula: 'HH:HHV(H,60);XG:H>=HH;',
      note:
          '当日最高价创 60 日（约三个月）新高。比 20 日新高更严格，'
          '命中数明显更少，通常意味着中期趋势在延续。',
      tags: ['趋势', '突破'],
    ),
    PresetFormula(
      id: 'above_ma60',
      name: '站上 60 日线',
      formula: 'MA60:MA(C,60);XG:C>MA60 AND REF(C,1)<=REF(MA60,1);',
      note:
          '今天刚站上 60 日线（昨天还在下面）。'
          '这是「刚突破」的口径，不是「一直在上面」——后者会把所有强势股都筛进来。',
      tags: ['趋势', '突破'],
    ),
    PresetFormula(
      id: 'oversold_rebound',
      name: '超跌反抽',
      formula:
          'MA20:MA(C,20);BIAS20:(C-MA20)/MA20*100;'
          'XG:BIAS20<-15 AND C>O;',
      note:
          '收盘价低于 20 日线 15% 以上，且当日收阳。'
          '**这是逆势条件，风险很高**——超跌可以继续超跌，'
          '这个公式筛出的是「跌得多」，不是「该反弹了」。',
      tags: ['超跌', '高风险'],
    ),
    PresetFormula(
      id: 'shrink_pullback',
      name: '缩量回调',
      formula: 'MA5V:MA(V,5);XG:V<MA5V*0.7 AND C<REF(C,1) AND C>MA20;',
      note:
          '缩量下跌但仍在 20 日线上方。逻辑是「回调不放量说明抛压不重」，'
          '但这只是概率倾向，缩量阴跌也可能是趋势转弱的开始。',
      tags: ['量能', '回调'],
    ),
    PresetFormula(
      id: 'limit_up_break',
      name: '涨停未封（炸板）',
      formula: 'ZT:IF(C>=REF(C,1)*1.095,1,0);XG:H>=REF(C,1)*1.095 AND C<H;',
      note:
          '盘中触及涨停价但收盘没封住。炸板意味着抛压大，'
          '**通常是负面信号**，放这里是为了让用户能反向筛（排除掉这些票）。',
      tags: ['异动'],
    ),
    PresetFormula(
      id: 'gap_up',
      name: '向上跳空缺口',
      formula: 'XG:L>REF(H,1);',
      note:
          '今日最低价高于昨日最高价，形成向上缺口。'
          '缺口是否回补是后续观察点，公式本身不判断强弱。',
      tags: ['异动', '突破'],
    ),
    PresetFormula(
      id: 'three_white',
      name: '三连阳',
      formula: 'XG:C>O AND REF(C,1)>REF(O,1) AND REF(C,2)>REF(O,2);',
      note:
          '连续三根阳线。只是形态描述，'
          '三连阳后继续涨和回落的比例在统计上并没有明显优势。',
      tags: ['形态'],
    ),
  ];

  /// 按 id 找一条。
  static PresetFormula? byId(String id) {
    for (final p in presets) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// 按标签筛选。
  static List<PresetFormula> byTag(String tag) => [
    for (final p in presets)
      if (p.tags.contains(tag)) p,
  ];

  /// 全部标签（去重、按首次出现顺序）。
  static List<String> get allTags {
    final out = <String>[];
    for (final p in presets) {
      for (final t in p.tags) {
        if (!out.contains(t)) out.add(t);
      }
    }
    return out;
  }
}
