/// 取数路由：**唯一事实源**。
///
/// ## 旧代码的问题
///
/// `MarketRouter.ruleSummary` 写好了规则，但**全工程零引用**——它从没进过模型视野。
/// 模型只能从每个工具的 `promptHint` 里零散拼凑，拼不出「先判断走哪条路」这一步。
/// 结果就是：问外汇它去调 stock_kline，问涨停它去开同花顺。
///
/// ## 这一层做什么
///
/// 把「什么问题走哪条路」压成一张**决策表**，只输出一行结论给模型。
/// 模型不需要理解规则，只需要照表执行。
///
/// 三条路：
///  1. `api`    —— A股/指数/ETF/可转债/北交所 → stock_kline / analyze_chan / stock_levels
///  2. `panel`  —— 用户正看着图、问「这根」「现在」 → chart_context（读面板，不重取）
///  3. `app`    —— 外汇/黄金/港股/美股/期货 → vd_open + vd_observe
library;

/// 三条取数路线。
enum DataRoute {
  /// 本地接口：结构化、可算缠论、可画图。
  api('接口'),

  /// 用户正在看的 K 线面板：读当前状态，不重复取数。
  panel('面板'),

  /// 虚拟屏里的 App：读界面文字，不做结构计算。
  app('虚拟屏');

  const DataRoute(this.label);
  final String label;
}

/// 一次路由决策。`reason` 是给模型看的一句话，必须能直接抄进回答。
class RoutePlan {
  const RoutePlan({
    required this.route,
    required this.kind,
    required this.reason,
    this.code,
    this.app,
    this.tools = const [],
  });

  final DataRoute route;

  /// 标的大类中文名：A股 / 指数 / ETF / 港股 / 外汇 / 黄金 / 期货 / 聚合
  final String kind;

  /// 为什么走这条。一句话，可直接引用。
  final String reason;

  /// 规范化代码（只有 api 路线有）。
  final String? code;

  /// 建议打开的 App（只有 app 路线有）。
  final String? app;

  /// 建议调用的工具名，按顺序。
  final List<String> tools;

  Map<String, dynamic> toJson() => {
    'route': route.name,
    'kind': kind,
    'reason': reason,
    if (code != null) 'code': code,
    if (app != null) 'app': app,
    if (tools.isNotEmpty) 'tools': tools,
  };

  /// 一行给模型的指令。这才是模型真正要读的东西。
  ///
  /// code 可能为 null（按中文名判出的 app 路线），这时不写「代码 null」，
  /// 改成让模型先搜索。
  String get instruction => switch (route) {
    DataRoute.api =>
      code == null
          ? '走接口：${tools.join(' → ')}。这类数据是结构化的，可以算缠论、可以对照多周期。'
          : '走接口：${tools.join(' → ')}。代码 $code。这类数据是结构化的，可以算缠论、可以对照多周期。',
    DataRoute.panel =>
      '走面板：先 chart_context 读用户此刻看到的图，不要重新取数。'
          '用户问「这根」「现在」时，答案必须来自面板当前状态。',
    DataRoute.app =>
      code == null
          ? '走虚拟屏：vd_open「${app ?? '同花顺'}」→ 搜索用户说的品种 → vd_observe 读界面。'
                '这类品种**不做缠论、不做多周期**，读到的数字不要说成接口取的。'
          : '走虚拟屏：vd_open「${app ?? '同花顺'}」→ 搜索「$code」→ vd_observe 读界面。'
                '这类品种**不做缠论、不做多周期**，读到的数字不要说成接口取的。',
  };
}

/// 决策表：问题 → 路线。这是唯一需要维护的地方。
class RouteTable {
  const RouteTable._();

  /// 中文关键词 → 标的类别。顺序即优先级。
  static const _appKeywords = <String, (String kind, String app)>{
    // 外汇
    'usdcny': ('外汇', '同花顺'),
    'eurusd': ('外汇', '同花顺'),
    'usdjpy': ('外汇', '同花顺'),
    '美元': ('外汇', '同花顺'),
    '欧元': ('外汇', '同花顺'),
    '日元': ('外汇', '同花顺'),
    '英镑': ('外汇', '同花顺'),
    '汇率': ('外汇', '同花顺'),
    // 贵金属
    '伦敦金': ('黄金', '同花顺'),
    '现货黄金': ('黄金', '同花顺'),
    'xauusd': ('黄金', '同花顺'),
    '白银': ('白银', '同花顺'),
    '沪金': ('黄金', '同花顺'),
    '沪银': ('白银', '同花顺'),
    // 期货
    '螺纹': ('期货', '同花顺'),
    '铁矿': ('期货', '同花顺'),
    '沪铜': ('期货', '同花顺'),
    '原油': ('期货', '同花顺'),
    '焦炭': ('期货', '同花顺'),
  };

