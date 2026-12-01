/// 市场情绪：**只提供事实，不做阶段判断**。
///
/// ## 为什么改
///
/// 以前这里用六维加权算出一个「冰点/修复/发酵/高潮/分歧/退潮」的阶段标签，
/// 下游（买点）直接拿它做否决。问题是：
///  - 阶段是**判断**，不是事实。权重和阈值都是人为设定，换个参数结论就变。
///  - 一旦代码判错，下游全线跟着错，而且没人能质疑——因为它是「系统给的」。
///
/// 现在只输出原始事实与机械可算的派生值（比值、占比、环比），
/// 由 AI 结合当时的个股、主线、消息面自己判断处在什么阶段。
///
/// ## 保留的边界
/// 取不到的字段一律 null，不做任何默认值填充——缺失就是缺失。
library;

/// 市场宽度快照（纯事实）。
class EmotionInput {
  const EmotionInput({
    this.limitUp,
    this.limitDown,
    this.maxBoards,
    this.boardCount2Plus,
    this.advance,
    this.decline,
    this.flat,
    this.amountYi,
    this.prevAmountYi,
    this.amountMa5Yi,
    this.indexChangePct,
    this.asOf,
  });

  /// 涨停家数。
  final int? limitUp;

  /// 跌停家数。
  final int? limitDown;

  /// 最高连板数。
  final int? maxBoards;

  /// 二板及以上家数（连板梯队厚度）。
  final int? boardCount2Plus;

  /// 上涨家数。
  final int? advance;

  /// 下跌家数。
  final int? decline;

  /// 平盘家数。
  final int? flat;

  /// 两市成交额（亿）。
  final double? amountYi;

  /// 上一交易日成交额（亿）。
  final double? prevAmountYi;

  /// 近 5 日平均成交额（亿）。
  final double? amountMa5Yi;

  /// 主要指数涨跌幅（%）。
  final double? indexChangePct;

  final String? asOf;
}

/// 情绪事实快照。**不含阶段判断**。
class EmotionFacts {
  const EmotionFacts({
    this.limitUp,
    this.limitDown,
    this.limitRatio,
    this.maxBoards,
    this.boardCount2Plus,
    this.advance,
    this.decline,
    this.flat,
    this.advancePct,
    this.amountYi,
    this.prevAmountYi,
    this.amountChangePct,
    this.amountMa5Yi,
    this.indexChangePct,
    this.asOf,
  });

  final int? limitUp;
  final int? limitDown;

  /// 涨跌停比（涨停/跌停）。跌停为 0 时为 null（避免除零给出 ∞ 的假象）。
  final double? limitRatio;

  final int? maxBoards;
  final int? boardCount2Plus;
  final int? advance;
  final int? decline;
  final int? flat;

  /// 上涨占比（%）= 上涨 / (上涨 + 下跌)。
  final double? advancePct;

  final double? amountYi;
  final double? prevAmountYi;

  /// 成交额环比（%）。
  final double? amountChangePct;
  final double? amountMa5Yi;
  final double? indexChangePct;
  final String? asOf;

  /// 一条事实都没有。
  bool get isEmpty =>
      limitUp == null && advance == null && maxBoards == null && amountYi == null;

  Map<String, dynamic> toJson() => {
    'as_of': asOf,
    'limit_up': limitUp,
    'limit_down': limitDown,
    if (limitRatio != null) 'limit_ratio': double.parse(limitRatio!.toStringAsFixed(2)),
    'max_boards': maxBoards,
    'boards_2plus': boardCount2Plus,
    'advance': advance,
    'decline': decline,
    'flat': flat,
    if (advancePct != null) 'advance_pct': double.parse(advancePct!.toStringAsFixed(1)),
    'amount_yi': amountYi,
    'prev_amount_yi': prevAmountYi,
    if (amountChangePct != null) 'amount_change_pct': double.parse(amountChangePct!.toStringAsFixed(1)),
    'amount_ma5_yi': amountMa5Yi,
    'index_change_pct': indexChangePct,
    'note': '以上均为原始事实与机械派生值，不含阶段判断；阶段由你结合个股/主线/消息面自行判断',
  };

  /// 由原始快照计算派生值。纯算术，不含任何判断。
  static EmotionFacts from(EmotionInput i) {
    double? ratio;
    final lu = i.limitUp;
    final ld = i.limitDown;
    if (lu != null && ld != null && ld > 0) {
      ratio = lu / ld;
    }

    double? advPct;
    final adv = i.advance;
    final dec = i.decline;
    if (adv != null && dec != null && (adv + dec) > 0) {
      advPct = adv / (adv + dec) * 100;
    }

    double? amtChg;
    final amt = i.amountYi;
    final prev = i.prevAmountYi;
    if (amt != null && prev != null && prev > 0) {
      amtChg = (amt - prev) / prev * 100;
    }

    return EmotionFacts(
      limitUp: lu,
      limitDown: ld,
      limitRatio: ratio,
      maxBoards: i.maxBoards,
      boardCount2Plus: i.boardCount2Plus,
      advance: adv,
      decline: dec,
      flat: i.flat,
      advancePct: advPct,
      amountYi: amt,
      prevAmountYi: prev,
      amountChangePct: amtChg,
      amountMa5Yi: i.amountMa5Yi,
      indexChangePct: i.indexChangePct,
      asOf: i.asOf,
    );
  }
}

/// 渲染成给模型读的中文块。只列数字，不给结论。
String renderEmotionFacts(EmotionFacts f) {
  if (f.isEmpty) return '';
  final b = StringBuffer();
  b.writeln('【市场情绪（原始数据）】');
  final parts = <String>[];
  if (f.limitUp != null) parts.add('涨停 ${f.limitUp}');
  if (f.limitDown != null) parts.add('跌停 ${f.limitDown}');
  if (f.limitRatio != null) parts.add('涨跌停比 ${f.limitRatio!.toStringAsFixed(1)}');
  if (f.maxBoards != null) parts.add('最高 ${f.maxBoards} 连板');
  if (f.boardCount2Plus != null) parts.add('二板及以上 ${f.boardCount2Plus} 家');
  if (parts.isNotEmpty) b.writeln(parts.join(' · '));

  final parts2 = <String>[];
  if (f.advance != null) parts2.add('涨 ${f.advance}');
  if (f.decline != null) parts2.add('跌 ${f.decline}');
  if (f.flat != null) parts2.add('平 ${f.flat}');
  if (f.advancePct != null) parts2.add('上涨占比 ${f.advancePct!.toStringAsFixed(1)}%');
  if (parts2.isNotEmpty) b.writeln(parts2.join(' · '));

  final parts3 = <String>[];
  if (f.amountYi != null) parts3.add('两市成交额 ${f.amountYi!.toStringAsFixed(0)} 亿');
  if (f.amountChangePct != null) parts3.add('环比 ${f.amountChangePct!.toStringAsFixed(1)}%');
  if (f.amountMa5Yi != null) parts3.add('5 日均 ${f.amountMa5Yi!.toStringAsFixed(0)} 亿');
  if (f.indexChangePct != null) parts3.add('指数 ${f.indexChangePct!.toStringAsFixed(2)}%');
  if (parts3.isNotEmpty) b.writeln(parts3.join(' · '));

  if (f.asOf != null) b.writeln('数据日期：${f.asOf}');
  return b.toString().trimRight();
}