  /// 聚合类问题：答案来自整张市场表，不是一个标的。
  static const _aggregateKeywords = <String, (String topic, String tool)>{
    '涨停': ('limit_up', 'market_overview'),
    '跌停': ('limit_up', 'market_overview'),
    '连板': ('limit_up', 'market_overview'),
    '天梯': ('limit_up', 'market_overview'),
    '炸板': ('limit_up', 'market_overview'),
    '板块': ('sector', 'market_overview'),
    '行业': ('sector', 'market_overview'),
    '概念': ('sector', 'market_overview'),
    '轮动': ('sector', 'market_overview'),
    '成交额': ('rank', 'market_overview'),
    '龙虎榜': ('rank', 'market_overview'),
    '两融': ('margin', 'market_overview'),
    '融资余额': ('margin', 'market_overview'),
    '涨跌家数': ('breadth', 'market_overview'),
    '赚钱效应': ('breadth', 'market_overview'),
    '情绪': ('breadth', 'market_overview'),
    '主线': ('sector', 'market_overview'),
    '题材': ('sector', 'market_overview'),
    '龙头': ('sector', 'market_overview'),
    '热点': ('sector', 'market_overview'),
    '快讯': ('fast_news', 'market_overview'),
    '游资': ('billboard_seats', 'market_overview'),
    '涨停原因': ('limit_up_reason', 'market_overview'),
  };

  /// 用户指向「当前图表」的说法。
  static const _panelHints = ['这根', '这个图', '当前图', '当前指标', '我选中', '现在这个', '图上', '屏幕上'];

  /// 判断一个问题该走哪条路。
  ///
  /// [question] 用户原话（用来判断是否聚合类、是否指向面板）
  /// [symbol] 提取到的标的（可能为空）
  static RoutePlan plan(String? question, String? symbol) {
    final q = (question ?? '').trim().toLowerCase();
    final s = (symbol ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');

    // 1) 指向面板：优先读面板，不重取
    if (q.isNotEmpty && _panelHints.any(q.contains)) {
      return const RoutePlan(
        route: DataRoute.panel,
        kind: '当前图表',
        reason: '用户在问屏幕上这根，直接读面板状态最快也最准',
        tools: ['chart_context'],
      );
    }

    // 2) 有明确标的：先判标的类型
    if (s.isNotEmpty) {
      final byCode = _byCode(s);
      if (byCode != null) return byCode;
      final byWord = _byKeyword(s);
      if (byWord != null) return byWord;
    }

    // 3) 聚合类：没有单一标的，但问题本身指向全市场
    if (q.isNotEmpty) {
      for (final e in _aggregateKeywords.entries) {
        if (q.contains(e.key)) {
          return RoutePlan(route: DataRoute.api, kind: '市场聚合', reason: '「${e.key}」要靠整张市场表，不是一只股票', tools: [e.value.$2]);
        }
      }
      // 4) 问题里有关键词，但没给代码
      final byWord = _byKeyword(q);
      if (byWord != null) return byWord;
    }

    return const RoutePlan(
      route: DataRoute.api,
      kind: '未识别',
      reason: '没有明确标的：先 stock_search 换成代码，再按类型走',
      tools: ['stock_search'],
    );
  }

  /// 按代码判类型。这里是**唯一**的代码分类逻辑。
  ///
  /// 判定顺序不能乱：`usdcny` 同时像「外汇代码」和「us 前缀的美股」，
  /// 先判外汇才不会被美股规则抢走（这是实测踩过的坑）。
  static RoutePlan? _byCode(String s) {
    // 1) 外汇/贵金属代码：6 位字母，且在已知表里
    if (_appKeywords.containsKey(s)) {
      final e = _appKeywords[s]!;
      return RoutePlan(route: DataRoute.app, kind: e.$1, code: s, app: e.$2, reason: '${e.$1}不在本地行情接口覆盖范围，K 线面板也画不出来');
    }

    // 2) 北交所：920 新段 + 4/8 老段 —— 东财有完整 K 线，走接口
    if (RegExp(r'^(bj)?(92\d{4}|4\d{5}|8\d{5})$').hasMatch(s)) {
      return RoutePlan(
        route: DataRoute.api,
        kind: '北交所',
        // 到这里 s 可能带 bj 也可能不带，统一补上
        code: s.startsWith('bj') ? s : 'bj$s',
        reason: '北交所在东财 push2his 上有完整前复权 K 线，可以画图算缠论',
        tools: ['analyze_chan', 'stock_kline'],
      );
    }

    // 港股：腾讯有 hk 前缀行情，但面板不画，走 App
    if (RegExp(r'^hk\d{4,5}$').hasMatch(s)) {
      return RoutePlan(route: DataRoute.app, kind: '港股', code: s, app: '同花顺', reason: '港股 K 线面板不画，走虚拟屏读界面');
    }

    // 美股
    if (s.startsWith('us') && s.length > 2) {
      return RoutePlan(route: DataRoute.app, kind: '美股', code: s, app: '同花顺', reason: '美股 K 线面板不画，走虚拟屏读界面');
    }

    // 沪深代码
    if (RegExp(r'^(sh|sz)?\d{6}$').hasMatch(s)) {
      final six = s.replaceAll(RegExp(r'^(sh|sz|bj)'), '');
      final kind = _kindOfSix(six);
      return RoutePlan(
        route: DataRoute.api,
        kind: kind,
        code: s,
        reason: '$kind 在本地接口覆盖范围内，面板能画、能算缠论',
        tools: ['analyze_chan', 'stock_kline'],
      );
    }

    return null;
  }

  /// 6 位代码 → 中文类别。**按代码段判，不按首位数字猜。**
  static String _kindOfSix(String six) {
    // 指数（白名单，避免 000688 被当成个股）
    const indexSh = {'000300', '000688', '000852', '000905', '000906', '000016', '000010'};
    if (indexSh.contains(six)) return '指数';
    if (six.startsWith('399')) return '指数';

    // 可转债
    if (RegExp(r'^1(1[0138]|32)').hasMatch(six)) return '沪市可转债';
    if (RegExp(r'^12[378]').hasMatch(six)) return '深市可转债';

    // 基金
    if (RegExp(r'^5[0156-8]').hasMatch(six)) return '沪市ETF';
    if (RegExp(r'^1[5-8]').hasMatch(six)) return '深市ETF';

    // 股票
    if (six.startsWith('688')) return '科创板';
    if (six.startsWith('300') || six.startsWith('301')) return '创业板';
    if (six.startsWith('6')) return '沪市A股';
    if (six.startsWith('0') || six.startsWith('2') || six.startsWith('3')) return '深市A股';
    return 'A股';
  }

  /// 按关键词判。
  ///
  /// ★ `code` 一律给 null：这里的 `s` 是中文名或英文词（「伦敦金」「usdcny」），
  /// 不是规范化代码。传下去会让下游 `normalize()` 报「无法识别」。
  /// 真正的代码由工具层用 stock_search 换出来。
  static RoutePlan? _byKeyword(String s) {
    for (final e in _appKeywords.entries) {
      if (s.contains(e.key)) {
        return RoutePlan(
          route: DataRoute.app,
          kind: e.value.$1,
          app: e.value.$2,
          reason: '${e.value.$1}不在本地行情接口覆盖范围，K 线面板也画不出来',
        );
      }
    }
    // 指数中文名
    const indexNames = {
      '上证指数': 'sh000001',
      '深证成指': 'sz399001',
      '创业板指': 'sz399006',
      '科创50': 'sh000688',
      '沪深300': 'sh000300',
      '中证500': 'sh000905',
      '中证1000': 'sh000852',
      '北证50': 'bj899050',
    };
    for (final e in indexNames.entries) {
      if (s.contains(e.key)) {
        return RoutePlan(
          route: DataRoute.api,
          kind: '指数',
          code: e.value,
          reason: '指数在接口覆盖范围内，面板能画',
          tools: ['stock_kline'],
        );
      }
    }
    return null;
  }
}
