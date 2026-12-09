/// 对话页底部的 K 线面板：可展开 / 可缩回，展开时占内容区一部分高度。
///
/// 功能对齐 Eta 问股的 K 线面板：
///  - 级别切换：周 / 日 / 60 / 30 / 15 / 5
///  - 主图指标：MA、BOLL、缠论中枢、空心 K
///  - 副图指标：成交量、MACD、KDJ、RSI（互斥显示一个）
///
/// 交互形式保持不变：收起态是一行胶囊，点击展开；展开后可再点收起。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/paths.dart';
import '../../stock/chan_cache.dart';
import '../../stock/chan_fractal.dart';
import '../../stock/chanlun.dart';
import '../../stock/chart_context.dart';
import '../../stock/data_quality.dart';
import '../../stock/indicators.dart';
import '../../stock/chart_shapes.dart';
import '../../stock/shape_colors.dart';
import '../../stock/shape_store.dart';
import '../../stock/minute.dart';
import '../../stock/stock_bridge.dart';
import '../../stock/stock_source.dart';
import '../../stock/watchlist_store.dart';
import '../../stock/emotion_cycle.dart';
import '../../stock/mainline.dart';
import '../../stock/market_source.dart';

import 'chart_gesture.dart';
import 'stock_search_sheet.dart';
import 'multi_period_view.dart';
import 'formula_screener_panel.dart';
import 'watchlist_drawer.dart';

/// 主图指标键，顺序与 Eta 的 `MAIN_IND_KEYS` 一致。
const mainIndKeys = ['MA', 'BOLL', 'CHAN', 'HOLLOW'];

/// 副图指标键，顺序与 Eta 的 `SUB_IND_KEYS` 一致。
const subIndKeys = ['VOL', 'MACD', 'KDJ', 'RSI'];

/// 周期顺序与 Eta 的 LEVELS 一致，末尾补 month（Eta 没有，本项目保留）。
/// `minute` 是分时，走独立取数通道，不参与缠论计算。
const _periodLabels = <String, String>{
  'minute': '分时',
  'day': '日',
  'week': '周',
  'month': '月',
  'm60': '60',
  'm30': '30',
  'm15': '15',
  'm5': '5',
};

String indLabel(String key, {bool hollow = false}) => switch (key) {
  'MA' => 'MA',
  'BOLL' => 'BOLL',
  'CHAN' => '缠论',
  'HOLLOW' => hollow ? '空心K' : '实心K',
  'VOL' => '成交量',
  _ => key,
};

/// 面板没记住上次选择时用的默认标的：上证指数。
const String defaultPanelSymbol = 'sh000001';

/// 面板状态：级别、指标开关、是否展开。
class StockPanelState extends ChangeNotifier {
  StockPanelState({this._symbol = defaultPanelSymbol, this._period = 'day'});

  String _symbol;
  String _period;
  bool _expanded = false;

  /// 面板高度（逻辑像素）。null = 用默认高度（屏幕的 54%，上限 380）。
  /// 用户拖过顶部把手之后才有值，之后跨会话记住。
  double? _height;
  double? get height => _height;

  /// 拖拽调高度。范围由调用方给，这里只做兜底夹取。
  void setHeight(double v, {double min = 160, double max = 900}) {
    final h = v.clamp(min, max);
    if (_height != null && (_height! - h).abs() < 0.5) return;
    _height = h;
    notifyListeners();
    unawaited(_persist());
  }

  /// 主图指标开关。MA 默认开。
  final Map<String, bool> mainOn = {
    'MA': true,
    'BOLL': false,
    'CHAN': true,
    'HOLLOW': false,
  };

  /// 缠论图层细分开关（笔/中枢/背驰/买卖点/分型）。
  /// 总开关是 mainOn['CHAN']，这里只在其打开时生效。
  final Map<String, bool> chanLayers = {
    'PEN': true,
    'BOX': true,
    'DIV': true,
    'POINT': true,
    'FRACTAL': false,
  };

  bool isLayerOn(String k) => chanLayers[k] ?? false;

  void toggleLayer(String k) {
    chanLayers[k] = !(chanLayers[k] ?? false);
    notifyListeners();
    unawaited(_persist());
  }

  /// 副图指标：可多选，空集表示只显示主图。
  final Set<String> _subOn = {'VOL'};

  String get symbol => _symbol;
  String get period => _period;
  bool get expanded => _expanded;

  /// 当前开启的副图指标（按固定顺序返回，避免切换时面板顺序跳动）。
  List<String> get subInds => [
    for (final k in subIndKeys)
      if (_subOn.contains(k)) k,
  ];

  bool isSubOn(String key) => _subOn.contains(key);

  /// 点一下切换；不选任何副图时面板只留主图。
  void toggleSub(String key) {
    if (!_subOn.remove(key)) _subOn.add(key);
    notifyListeners();
  }

  void expand() {
    if (_expanded) return;
    _expanded = true;
    notifyListeners();
  }

  void collapse() {
    if (!_expanded) return;
    _expanded = false;
    notifyListeners();
  }

  void toggle() => _expanded ? collapse() : expand();

  /// 最近一次解析到的股票名，联动切股时有值。
  String? _name;
  String? get name => _name;

  /// 联动用：确保面板展开（幂等）。
  void ensureExpanded() {
    if (_expanded) return;
    _expanded = true;
    notifyListeners();
  }

  void setSymbol(String v, {String? name}) {
    final s = v.trim();
    if (s.isEmpty) return;
    if (s == _symbol && name == null) return;
    final changed = s != _symbol;
    _symbol = s;
    if (name != null && name.trim().isNotEmpty) {
      _name = name.trim();
    } else if (changed) {
      // 换了股票却没带名字：必须清掉，否则会显示上一只的名字，比显示代码更糟。
      _name = null;
    }
    notifyListeners();
    unawaited(_persist());
  }

  /// 记住当前标的与周期，下次启动恢复。
  ///
  /// 用 `AppPaths.support` 下的一个小文件，不引入新依赖。
  /// 写失败只影响「下次启动记不住」，不影响本次使用。
  Future<void> _persist() async {
    try {
      final f = File('${AppPaths.support.path}/stock_panel.json');
      await f.parent.create(recursive: true);
      await f.writeAsString(
        jsonEncode({
          'symbol': _symbol,
          'period': _period,
          if (_name != null) 'name': _name,
          if (_height != null) 'height': _height,
          'layers': chanLayers,
        }),
        flush: true,
      );
    } catch (_) {}
  }

  /// 冷启动时按代码补名字。
  ///
  /// 只给收起态显示用；失败就算了（显示代码也比显示上一只的名字强）。
  Future<void> _fetchName(String symbol) async {
    try {
      final quote = await sharedStockSource.quote(symbol);
      final n = quote.name.trim();
      if (n.isEmpty) return;
      if (_symbol != symbol) return;
      _name = n;
      notifyListeners();
      unawaited(_persist());
    } catch (_) {
      // 取不到就继续显示代码
    }
  }

  /// 启动时恢复上次看的标的。没有记录时保持默认（上证指数）。
  Future<void> restore() async {
    try {
      final f = File('${AppPaths.support.path}/stock_panel.json');
      if (!await f.exists()) return;
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return;
      final j = jsonDecode(raw);
      if (j is! Map) return;
      final sym = j['symbol']?.toString();
      final per = j['period']?.toString();
      final nm = j['name']?.toString();
      if (sym != null && sym.isNotEmpty) _symbol = sym;
      // 文件可能被改坏或来自旧版本：只接受已知周期，否则保持默认
      if (per != null && _periodLabels.containsKey(per)) _period = per;
      if (nm != null && nm.isNotEmpty) _name = nm;
      // 老版本存的文件里没有 name：补一次，否则收起态永远显示代码。
      if (_name == null || _name!.isEmpty) {
        final fromWatch = WatchlistStore.instance.nameOf(_symbol);
        if (fromWatch != null && fromWatch.isNotEmpty) {
          _name = fromWatch;
        } else {
          unawaited(_fetchName(_symbol));
        }
      }
      // 高度只接受合理区间：文件被改坏时不要把面板撑成 0 或整屏
      final h = j['height'];
      if (h is num && h.isFinite) {
        final v = h.toDouble();
        if (v >= 160 && v <= 2000) _height = v;
      }
      // 图层开关：只认已知 key 的布尔值，其它忽略
      final ly = j['layers'];
      if (ly is Map) {
        for (final k in chanLayers.keys.toList()) {
          final v = ly[k];
          if (v is bool) chanLayers[k] = v;
        }
      }
      notifyListeners();
    } catch (_) {
      // 记录损坏就用默认值
    }
  }

  void setPeriod(String v) {
    if (v == _period) return;
    _period = v;
    notifyListeners();
  }

  void toggleMain(String key) {
    mainOn[key] = !(mainOn[key] ?? false);
    notifyListeners();
  }

  bool get showMA => mainOn['MA'] ?? false;
  bool get showBoll => mainOn['BOLL'] ?? false;
  bool get showChan => mainOn['CHAN'] ?? false;
  bool get hollow => mainOn['HOLLOW'] ?? false;
}

/// 全局单例：会话之间共用一个面板。
final stockPanel = StockPanelState();

/// 面板刷新画线的钩子。工具层画完线后调用，面板会重新读一次。
VoidCallback? _shapesRefreshHook;

/// 注册画线刷新钩子（由面板自身在挂载时设置）。
void setShapesRefreshHook(VoidCallback? fn) => _shapesRefreshHook = fn;

/// 通知可能有新画线（工具层调用）。
void notifyShapesChanged() => _shapesRefreshHook?.call();

/// 把面板接到工具层的桥：模型调用 stock_panel_show 时走这里。
class _PanelRequest implements StockPanelRequest {
  @override
  Future<bool> show(String code, {String? period}) async {
    stockPanel.ensureExpanded();
    // 名字从本地自选里蹭一个：收起态要显示名称，面板自己不联网。
    stockPanel.setSymbol(code, name: WatchlistStore.instance.nameOf(code));
    if (period != null && period.isNotEmpty) stockPanel.setPeriod(period);
    return true;
  }

  @override
  bool get visible => stockPanel.expanded;

  @override
  String? get currentSymbol => stockPanel.symbol;

  @override
  String? get currentPeriod => stockPanel.period;

  @override
  void refreshShapes() => notifyShapesChanged();

  @override
  Future<ChartContext?> snapshot() => _StockChartPanelState.buildSnapshot();
}

/// App 启动时调用一次，把真实实现交给工具层。
void installStockPanelBridge() {
  installStockPanelRequest(_PanelRequest());
}

class StockChartPanel extends StatefulWidget {
  const StockChartPanel({
    super.key,
    required this.state,
    this.source,
    this.onAsk,
    this.maxHeight = 380,
  });

  final StockPanelState state;

  /// 「问这根 K 线」把拼好的问句交给对话区。
  final void Function(String text)? onAsk;

  /// 与工具层共用的数据源；传 null 时面板自建一个。
  final StockSource? source;
  final double maxHeight;

  @override
  State<StockChartPanel> createState() => _StockChartPanelState();
}

class _StockChartPanelState extends State<StockChartPanel> {
  StockSource? _ownSource;
  KlineSeries? _series;
  MinuteSeries? _minute;
  ChanResult? _chan;
  Quote? _quote;
  String? _error;

  /// 后台刷新失败的原文。null = 上次刷新成功或还没刷新过。
  /// 拿它跟 [_series.fromCache] 一起判断「屏幕上这份数据是不是陈的」。
  String? _refreshError;
  bool _loading = false;
  String _lastKey = '';

  final _viewport = ChartViewport();
  final _cross = CrosshairState();

  /// 当前挂载的面板实例。工具层通过它取上下文快照。
  /// 只会有一个（对话页只有一个 K 线面板）。
  static _StockChartPanelState? _active;

  /// 当前指针指向的 K 线索引（用于「问这根」和顶部数值条）。
  int _focus = -1;

  /// 市场横幅：情绪阶段 + 主线。两者都拿不到就不显示（缺失即沉默）。
  EmotionFacts? _emotion;
  MainlineResult? _mainline;
  bool _bannerTried = false;

  /// 自选抽屉是否展开。
  bool _drawerOpen = false;

  /// 公式选股面板是否打开。
  bool _screenerOpen = false;

  /// 多周期对照视图是否打开。
  ///
  /// 与「展开/收起」是两件事：对照视图是同一只股票的另一种看法，
  /// 关掉它应该回到原来的单周期面板，而不是把面板也收起来。
  bool _multiView = false;

  /// 当前图的画线。
  List<ChartShape> _shapes = const [];

  final _watch = WatchlistStore.instance;

  bool get _isMinute => widget.state.period == 'minute';

  StockSource get _src => widget.source ?? (_ownSource ??= sharedStockSource);

  @override
  void initState() {
    super.initState();
    _active = this;
    widget.state.addListener(_onStateChanged);
    unawaited(_watch.load());
    // AI 画完线会触发这个回调，重新读一次
    setShapesRefreshHook(_reloadShapesSilently);
    if (widget.state.expanded) _load();
    unawaited(_loadBanner());
  }

  @override
  void dispose() {
    // 只在确实是自己时才清，避免页面重建时把新实例的引用清了
    if (identical(_active, this)) _active = null;
    // ★ 不要在这里 setShapesRefreshHook(null)：
    //   页面重建时新面板会先注册 hook，旧面板的 dispose 随后把它清掉，
    //   结果 AI 画完线新面板收不到通知。
    //   _reloadShapesSilently 里有 mounted 检查，旧实例被调用也只会直接返回。
    widget.state.removeListener(_onStateChanged);
    // 共享数据源不关：其他面板/工具还在用同一条连接与缓存。
    super.dispose();
  }

  /// 市场横幅：情绪 + 主线，best-effort。任何一步失败都不显示（缺失即沉默）。
  ///
  /// ★ widget 测试里不发起网络请求：否则未完成的请求会留下 pending Timer，
  ///   把与该面板无关的测试拖挂（实测 chat_edit_ui_test 因此失败）。
  Future<void> _loadBanner() async {
    if (_bannerTried) return;
    _bannerTried = true;
    if (WidgetsBinding.instance.runtimeType.toString() !=
        'WidgetsFlutterBinding')
      return;
    try {
      final m = MarketSource();
      EmotionFacts? emo;
      try {
        final br = await m.breadth();
        final lad = await m.boardLadder();
        if (br.advance != null || br.limitUp != null) {
          emo = EmotionFacts.from(
            EmotionInput(
              limitUp: br.limitUp ?? lad.limitUp,
              limitDown: br.limitDown,
              maxBoards: lad.maxBoards,
              boardCount2Plus: lad.boards2Plus,
              advance: br.advance,
              decline: br.decline,
            ),
          );
        }
      } catch (_) {}
      MainlineResult? ml;
      try {
        ml = await MainlineScanner.scan(topSectors: 6);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _emotion = emo;
        _mainline = ml;
      });
    } catch (_) {
      // 整条横幅取不到就不显示
    }
  }

  void _onStateChanged() {
    if (!mounted) return;
    if (widget.state.expanded) {
      final key = '${widget.state.symbol}|${widget.state.period}';
      if (key != _lastKey) _load();
    }
    setState(() {});
  }

  Future<void> _load() async {
    final key = '${widget.state.symbol}|${widget.state.period}';
    _lastKey = key;
    setState(() {
      _loading = true;
      _error = null;
      _focus = -1;
      _cross.clear();
      // ★ 必须清掉上一只的行情：新股取数失败时如果留着旧值，
      //   面板会显示「A 股的价格 + B 股的 K 线」，比空白更误导。
      _quote = null;
    });

    // 行情卡与主数据并行取，互不阻塞。走缓存版，避免每切一次都打一次请求。
    unawaited(
      _src
          .quoteCached(widget.state.symbol)
          .then((q) {
            if (!mounted || _lastKey != key) return;
            setState(() => _quote = q);
          })
          .catchError((Object _) {}),
    );

    try {
      if (_isMinute) {
        // 分时：独立通道，不算缠论（与 Eta 一致）。
        final m = await _src.minuteCached(widget.state.symbol);
        if (!mounted || _lastKey != key) return;
        _viewport.showAll(m.points.length);
        setState(() {
          _minute = m;
          _series = null;
          _chan = null;
          _loading = false;
        });
        return;
      }

      final s = await _src.klineCached(
        widget.state.symbol,
        period: widget.state.period,
        // 后台刷新拿到新数据时静默替换，不重算视口（用户可能正在缩放）
        onRefresh: (fresh) => _applyFreshData(fresh, key),
        // 刷新失败不能装没事：界面要继续标着「这是缓存」，而不是假装实时
        onRefreshFailed: (err) {
          if (mounted && _lastKey == key) setState(() => _refreshError = err);
        },
      );
      if (!mounted || _lastKey != key) return;
      ChanResult? ch;
      if (widget.state.showChan) {
        final formula = await _formula();
        // ★ 计算可能耗时（几百毫秒），这期间用户可能已经切股。
        //   不校验就会用旧数据的根数重置视口，把新股票的视口弄乱。
        if (!mounted || _lastKey != key) return;
        // 走共享缓存：和 analyze_chan 用的是同一份结果，
        // 避免「图上画的中枢」和「模型说的中枢」是两次独立计算。
        ch = analyzeShared(
          s.bars,
          formula,
          period: s.period,
          symbol: s.symbol,
          name: s.name,
        );
      }
      if (!mounted || _lastKey != key) return;
      _viewport.reset(s.bars.length);
      final shapes = await ShapeStore.instance.load(
        s.symbol,
        s.period,
        currentBarDate: barDateOf(s.last.t),
        currentStamp: s.last.t,
        intraday: minutesOfPeriod(s.period) != null,
      );
      if (!mounted || _lastKey != key) return;
      setState(() {
        _series = s;
        _minute = null;
        _chan = ch;
        _shapes = shapes;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// 缠论开关键变化时，按需补算或丢弃中枢结果。
  void _syncChan() {
    final s = _series;
    if (s == null) return;
    if (!widget.state.showChan) {
      if (_chan != null) setState(() => _chan = null);
      return;
    }
    if (_chan == null) {
      _formula().then((f) {
        if (!mounted) return;
        setState(
          () => _chan = analyzeShared(
            s.bars,
            f,
            period: s.period,
            symbol: s.symbol,
            name: s.name,
          ),
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (!widget.state.expanded) {
      return _CollapsedBar(state: widget.state, onTap: widget.state.expand);
    }

    final screenH = MediaQuery.sizeOf(context).height;
    final defaultH = math.min(widget.maxHeight, screenH * 0.54);
    // 上限留出一截给输入框和消息区，别让 K 线把整个对话页吃掉
    final maxH = screenH * 0.78;
    final height = (widget.state.height ?? defaultH).clamp(160.0, maxH);

    return Container(
      height: height,
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Column(
            children: [
              _PanelDragHandle(
                onDrag: (dy) =>
                    widget.state.setHeight(height - dy, min: 160, max: maxH),
              ),
              _PeriodRow(
                state: widget.state,
                onCollapse: widget.state.collapse,
                onAskBar: _canAsk ? _askAboutFocus : null,
                onAskStructure: (_canAsk && _chanHitAt(_focusIdx) != null)
                    ? _askAboutStructure
                    : null,
                onClearShapes: _shapes.isEmpty ? null : _clearShapes,
                onSearch: _openSearch,
                onAddToWatch: _addCurrentToWatch,
                onWatchlist: () => setState(() => _drawerOpen = !_drawerOpen),
                watchlistActive: _drawerOpen,
              ),
              if (_quote != null || _focusBar != null)
                _QuoteBar(
                  quote: _quote,
                  focusBar: _focusBar,
                  focusDate: _focusDate,
                ),
              if (_emotion != null || _mainline != null)
                _MarketBanner(emotion: _emotion, mainline: _mainline),
              if (_dataNoticeText() != null) _dataNotice(scheme),
              _IndBar(
                state: widget.state,
                onChange: _syncChan,
                onAskIndicator: _askAboutIndicator,
              ),
              if (!_multiView)
                _ActionBar(
                  onAnalyze: _series == null ? null : _askAnalyzeTrend,
                  onCompare: _series == null
                      ? null
                      : () => setState(() => _multiView = true),
                  onScanWatch: _scanWatchlist,
                  onScreener: () => setState(() => _screenerOpen = true),
                  onAsk: widget.onAsk,
                ),
              Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
              Expanded(child: _buildBody(scheme)),
            ],
          ),
          if (_screenerOpen)
            Positioned.fill(
              child: FormulaScreenerPanel(
                onPick: (code, name) {
                  setState(() => _screenerOpen = false);
                  widget.state.setSymbol(code, name: name);
                },
                onClose: () => setState(() => _screenerOpen = false),
              ),
            ),
          if (_drawerOpen)
            Positioned.fill(
              child: WatchlistDrawer(
                store: _watch,
                currentCode: widget.state.symbol,
                onPick: (code, name) {
                  setState(() => _drawerOpen = false);
                  widget.state.setSymbol(code, name: name);
                },
                onClose: () => setState(() => _drawerOpen = false),
              ),
            ),
        ],
      ),
    );
  }

  /// 后台刷新的新数据到了：只换数据，不动视口。
  ///
  /// 用户可能正在缩放或看某一段历史，这时候重置视口会把他弹回最新。
  Future<void> _applyFreshData(KlineSeries fresh, String key) async {
    if (!mounted || _lastKey != key) return;
    ChanResult? ch;
    if (widget.state.showChan) {
      ch = analyzeShared(
        fresh.bars,
        await _formula(),
        period: fresh.period,
        symbol: fresh.symbol,
        name: fresh.name,
      );
    }
    if (!mounted || _lastKey != key) return;
    setState(() {
      _series = fresh;
      _refreshError = null;
      _chan = ch;
    });
  }

  /// 一键擦除当前这张图的画线（只擦「这条代码 + 这个周期」那一组）。
  ///
  /// 不做二次确认：AI 画的东西本来就是可再生的，多一步弹窗反而碍事。
  Future<void> _clearShapes() async {
    final s = _series;
    final symbol = s?.symbol ?? widget.state.symbol;
    final period = widget.state.period;
    await ShapeStore.instance.clear(symbol, period);
    if (!mounted) return;
    setState(() => _shapes = const []);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text('已清除 $symbol ${_periodLabels[period] ?? period} 图的画线'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  /// 数据提示条要说的那句话。没有可说的就返回 null（整条不占位）。
  ///
  /// 三件事按严重程度排序，只显示最要紧的一条：
  ///  1. 数据本身有毛病（OHLC 自洽性、重复日期等）
  ///  2. 用的是备源，复权口径变了
  ///  3. 数据显示的是缓存，刷新还失败了
  String? _dataNoticeText() {
    final s = _series;
    if (s == null) return null;

    final q = s.quality;
    if (!q.ok) return '数据异常：${q.issues.first}';

    if (s.isFallback) {
      final why = s.fallbackReason;
      return '已切到备源（${s.source}，${s.adjust}）'
          '${why == null ? '' : ' · 主源失败'}，除权日附近会有跳空';
    }

    if (s.fromCache) {
      final age = s.cacheAge;
      final stale = age == null || age.inSeconds >= 90;
      if (stale) {
        final err = _refreshError;
        final aged = age == null ? '上次的缓存' : '${humanAge(age)}的缓存';
        return err == null ? '显示的是$aged，正在后台刷新' : '刷新失败（$err），显示的是$aged';
      }
    }
    return null;
  }

  Widget _dataNotice(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 3),
      child: Row(
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 11,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 3),
          Expanded(
            child: Text(
              _dataNoticeText() ?? '',
              style: TextStyle(fontSize: 9, color: scheme.onSurfaceVariant),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  /// 长按指标 → 问「这个指标现在说明什么」。
  ///
  /// 直接把这根 K 线在该指标上的具体数值带上，模型不用再调一次工具，
  /// 回答也能引用真实数字而不是泛泛而谈。
  void _askAboutIndicator(String key) {
    if (key == 'HOLLOW') return; // 空心K 是画法开关，不是指标

    final s = _series;
    if (s == null || s.bars.isEmpty) return;
    final idx = _focusIdx >= 0 && _focusIdx < s.bars.length
        ? _focusIdx
        : s.bars.length - 1;
    final bar = s.bars[idx];
    final label = _periodLabels[widget.state.period] ?? widget.state.period;

    final buf = StringBuffer();

    // 缠论不是「数值指标」，单独问结构
    if (key == 'CHAN') {
      final ch = _chan;
      buf.write('请基于缠论结构解读 ${s.name}(${s.symbol}) 的 $label 走势：');
      if (ch == null) {
        buf.write('当前还没算出结构，请先确认数据是否足够。');
      } else {
        buf
          ..write(
            '笔 ${ch.pens.length} 个、中枢 ${ch.boxes.length} 个、'
            '背驰 ${ch.signals.length} 个、买卖点 ${ch.points.length} 个',
          )
          ..write('，现价${ch.stats.boxPosition ?? '位置未知'}。');
        if (ch.boxes.isNotEmpty) {
          final b = ch.boxes.last;
          buf.write(
            '最后中枢 ${b.tag}[${b.s}-${b.e}] '
            'ZG=${b.zg.toStringAsFixed(2)}/ZD=${b.zd.toStringAsFixed(2)}。',
          );
        }
        if (ch.unknownFunctions.isNotEmpty) {
          buf.write(
            '注意公式有未实现函数（${ch.unknownFunctions.take(3).join('、')}），结构可能不完整。',
          );
        }
      }
      buf.write('\n现在这个结构说明什么？');
      widget.onAsk?.call(buf.toString());
      return;
    }

    // 其余指标：算出这一根的具体值
    final subs = <String>[
      if (key == 'VOL' || key == 'MACD' || key == 'KDJ' || key == 'RSI') key,
    ];
    final ind = indicatorValuesAt(
      s.bars,
      idx,
      includeMa: key == 'MA',
      includeBoll: key == 'BOLL',
      subs: subs,
    );

    final paramKeys = <String>[
      if (key == 'VOL') 'VOLMA',
      if (key != 'VOL') key,
    ];
    final params = indicatorParamLine(paramKeys);

    buf
      ..write('请解读 ${s.name}(${s.symbol}) 的 ${indLabel(key)} 指标')
      ..write(params.isEmpty ? '' : '（参数 $params）')
      ..write('在 ${bar.t} 这根 $label K线（收 ${bar.c.toStringAsFixed(2)}）上的表现：')
      ..write(ind.renderText())
      ..write('。');

    if (ind.values.values.every((v) => v == null)) {
      buf.write('\n（该指标在当前根还没有有效值，可能是数据不足）');
    }
    buf.write('\n现在这个指标说明什么？');
    widget.onAsk?.call(buf.toString());
  }

  /// 给工具层用的上下文快照。
  ///
  /// 只在模型真的问「当前图表」时才被调用，所以这里可以稍微多算一点
  /// （指标值要跑一遍 MA/BOLL/MACD），但也不该被高频轮询。
  static Future<ChartContext?> buildSnapshot() async => _active?._snapshot();

  Future<ChartContext?> _snapshot() async {
    if (!mounted) return null;

    final st = widget.state;

    // 分时：结构完全不同，单独组织
    final m = _minute;
    if (m != null) {
      return ChartContext(
        symbol: m.symbol,
        name: m.name,
        period: 'minute',
        source: 'tencent',
        barCount: m.points.length,
        lastDate: m.date,
        lastBarIsToday: _isToday(m.date),
        visibleStart: 0,
        visibleCount: m.points.length,
        minuteInfo: m,
      );
    }

    final s = _series;
    if (s == null || s.bars.isEmpty) return null;

    // 选中那根：优先十字光标，其次最后一次点选
    final idx = _focusIdx;
    final hasCursor = idx >= 0 && idx < s.bars.length;
    final bar = hasCursor ? s.bars[idx] : null;

    final main = <String>[];
    for (final k in mainIndKeys) {
      if (st.mainOn[k] ?? false) main.add(indLabel(k, hollow: st.hollow));
    }
    final subs = st.subInds;

    IndicatorValues? ind;
    if (hasCursor) {
      ind = indicatorValuesAt(
        s.bars,
        idx,
        includeMa: st.showMA,
        includeBoll: st.showBoll,
        subs: subs,
      );
    }

    final warnings = <String>[];
    if (s.isFallback) {
      warnings.add('当前用的是备源（${s.source}），${s.adjust}，除权日有跳空，缠论可能多出假信号');
      final why = s.fallbackReason;
      if (why != null) warnings.add('主源失败原因：$why');
    }
    if (s.clock.closed == false) {
      warnings.add('最后一根还没收盘，高开低收还会变，别把它当成收盘价');
    }

    return ChartContext(
      symbol: s.symbol,
      name: s.name,
      period: s.period,
      source: s.source,
      // 复权口径 / 收盘状态 / 缓存与质量：都来自数据层，不在界面里重新猜一遍
      adjust: s.adjust,
      closed: s.clock.closed,
      dataAge: s.clock.age == null ? null : humanAge(s.clock.age!),
      fromCache: s.fromCache,
      cacheAge: s.cacheAge == null ? null : humanAge(s.cacheAge!),
      qualityIssues: s.quality.issues,
      refreshError: _refreshError,
      barCount: s.length,
      lastDate: s.last.t,
      lastBarIsToday: _isToday(s.last.t),
      visibleStart: _viewport.start,
      visibleCount: _viewport.visible,
      cursorIndex: hasCursor ? idx : null,
      cursorBar: bar,
      cursorIndicators: ind,
      mainIndicators: main,
      subIndicators: subs,
      penCount: _chan?.pens.length ?? 0,
      boxCount: _chan?.boxes.length ?? 0,
      signalCount: _chan?.signals.length ?? 0,
      pointCount: _chan?.points.length ?? 0,
      chanBoxPosition: _chan?.stats.boxPosition,
      chanUnknownFunctions: _chan?.unknownFunctions ?? const [],
      warnings: warnings,
    );
  }

  /// K 线时间戳是否就是今天（说明最后一根可能还没收盘）。
  static bool _isToday(String stamp) {
    final now = DateTime.now();
    final y = now.year.toString().padLeft(4, '0');
    final mo = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    final today = '$y-$mo-$d';
    final compact = '$y$mo$d';
    return stamp.startsWith(today) || stamp.startsWith(compact);
  }

  /// 静默重读画线：AI 刚画完时调用，不重取 K 线。
  Future<void> _reloadShapesSilently() async {
    // 收起状态下不重载：省一次读盘和重建
    if (!mounted || !widget.state.expanded) return;
    final s = _series;
    final shapes = await ShapeStore.instance.load(
      s?.symbol ?? widget.state.symbol,
      widget.state.period,
      currentBarDate: s == null || s.bars.isEmpty ? null : barDateOf(s.last.t),
      currentStamp: s == null || s.bars.isEmpty ? null : s.last.t,
      intraday: minutesOfPeriod(widget.state.period) != null,
    );
    if (!mounted) return;
    setState(() => _shapes = shapes);
  }

  /// 打开搜索浮层，选中后切股。
  Future<void> _openSearch() async {
    final hit = await showStockSearch(context, _src.search);
    if (!mounted || hit == null) return;
    widget.state.setSymbol(hit.fullCode, name: hit.name);
  }

  /// 把当前股票加进自选（默认第一个分组）。
  Future<void> _addCurrentToWatch() async {
    final s = _series;
    final name = s?.name ?? _quote?.name ?? widget.state.symbol;
    await _watch.add(widget.state.symbol, name);
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text('已加入自选：$name'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  /// 当前关注的那根 K 线：优先十字光标，其次最后一次点选。
  int get _focusIdx => _cross.active ? _cross.index : _focus;

  Bar? get _focusBar {
    final s = _series;
    if (s == null) return null;
    final i = _focusIdx;
    if (i < 0 || i >= s.bars.length) return null;
    return s.bars[i];
  }

  String? get _focusDate {
    final s = _series;
    if (s == null) return null;
    final i = _focusIdx;
    if (i < 0 || i >= s.bars.length) return null;
    return s.bars[i].t;
  }

  bool get _canAsk => _focusBar != null;

  /// 当前面板的周期中文名，拼问句用。
  String get _periodLabel =>
      _periodLabels[widget.state.period] ?? widget.state.period;

  /// 「分析走势」：把当前标的与周期交给 AI，走和手动输入同一条路径。
  ///
  /// 刻意**不**在本地先算一遍再发结论——那样界面上的结论和 AI 的结论
  /// 会变成两套。这里只提供「看什么」，判断交给模型用工具自己取。
  void _askAnalyzeTrend() {
    final s = _series;
    if (s == null || s.bars.isEmpty) return;
    final last = s.last;
    final ch = _chan;
    final buf = StringBuffer()
      ..write('请分析 ${s.name}(${s.symbol}) 的$_periodLabel走势。')
      ..write('\n当前数据：${s.bars.length} 根，截至 ${last.t}，')
      ..write('收 ${last.c.toStringAsFixed(2)}。');
    if (ch != null) {
      buf.write('\n图上已有缠论结构：${ch.pens.length} 笔、${ch.boxes.length} 中枢');
      if (ch.points.isNotEmpty) {
        final p = ch.points.last;
        buf.write('，最近买卖点 ${p.label} @${p.price.toStringAsFixed(2)}');
      }
      buf.write('。');
    }
    if (s.isFallback) buf.write('\n（行情走备源 ${s.source}，${s.adjust}）');
    buf.write('\n请给结论、关键位置和失效条件。');
    widget.onAsk?.call(buf.toString());
  }

  /// 「扫描自选」：把自选股交给 scan_stocks（symbols 留空即巡检）。
  ///
  /// 自选为空时不发问句——发了模型也只能回一句「没有自选股」，
  /// 不如在本地直接说清楚，少一轮往返。
  Future<void> _scanWatchlist() async {
    final ask = widget.onAsk;
    if (ask == null) return;
    await _watch.load();
    final items = _watch.items;
    if (items.isEmpty) {
      ask('请扫描我的自选股。');
      return;
    }
    ask('请扫描我的自选股（共 ${items.length} 只），挑出值得深入看的几只，说明触发原因和风险。');
  }

  /// 把选中那根的完整数据拼成一句话问 AI（与 Eta 的「问 Eta 这根 K 线」同构）。
  void _askAboutFocus() {
    final b = _focusBar;
    final s = _series;
    if (b == null || s == null) return;
    final idx = _focusIdx;
    final label = _periodLabels[widget.state.period] ?? widget.state.period;

    // 把指标值直接带上：用户点「问这根」就是想知道这一根的含义，
    // 如果还要模型再调一次工具拿指标，多一轮往返且容易漏。
    final ind = indicatorValuesAt(
      s.bars,
      idx,
      includeMa: widget.state.showMA,
      includeBoll: widget.state.showBoll,
      subs: widget.state.subInds,
    );

    // ★ 汉字紧跟标识符会被当成变量名的一部分（$labelK线 → 变量 labelK线），必须断开。
    final buf = StringBuffer()
      ..write('请解读 ${s.name}(${s.symbol}) 在 ${b.t} 这根 $label K线：')
      ..write('开 ${b.o.toStringAsFixed(2)}，高 ${b.h.toStringAsFixed(2)}，')
      ..write('低 ${b.l.toStringAsFixed(2)}，收 ${b.c.toStringAsFixed(2)}，')
      ..write('量 ${b.v.toStringAsFixed(0)}。');

    final indText = ind.renderText();
    if (ind.values.isNotEmpty && indText != '（无有效值）') {
      buf.write('\n当前开启的指标在这一根的值：$indText');
    }
    if (s.isFallback) {
      buf.write('\n（注意：行情用的备源 ${s.source}，不复权，除权日有跳空）');
    }
    buf.write('\n这个位置的多空含义是什么？后续可能怎么走？');

    widget.onAsk?.call(buf.toString());
    setState(() {
      _cross.clear();
      _focus = -1;
    });
  }

  /// 焦点那根 K 线上「挂着」的缠论结构。买卖点 > 背驰 > 中枢 > 笔端点，
  /// 越靠前越具体，同一根只报一个，避免把一堆标签同时甩给模型。
  _ChanHit? _chanHitAt(int idx) {
    final ch = _chan;
    if (ch == null || idx < 0) return null;

    for (final p in ch.points) {
      if (p.idx == idx) {
        return _ChanHit(
          '买卖点 ${p.label}',
          '${p.label} @${p.price.toStringAsFixed(2)}，判定依据：${p.reason}',
        );
      }
    }
    for (final sig in ch.signals) {
      if (sig.idx == idx) {
        final at = sig.price.toStringAsFixed(2);
        return _ChanHit('背驰', '${sig.label} @$at，力度衰减 ${sig.strength}');
      }
    }

    // 中枢：可能有前后重叠的多个，取起点最晚的那个（离这根最近）
    ChanBox? box;
    for (final b in ch.boxes) {
      if (idx >= b.s && idx <= b.e && (box == null || b.s >= box.s)) box = b;
    }
    if (box != null) {
      final span = box.e - box.s;
      final third = span <= 0 ? 1 : (span ~/ 3).clamp(1, 9999);
      final seg = idx < box.s + third
          ? '左段（刚进中枢）'
          : (idx > box.e - third ? '右段（接近离开）' : '中段');
      return _ChanHit(
        '中枢 ${box.tag}',
        '${box.tag}[${box.s}-${box.e}]，ZG=${box.zg.toStringAsFixed(2)}，ZD=${box.zd.toStringAsFixed(2)}，'
            '这一根在$seg',
      );
    }

    for (final pen in ch.pens) {
      if (pen.idx == idx) {
        return _ChanHit(
          '笔端点',
          '${pen.type} @${pen.price.toStringAsFixed(2)}（第 ${pen.idx} 根）',
        );
      }
    }
    return null;
  }

  /// 「问这个结构」：把结构的真实区间、ZG/ZD、信号力度直接带上。
  ///
  /// 只问「为什么这样画」模型会泛泛而谈；带上具体数字它才可能引用到点上。
  void _askAboutStructure() {
    final s = _series;
    final hit = _chanHitAt(_focusIdx);
    if (s == null || hit == null) return;

    final idx = _focusIdx;
    final label = _periodLabels[widget.state.period] ?? widget.state.period;
    final b = idx >= 0 && idx < s.bars.length ? s.bars[idx] : null;

    final buf = StringBuffer()
      ..write('请解释 ${s.name}(${s.symbol}) $label 图上的这个${hit.kind}：')
      ..write('${hit.detail}。');
    if (b != null) {
      buf
        ..write('这根 K 线（${b.t}）')
        ..write('开 ${b.o.toStringAsFixed(2)}，高 ${b.h.toStringAsFixed(2)}，')
        ..write('低 ${b.l.toStringAsFixed(2)}，收 ${b.c.toStringAsFixed(2)}。');
    }
    buf
      ..write('\n这样画的依据在哪？')
      ..write('如果后续 K 线让结构右边界变了（缠论会重绘），这个判断怎么算？');

    widget.onAsk?.call(buf.toString());
    setState(() {
      _cross.clear();
      _focus = -1;
    });
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_multiView) {
      return MultiPeriodView(
        symbol: widget.state.symbol,
        name: widget.state.name ?? widget.state.symbol,
        formula: _formula,
        onPick: (period) {
          setState(() => _multiView = false);
          widget.state.setPeriod(period);
        },
        onClose: () => setState(() => _multiView = false),
      );
    }
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    final err = _error;
    if (err != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            err,
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.error, fontSize: 12),
          ),
        ),
      );
    }
    if (_isMinute) {
      final m = _minute;
      if (m == null || m.points.isEmpty) {
        return Center(
          child: Text(
            '暂无分时数据',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
        );
      }
      return _MinuteCanvas(series: m, scheme: scheme);
    }

    final s = _series;
    if (s == null || s.bars.isEmpty) {
      return Center(
        child: Text(
          '暂无数据',
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
        ),
      );
    }

    return ChartGestureLayer(
      viewport: _viewport,
      onCrosshair: (i) => setState(() {
        _cross.active = i >= 0;
        _cross.index = i;
      }),
      onTapBar: (i) => setState(() {
        _focus = i;
        _cross.clear();
      }),
      onLongPressRelease: (i) => setState(() {
        _focus = i;
        _cross.clear();
      }),
      child: ListenableBuilder(
        listenable: _viewport,
        builder: (context, _) => _KlineCanvas(
          series: s,
          chan: _chan,
          viewport: _viewport,
          crossIndex: _cross.active ? _cross.index : -1,
          focusIndex: _focus,
          subInds: widget.state.subInds,
          showMA: widget.state.showMA,
          showBoll: widget.state.showBoll,
          hollow: widget.state.hollow,
          shapes: _shapes,
          scheme: scheme,
          layers: widget.state.chanLayers,
        ),
      ),
    );
  }
}

String? _formulaText;

Future<String> _formula() async {
  final c = _formulaText;
  if (c != null) return c;
  final t = await _FormulaAsset.load();
  _formulaText = t;
  return t;
}

/// 公式原文加载器（放在独立类里，方便测试时替换）。
class _FormulaAsset {
  static Future<String> load() async => formulaLoader();

  /// 由 `stock_tools.dart` 在启动时注入；未注入时返回空公式（不画中枢）。
  static Future<String> Function() formulaLoader = () async => '';
}

/// 允许外部注入公式加载方式（App 启动时设为 rootBundle 读取）。
void setStockFormulaLoader(Future<String> Function() loader) {
  _FormulaAsset.formulaLoader = loader;
  _formulaText = null;
}

/// 收起态胶囊。
class _CollapsedBar extends StatelessWidget {
  const _CollapsedBar({required this.state, required this.onTap});

  final StockPanelState state;
  final VoidCallback onTap;

  /// 收起态显示的名字：有股票名就用名字，没有才显示代码。
  static String _displayLabel(StockPanelState state) {
    final n = state.name?.trim();
    if (n != null && n.isNotEmpty) return n;
    return state.symbol.replaceFirst(RegExp(r'^(sh|sz|bj)'), '').toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
      child: Material(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Row(
              children: [
                Icon(
                  Icons.candlestick_chart_rounded,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  // 优先显示股票名称；拿不到名字才退回代码。
                  _displayLabel(state),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _periodLabels[state.period] ?? state.period,
                  style: TextStyle(
                    fontSize: 11,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                Text(
                  '展开 K 线',
                  style: TextStyle(fontSize: 12, color: scheme.primary),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.keyboard_arrow_up_rounded,
                  size: 18,
                  color: scheme.primary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 面板顶部的拖拽把手：往上拖变高，往下拖变矮。
///
/// 高度只在拖动过程中修改，松手时 `StockPanelState.setHeight` 已经把值记下了，
/// 不需要额外的 onDragEnd。
class _PanelDragHandle extends StatelessWidget {
  const _PanelDragHandle({required this.onDrag});

  final void Function(double dy) onDrag;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (d) => onDrag(d.delta.dy),
      child: SizedBox(
        height: 13,
        child: Center(
          child: Container(
            width: 38,
            height: 3.5,
            decoration: BoxDecoration(
              color: scheme.onSurfaceVariant.withValues(alpha: 0.32),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ),
    );
  }
}

/// 焦点 K 线上挂着的缠论结构（用于「问结构」按钮）。
class _ChanHit {
  const _ChanHit(this.kind, this.detail);

  /// `中枢 红` / `背驰` / `买卖点 一买` / `笔端点`
  final String kind;

  /// 带真实数字的一句话描述。
  final String detail;
}

/// 级别行：周期切换 + 收起按钮。
class _PeriodRow extends StatelessWidget {
  const _PeriodRow({
    required this.state,
    required this.onCollapse,
    this.onAskBar,
    this.onAskStructure,
    this.onClearShapes,
    this.onSearch,
    this.onAddToWatch,
    this.onWatchlist,
    this.watchlistActive = false,
  });

  final StockPanelState state;
  final VoidCallback onCollapse;

  /// 非空时显示「问」按钮（选中某根 K 线后才出现）。
  final VoidCallback? onAskBar;

  /// 非空时显示「问结构」按钮（选中的那根落在笔/中枢/买卖点上才出现）。
  final VoidCallback? onAskStructure;

  /// 非空时显示「擦除画线」按钮（当前这张图有画线时才出现）。
  final VoidCallback? onClearShapes;

  /// 右上角搜索。
  final VoidCallback? onSearch;

  /// 右上角「加入自选」。
  final VoidCallback? onAddToWatch;

  /// 左侧自选抽屉开关。
  final VoidCallback? onWatchlist;
  final bool watchlistActive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
      child: Row(
        children: [
          if (onWatchlist != null)
            GestureDetector(
              onTap: onWatchlist,
              child: Container(
                margin: const EdgeInsets.only(right: 4),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: watchlistActive
                      ? scheme.primary.withValues(alpha: 0.16)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Icon(
                  Icons.star_outline_rounded,
                  size: 15,
                  color: scheme.primary,
                ),
              ),
            ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final e in _periodLabels.entries)
                    _Chip(
                      label: e.value,
                      selected: state.period == e.key,
                      onTap: () => state.setPeriod(e.key),
                    ),
                ],
              ),
            ),
          ),
          if (onAskStructure != null)
            GestureDetector(
              onTap: onAskStructure,
              child: Container(
                margin: const EdgeInsets.only(right: 4),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: scheme.tertiary.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.insights_rounded,
                      size: 12,
                      color: scheme.tertiary,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '问结构',
                      style: TextStyle(fontSize: 11, color: scheme.tertiary),
                    ),
                  ],
                ),
              ),
            ),
          if (onAskBar != null)
            GestureDetector(
              onTap: onAskBar,
              child: Container(
                margin: const EdgeInsets.only(right: 4),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 12,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '问这根',
                      style: TextStyle(fontSize: 11, color: scheme.primary),
                    ),
                  ],
                ),
              ),
            ),
          if (onClearShapes != null)
            InkWell(
              onTap: onClearShapes,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Icon(
                  Icons.layers_clear_rounded,
                  size: 17,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          if (onAddToWatch != null)
            InkWell(
              onTap: onAddToWatch,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Icon(
                  Icons.add_circle_outline_rounded,
                  size: 17,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          if (onSearch != null)
            InkWell(
              onTap: onSearch,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Icon(
                  Icons.search_rounded,
                  size: 17,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            icon: Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 20,
              color: scheme.onSurfaceVariant,
            ),
            onPressed: onCollapse,
            tooltip: '收起',
          ),
        ],
      ),
    );
  }
}

/// 指标横条：主图一排、副图一排。
/// 指标横条：**主图与副图同一行、左右分栏**，各自可横向滑动。
///
/// 左侧主图指标（MA/BOLL/缠论/空心K），右侧副图指标（量/MACD/KDJ/RSI）。
/// 中间一条细分隔线，两侧互不干扰地各自滚动。
/// K 线下方的高频动作栏：分析走势 / 多周期对照 / 扫描自选。
///
/// 三个动作都接真实能力：
///  - 分析走势、扫描自选 → 走 [onAsk] 发进聊天，由模型调 analyze_chan / scan_stocks
///  - 多周期对照 → 切换到本地四栏视图（不走 AI，纯看图）
///
/// 没有实现的动作不放按钮。这里三个都实现了，所以三个都在。
class _ActionBar extends StatelessWidget {
  const _ActionBar({
    this.onAnalyze,
    this.onCompare,
    this.onScanWatch,
    this.onScreener,
    this.onAsk,
  });

  final VoidCallback? onAnalyze;
  final VoidCallback? onCompare;
  final VoidCallback? onScanWatch;

  /// 打开公式选股面板。不依赖 AI 通道，所以恒可用。
  final VoidCallback? onScreener;

  /// 为 null 表示面板没有接 AI 通道（比如测试环境），此时两个 AI 按钮不可点。
  final void Function(String)? onAsk;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
      child: Row(
        children: [
          _btn(
            scheme,
            icon: Icons.insights_rounded,
            label: '分析走势',
            onTap: onAsk == null ? null : onAnalyze,
          ),
          const SizedBox(width: 6),
          _btn(
            scheme,
            icon: Icons.grid_view_rounded,
            label: '多周期',
            onTap: onCompare,
            emphasized: true,
          ),
          const SizedBox(width: 6),
          _btn(
            scheme,
            icon: Icons.playlist_add_check_rounded,
            label: '扫描自选',
            onTap: onAsk == null ? null : onScanWatch,
          ),
          const SizedBox(width: 6),
          _btn(
            scheme,
            icon: Icons.filter_alt_rounded,
            label: '公式选股',
            onTap: onScreener,
          ),
        ],
      ),
    );
  }

  Widget _btn(
    ColorScheme scheme, {
    required IconData icon,
    required String label,
    VoidCallback? onTap,
    bool emphasized = false,
  }) {
    final enabled = onTap != null;
    final fg = !enabled
        ? scheme.onSurfaceVariant.withValues(alpha: 0.45)
        : (emphasized ? scheme.primary : scheme.onSurfaceVariant);
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 26,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: emphasized ? scheme.primary.withValues(alpha: 0.08) : null,
            border: Border.all(
              color: emphasized
                  ? scheme.primary.withValues(alpha: 0.35)
                  : scheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 13, color: fg),
              const SizedBox(width: 3),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10.5,
                  color: fg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IndBar extends StatelessWidget {
  const _IndBar({
    required this.state,
    required this.onChange,
    this.onAskIndicator,
  });

  final StockPanelState state;
  final VoidCallback onChange;

  /// 长按某个指标时询问它现在的含义。为 null 时不响应。
  final void Function(String key)? onAskIndicator;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: SizedBox(
        height: 26,
        child: Row(
          children: [
            // 左：主图指标
            Expanded(
              flex: 1,
              child: Row(
                children: [
                  _tag('主', scheme),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final k in mainIndKeys)
                            _Chip(
                              label: indLabel(k, hollow: state.hollow),
                              selected: state.mainOn[k] ?? false,
                              onTap: () {
                                state.toggleMain(k);
                                onChange();
                              },
                              onLongPress: onAskIndicator == null
                                  ? null
                                  : () => onAskIndicator!(k),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 中：分隔
            Container(
              width: 1,
              height: 16,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              color: scheme.outlineVariant.withValues(alpha: 0.6),
            ),
            // 右：副图指标
            Expanded(
              flex: 1,
              child: Row(
                children: [
                  _tag('副', scheme),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final k in subIndKeys)
                            _Chip(
                              label: indLabel(k),
                              selected: state.isSubOn(k),
                              onTap: () => state.toggleSub(k),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (state.mainOn['CHAN'] ?? false) ...[
              Container(
                width: 1,
                height: 16,
                margin: const EdgeInsets.symmetric(horizontal: 4),
                color: scheme.outlineVariant.withValues(alpha: 0.6),
              ),
              // 图层：笔/中枢/背驰/买卖点 细分开关
              PopupMenuButton<String>(
                tooltip: '缠论图层',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 120),
                onSelected: (k) {
                  state.toggleLayer(k);
                  onChange();
                },
                itemBuilder: (ctx) => [
                  for (final e in const {
                    'PEN': '笔',
                    'BOX': '中枢',
                    'DIV': '背驰',
                    'POINT': '买卖点',
                    'FRACTAL': '分型',
                  }.entries)
                    PopupMenuItem(
                      value: e.key,
                      height: 34,
                      child: Row(
                        children: [
                          Icon(
                            state.isLayerOn(e.key)
                                ? Icons.check_box_rounded
                                : Icons.check_box_outline_blank_rounded,
                            size: 15,
                            color: state.isLayerOn(e.key)
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Text(e.value, style: const TextStyle(fontSize: 12)),
                        ],
                      ),
                    ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.layers_outlined,
                        size: 12,
                        color: scheme.onSecondaryContainer,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        '层',
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSecondaryContainer,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tag(String text, ColorScheme scheme) => Padding(
    padding: const EdgeInsets.only(right: 4),
    child: Text(
      text,
      style: TextStyle(fontSize: 9.5, color: scheme.onSurfaceVariant),
    ),
  );
}

/// 行情条：现价/涨跌，或选中那根 K 线的开高低收。
/// 市场横幅：一行显示情绪阶段 + 主线板块。
///
/// 只显示结论，不显示明细——用户要的是「今天什么环境、资金在哪」。
/// 数据缺失时上层不渲染本组件，所以这里不处理 null 之外的兜底。
class _MarketBanner extends StatelessWidget {
  const _MarketBanner({required this.emotion, required this.mainline});

  final EmotionFacts? emotion;
  final MainlineResult? mainline;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final parts = <({String text, Color color})>[];

    final e = emotion;
    if (e != null && !e.isEmpty) {
      // 只显示事实，不判定阶段（阶段交给 AI / 用户判断）
      final bits = <String>[];
      if (e.limitUp != null && e.limitDown != null)
        bits.add('涨停 ${e.limitUp} / 跌停 ${e.limitDown}');
      if (e.maxBoards != null) bits.add('最高 ${e.maxBoards} 板');
      if (e.amountChangePct != null) {
        final sign = e.amountChangePct! >= 0 ? '+' : '';
        bits.add('量 $sign${e.amountChangePct!.toStringAsFixed(1)}%');
      }
      if (bits.isNotEmpty) {
        parts.add((text: bits.join(' · '), color: scheme.onSurfaceVariant));
      }
    }

    final m = mainline;
    if (m != null && m.sectors.isNotEmpty) {
      // 只显示「成交额最大的两个板块」这个事实，不替用户判是不是主线。
      // 判定权在 AI / 用户；横幅只做数据提示。
      final top = [...m.sectors]
        ..sort(
          (a, b) => (b.amountSharePct ?? 0).compareTo(a.amountSharePct ?? 0),
        );
      final heads = top
          .take(2)
          .map((s) {
            final sh = s.amountSharePct == null
                ? '—'
                : s.amountSharePct!.toStringAsFixed(1);
            return '${s.name} $sh%';
          })
          .join(' · ');
      parts.add((text: '成交额占比 $heads', color: const Color(0xFFE5484D)));
    }

    if (parts.isEmpty) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 3,
        children: [
          for (final p in parts)
            Text(
              p.text,
              style: TextStyle(
                fontSize: 10.5,
                color: p.color,
                fontWeight: FontWeight.w500,
              ),
            ),
        ],
      ),
    );
  }
}

class _QuoteBar extends StatelessWidget {
  const _QuoteBar({
    required this.quote,
    required this.focusBar,
    required this.focusDate,
  });

  final Quote? quote;
  final Bar? focusBar;
  final String? focusDate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final up = const Color(0xFFE5484D);
    final down = const Color(0xFF30A46C);

    final b = focusBar;
    if (b != null) {
      // 选中某根：显示这根自己的数据（与 Eta 的光标信息条一致）
      final isUp = b.c >= b.o;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        child: Row(
          children: [
            Text(
              focusDate ?? '',
              style: TextStyle(
                fontSize: 10,
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 8),
            _kv('开', b.o.toStringAsFixed(2), scheme),
            _kv('高', b.h.toStringAsFixed(2), scheme),
            _kv('低', b.l.toStringAsFixed(2), scheme),
            _kv('收', b.c.toStringAsFixed(2), scheme, color: isUp ? up : down),
            _kv('量', _fmtVol(b.v), scheme),
          ],
        ),
      );
    }

    final q = quote;
    if (q == null) return const SizedBox.shrink();
    final color = q.change >= 0 ? up : down;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                q.name,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                q.price.toStringAsFixed(2),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '${q.change >= 0 ? '+' : ''}${q.change.toStringAsFixed(2)} ${q.changePct.toStringAsFixed(2)}%',
                style: TextStyle(fontSize: 10, color: color),
              ),
              const Spacer(),
              _kv('开', q.open.toStringAsFixed(2), scheme),
              _kv('高', q.high.toStringAsFixed(2), scheme),
              _kv('低', q.low.toStringAsFixed(2), scheme),
              _kv('额', _fmtAmount(q.amount), scheme),
            ],
          ),
          // 第二行：数据时间 + 数据源。两者都只在**能确认**时才显示。
          //
          // 时间取 Quote.time（腾讯 f[30]，形如 20261203161433）。
          // 东财快照没有这个字段，那就整条不显示——不写「实时」也不写「正常」，
          // 因为这两种说法都是在替数据源做它没做的保证。
          if (_stampText(q) != null)
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                _stampText(q)!,
                style: TextStyle(fontSize: 9, color: scheme.onSurfaceVariant),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }

  /// 「行情时间 12-03 16:14 · 腾讯」或「腾讯（备源：新浪，不复权）」。
  ///
  /// 缺什么就不写什么：东财没有时间戳，那就只写「东财（延迟）」。
  static String? _stampText(Quote q) {
    final parts = <String>[];
    final t = _parseStamp(q.time);
    if (t != null) parts.add('行情时间 $t');
    final src = switch (q.source) {
      'sina' => '新浪（不复权）',
      'eastmoney' => '东财（延迟）',
      _ => '腾讯',
    };
    parts.add(src);
    if (q.fallbackReason != null && q.fallbackReason!.isNotEmpty) {
      parts.add('主源失败已降级');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// 把 `20261203161433` 转成 `12-03 16:14`；解析不了返回 null（不猜）。
  static String? _parseStamp(String? raw) {
    if (raw == null) return null;
    final t = raw.trim();
    if (t.length < 12) return null;
    final digits = t.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length < 12) return null;
    final mm = digits.substring(4, 6);
    final dd = digits.substring(6, 8);
    final hh = digits.substring(8, 10);
    final mi = digits.substring(10, 12);
    return '$mm-$dd $hh:$mi';
  }

  /// 成交额：元 → 亿/万。取不到写「—」，不写 0。
  static String _fmtAmount(double? v) {
    if (v == null || v <= 0) return '—';
    if (v >= 100000000) return '${(v / 100000000).toStringAsFixed(2)}亿';
    if (v >= 10000) return '${(v / 10000).toStringAsFixed(0)}万';
    return v.toStringAsFixed(0);
  }

  Widget _kv(String k, String v, ColorScheme scheme, {Color? color}) {
    return Padding(
      padding: const EdgeInsets.only(left: 7),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            k,
            style: TextStyle(fontSize: 9.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 2),
          Text(
            v,
            style: TextStyle(fontSize: 10, color: color ?? scheme.onSurface),
          ),
        ],
      ),
    );
  }

  static String _fmtVol(double v) {
    if (v >= 100000000) return '${(v / 100000000).toStringAsFixed(2)}亿';
    if (v >= 10000) return '${(v / 10000).toStringAsFixed(1)}万';
    return v.toStringAsFixed(0);
  }
}

/// 分时图：价格线 + 均价线 + 量柱，X 轴按全天时间等分（不是按根数）。
class _MinuteCanvas extends StatelessWidget {
  const _MinuteCanvas({required this.series, required this.scheme});

  final MinuteSeries series;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) => CustomPaint(
        size: Size(c.maxWidth, c.maxHeight),
        painter: _MinutePainter(
          series: series,
          up: const Color(0xFFE5484D),
          down: const Color(0xFF30A46C),
          grid: scheme.outlineVariant.withValues(alpha: 0.35),
          text: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _MinutePainter extends CustomPainter {
  _MinutePainter({
    required this.series,
    required this.up,
    required this.down,
    required this.grid,
    required this.text,
  });

  final MinuteSeries series;
  final Color up;
  final Color down;
  final Color grid;
  final Color text;

  /// A 股全天 241 个点（9:30–11:30 + 13:00–15:00）。
  static const fullDay = 242;

  @override
  void paint(Canvas canvas, Size size) {
    final pts = series.points;
    if (pts.isEmpty) return;

    const padLeft = 2.0;
    const padRight = 46.0;
    const padTop = 4.0;
    final subH = size.height * 0.24;
    final mainH = size.height - subH - padTop - 2;
    final w = size.width - padLeft - padRight;
    if (w <= 0 || mainH <= 0) return;

    final prev = series.prevClose;
    final dev = series.maxDeviation();
    final pad = dev == 0 ? 1.0 : dev * 1.1;
    final hi = prev + pad;
    final lo = prev - pad;
    final span = hi - lo;

    double yOf(double p) => padTop + (hi - p) / span * mainH;
    double xOf(int i) => padLeft + (i / (fullDay - 1)) * w;

    // 纵向网格 + 右侧价格
    final gp = Paint()
      ..color = grid
      ..strokeWidth = 0.6;
    final ts = TextStyle(color: text, fontSize: 8.5);
    for (var i = 0; i <= 4; i++) {
      final y = padTop + mainH * i / 4;
      canvas.drawLine(Offset(padLeft, y), Offset(padLeft + w, y), gp);
      final price = hi - span * i / 4;
      final tp = TextPainter(
        text: TextSpan(text: price.toStringAsFixed(2), style: ts),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(padLeft + w + 3, y - tp.height / 2));
    }

    // 昨收线（虚线感：用浅色实线代替）
    final py = yOf(prev);
    canvas.drawLine(
      Offset(padLeft, py),
      Offset(padLeft + w, py),
      Paint()
        ..color = grid
        ..strokeWidth = 0.8,
    );

    // 价格线
    final path = Path();
    for (var i = 0; i < pts.length; i++) {
      final x = xOf(i);
      final y = yOf(pts[i].price);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    // 均价线：口径与「该不该画」都由 MinuteSeries 决定
    // （A 股口径是累计成交额 / 累计成交量；指数不画，量纲不对不硬算）
    final avg = series.avgPriceSeries() ?? const <double?>[];
    final avgPath = Path();
    var avgStarted = false;
    for (var i = 0; i < avg.length; i++) {
      final a = avg[i];
      if (a == null) {
        avgStarted = false;
        continue;
      }
      final x = xOf(i);
      final y = yOf(a);
      if (avgStarted) {
        avgPath.lineTo(x, y);
      } else {
        avgPath.moveTo(x, y);
        avgStarted = true;
      }
    }
    canvas.drawPath(
      avgPath,
      Paint()
        ..color = const Color(0xFFF0A020)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    // 均价只画线不够，标一个数字：黄线在盘中和现价经常被看混
    final lastAvg = avg.isEmpty ? null : avg.last;
    if (lastAvg != null) {
      final tp = TextPainter(
        text: TextSpan(
          text: '均价 ${lastAvg.toStringAsFixed(2)}',
          style: const TextStyle(color: Color(0xFFF0A020), fontSize: 8.5),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(padLeft + 2, padTop + 1));
    }

    final lineColor = series.lastPrice >= prev ? up : down;
    canvas.drawPath(
      path,
      Paint()
        ..color = lineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    // 成交量柱（按累计量差分）
    var prevVol = 0.0;
    final vols = <double>[];
    for (final p in pts) {
      vols.add((p.volume - prevVol).clamp(0, double.infinity));
      prevVol = p.volume;
    }
    var maxV = 0.0;
    for (final v in vols) {
      if (v > maxV) maxV = v;
    }
    if (maxV > 0) {
      final bw = math.max(0.6, w / fullDay * 0.7);
      for (var i = 0; i < pts.length; i++) {
        final h = vols[i] / maxV * (subH - 4);
        final x = xOf(i);
        canvas.drawRect(
          Rect.fromLTRB(
            x - bw / 2,
            size.height - 2 - h,
            x + bw / 2,
            size.height - 2,
          ),
          Paint()
            ..color = (pts[i].price >= prev ? up : down).withValues(
              alpha: 0.45,
            ),
        );
      }
    }

    // 时间刻度：9:30 / 11:30 / 13:00 / 15:00
    final marks = <int, String>{
      0: '9:30',
      120: '11:30',
      121: '13:00',
      241: '15:00',
    };
    for (final e in marks.entries) {
      final x = xOf(e.key);
      if (x > padLeft + w) continue;
      final tp = TextPainter(
        text: TextSpan(text: e.value, style: ts),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(x - tp.width / 2, size.height - tp.height - 1));
    }
  }

  @override
  bool shouldRepaint(_MinutePainter old) => old.series != series;
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.onLongPress,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: selected
                ? scheme.primary.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// K 线画布：蜡烛 + 主图指标 + 副图指标 + 缠论中枢。
class _KlineCanvas extends StatelessWidget {
  const _KlineCanvas({
    required this.series,
    required this.chan,
    required this.viewport,
    required this.crossIndex,
    required this.focusIndex,
    required this.subInds,
    required this.showMA,
    required this.showBoll,
    required this.hollow,
    required this.shapes,
    required this.scheme,
    required this.layers,
  });

  final KlineSeries series;
  final ChanResult? chan;
  final ChartViewport viewport;

  /// 十字光标指向的索引；-1 表示不显示。
  final int crossIndex;

  /// 点选高亮的索引；-1 表示无。
  final int focusIndex;
  final List<String> subInds;
  final bool showMA;
  final bool showBoll;
  final bool hollow;
  final List<ChartShape> shapes;
  final ColorScheme scheme;

  /// 缠论图层开关。
  final Map<String, bool> layers;

  @override
  Widget build(BuildContext context) {
    final bars = series.bars;
    final start = viewport.start.clamp(0, bars.length);
    final end = (start + viewport.visible).clamp(start, bars.length);
    final show = bars.sublist(start, end);

    // 分型只在图层打开时才算（包含处理有成本）。纯计算，无 IO。
    final wantFractal = layers['FRACTAL'] ?? false;
    final fractals = wantFractal
        ? ChanFractal.find(ChanFractal.merge(bars))
        : const <Fractal>[];

    return LayoutBuilder(
      builder: (context, c) {
        return CustomPaint(
          size: Size(c.maxWidth, c.maxHeight),
          painter: _KlinePainter(
            bars: show,
            allBars: bars,
            offset: start,
            chan: chan,
            crossIndex: crossIndex,
            focusIndex: focusIndex,
            subInds: subInds,
            showMA: showMA,
            showBoll: showBoll,
            hollow: hollow,
            shapes: shapes,
            up: const Color(0xFFE5484D),
            down: const Color(0xFF30A46C),
            grid: scheme.outlineVariant.withValues(alpha: 0.35),
            text: scheme.onSurfaceVariant,
            maColors: const [
              Color(0xFFE8A33D),
              Color(0xFF4A8FE7),
              Color(0xFFB065D4),
              Color(0xFF7A8FA6),
              Color(0xFF9AA6B2),
              Color(0xFFC0C6CE),
            ],
            layers: layers,
            fractals: fractals,
          ),
        );
      },
    );
  }
}

class _KlinePainter extends CustomPainter {
  _KlinePainter({
    required this.bars,
    required this.allBars,
    required this.offset,
    required this.chan,
    required this.crossIndex,
    required this.focusIndex,
    required this.subInds,
    required this.showMA,
    required this.showBoll,
    required this.hollow,
    required this.shapes,
    required this.up,
    required this.down,
    required this.grid,
    required this.text,
    required this.maColors,
    required this.layers,
    required this.fractals,
  });

  final List<Bar> bars;

  /// 全量 K 线：指标要在全量上算，再裁到可视范围，否则窗口左侧数值不准。
  final List<Bar> allBars;
  final int offset;
  final ChanResult? chan;
  final int crossIndex;
  final int focusIndex;
  final List<String> subInds;
  final bool showMA;
  final bool showBoll;
  final bool hollow;
  final List<ChartShape> shapes;
  final Color up;
  final Color down;
  final Color grid;
  final Color text;
  final List<Color> maColors;

  /// 缠论图层开关（PEN/BOX/DIV/POINT/FRACTAL）。
  final Map<String, bool> layers;

  /// 包含处理后的分型，供 FRACTAL 图层绘制。
  final List<Fractal> fractals;

  bool _on(String k) => layers[k] ?? false;

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty) return;

    const padLeft = 2.0;
    const padRight = 42.0;
    const padTop = 4.0;

    // 副图占 26%，主图占其余。
    // 副图总高度：没选任何副图就不占；选了多个按 0.20/个，上限占 45%。
    final nSub = subInds.length;
    final subH = nSub == 0
        ? 0.0
        : math.min(size.height * 0.45, size.height * 0.20 * nSub);
    final mainH = size.height - subH - padTop - 2;
    final chartW = size.width - padLeft - padRight;
    if (chartW <= 0 || mainH <= 0) return;

    var minL = double.infinity;
    var maxH = -double.infinity;
    var maxV = 0.0;
    for (final b in bars) {
      if (b.l < minL) minL = b.l;
      if (b.h > maxH) maxH = b.h;
      if (b.v > maxV) maxV = b.v;
    }

    // 布林带会超出高低点范围，把它算进纵轴。
    BollResult? bo;
    if (showBoll) {
      bo = boll(allBars);
      for (var i = offset; i < allBars.length; i++) {
        final u = bo.up[i];
        final l = bo.low[i];
        if (u != null && u > maxH) maxH = u;
        if (l != null && l < minL) minL = l;
      }
    }

    final pad = (maxH - minL) * 0.06;
    minL -= pad;
    maxH += pad;
    final span = (maxH - minL) == 0 ? 1.0 : maxH - minL;

    double yOf(double price) => padTop + (maxH - price) / span * mainH;

    // 网格 + 右侧刻度
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 0.6;
    final textStyle = TextStyle(color: text, fontSize: 8.5);
    for (var i = 0; i <= 3; i++) {
      final y = padTop + mainH * i / 3;
      canvas.drawLine(
        Offset(padLeft, y),
        Offset(padLeft + chartW, y),
        gridPaint,
      );
      final price = maxH - span * i / 3;
      final tp = TextPainter(
        text: TextSpan(text: price.toStringAsFixed(2), style: textStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(padLeft + chartW + 3, y - tp.height / 2));
    }

    final step = chartW / bars.length;
    final bodyW = math.max(1.0, step * 0.62);
    double xOf(int i) => padLeft + (i + 0.5) * step;

    // ---- 缠论：笔 + 中枢 ----
    final ch = chan;
    if (ch != null) {
      // 笔：把转折点连成折线（Eta 的 pen 线）。
      // 先画，避免盖住蜡烛；颜色用醒目的金黄，和中枢框区分。
      if (_on('PEN') && ch.pens.length >= 2) {
        final penPath = Path();
        var started = false;
        for (final p in ch.pens) {
          final i = p.idx - offset;
          // 完全在窗口外的点跳过，但保留跨窗口的连接
          if (p.idx < offset - 1 || p.idx > offset + bars.length) continue;
          final x = padLeft + (i + 0.5) * step;
          final y = yOf(p.price);
          if (!started) {
            penPath.moveTo(x, y);
            started = true;
          } else {
            penPath.lineTo(x, y);
          }
        }
        if (started) {
          canvas.drawPath(
            penPath,
            Paint()
              ..color = const Color(0xFFE8C63D).withValues(alpha: 0.9)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.1,
          );
        }

        // 笔的转折点小圆点
        for (final p in ch.pens) {
          final i = p.idx - offset;
          if (i < 0 || i >= bars.length) continue;
          canvas.drawCircle(
            Offset(padLeft + (i + 0.5) * step, yOf(p.price)),
            1.8,
            Paint()..color = const Color(0xFFE8C63D),
          );
        }
      }

      // 背驰信号：在对应 K 线上打标记
      for (final sig in ch.signals) {
        if (!_on('DIV')) break;
        final i = sig.idx - offset;
        if (i < 0 || i >= bars.length) continue;
        final x = padLeft + (i + 0.5) * step;
        final y = yOf(sig.price);
        final isBuy = sig.type == 'buy';
        final c = isBuy ? up : down;
        // 买点画在下方朝上的三角，卖点画在上方朝下的三角
        final dy = isBuy ? 9.0 : -9.0;
        final path = Path();
        if (isBuy) {
          path.moveTo(x, y - dy);
          path.lineTo(x - 3.5, y - dy + 6);
          path.lineTo(x + 3.5, y - dy + 6);
        } else {
          path.moveTo(x, y - dy);
          path.lineTo(x - 3.5, y - dy - 6);
          path.lineTo(x + 3.5, y - dy - 6);
        }
        path.close();
        canvas.drawPath(path, Paint()..color = c.withValues(alpha: 0.85));
      }

      for (final box in ch.boxes) {
        if (!_on('BOX')) break;
        final s = box.s - offset;
        final e = box.e - offset;
        if (e < 0 || s >= bars.length) continue;
        final x1 = padLeft + math.max(0, s) * step;
        final x2 = padLeft + math.min(bars.length - 1, e) * step + step;
        final rect = Rect.fromLTRB(x1, yOf(box.zg), x2, yOf(box.zd));
        final color = box.tag == '红' ? up : down;
        canvas.drawRect(rect, Paint()..color = color.withValues(alpha: 0.09));
        canvas.drawRect(
          rect,
          Paint()
            ..color = color.withValues(alpha: 0.5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
      }

      // ---- 一二三买卖点：实心三角 + 文字标签 ----
      //
      // 与上方背驰三角错开：买点在下方更远（-18），卖点在上方更远（+18），
      // 避免同一根 K 线上背驰与买卖点叠在一起看不清。
      for (final pt in ch.points) {
        if (!_on('POINT')) break;
        final i = pt.idx - offset;
        if (i < 0 || i >= bars.length) continue;
        final x = padLeft + (i + 0.5) * step;
        final y = yOf(pt.price);
        final isBuy = pt.type == 'buy';
        final cc = isBuy ? up : down;
        final dy = isBuy ? 16.0 : -16.0;
        final path = Path();
        if (isBuy) {
          path.moveTo(x, y + dy);
          path.lineTo(x - 4.5, y + dy + 8);
          path.lineTo(x + 4.5, y + dy + 8);
        } else {
          path.moveTo(x, y + dy);
          path.lineTo(x - 4.5, y + dy - 8);
          path.lineTo(x + 4.5, y + dy - 8);
        }
        path.close();
        canvas.drawPath(path, Paint()..color = cc);
        // 文字标签：买点标签在三角下方，卖点在上方
        final tp = TextPainter(
          text: TextSpan(
            text: pt.label,
            style: TextStyle(
              color: cc,
              fontSize: 8,
              fontWeight: FontWeight.w600,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final labelY = isBuy ? y + dy + 9 : y + dy - 9 - tp.height;
        tp.paint(canvas, Offset(x - tp.width / 2, labelY));
      }

      // ---- 分型：底分型在低点下方画小三角，顶分型在高点上方画小三角 ----
      // 强势分型用实心，普通分型用空心——和「强势分型」口径对齐。
      if (_on('FRACTAL')) {
        for (final f in fractals) {
          final i = f.midIdx - offset;
          if (i < 0 || i >= bars.length) continue;
          final x = padLeft + (i + 0.5) * step;
          final isBottom = f.type == FractalType.bottom;
          final y = yOf(isBottom ? f.low : f.high);
          final dy = isBottom ? 26.0 : -26.0;
          final path = Path()
            ..moveTo(x, y + dy)
            ..lineTo(x - 3, y + dy + (isBottom ? 5 : -5))
            ..lineTo(x + 3, y + dy + (isBottom ? 5 : -5))
            ..close();
          final paint = Paint()
            ..color = (isBottom ? up : down).withValues(
              alpha: f.isStrong ? 0.95 : 0.45,
            )
            ..style = f.isStrong ? PaintingStyle.fill : PaintingStyle.stroke
            ..strokeWidth = 1;
          canvas.drawPath(path, paint);
        }
      }
    }

    // ---- 布林带 ----
    if (bo != null) {
      void drawLine(List<double?> vals, Color c) {
        final p = Path();
        var started = false;
        for (var i = 0; i < bars.length; i++) {
          final v = vals[offset + i];
          if (v == null) continue;
          final y = yOf(v);
          if (!started) {
            p.moveTo(xOf(i), y);
            started = true;
          } else {
            p.lineTo(xOf(i), y);
          }
        }
        if (started) {
          canvas.drawPath(
            p,
            Paint()
              ..color = c
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.9,
          );
        }
      }

      drawLine(bo.up, const Color(0xFF7A8FA6));
      drawLine(bo.mid, const Color(0xFF9AA6B2));
      drawLine(bo.low, const Color(0xFF7A8FA6));
    }

    // ---- 蜡烛 ----
    final wickPaint = Paint()..strokeWidth = 1;
    for (var i = 0; i < bars.length; i++) {
      final b = bars[i];
      final cx = xOf(i);
      final isUp = b.c >= b.o;
      final color = isUp ? up : down;

      wickPaint.color = color;
      canvas.drawLine(Offset(cx, yOf(b.h)), Offset(cx, yOf(b.l)), wickPaint);

      final top = yOf(math.max(b.o, b.c));
      final bot = yOf(math.min(b.o, b.c));
      final rect = Rect.fromLTRB(
        cx - bodyW / 2,
        top,
        cx + bodyW / 2,
        math.max(bot, top + 0.8),
      );

      // 空心 K：上涨用描边，下跌仍实心（与 Eta 的 HOLLOW 口径一致）
      if (hollow && isUp && bodyW > 2.5) {
        canvas.drawRect(
          rect,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
      } else {
        canvas.drawRect(rect, Paint()..color = color);
      }
    }

    // ---- MA（与分析层 ma_analysis 同一套周期，图与文字必须一致）----
    if (showMA) {
      final ma = maSeries(allBars, [5, 10, 20, 60, 120, 250]);
      final keys = ['MA5', 'MA10', 'MA20', 'MA60', 'MA120', 'MA250'];
      for (var k = 0; k < keys.length; k++) {
        final vals = ma[keys[k]]!;
        final p = Path();
        var started = false;
        for (var i = 0; i < bars.length; i++) {
          final v = vals[offset + i];
          if (v == null) continue;
          final y = yOf(v);
          if (!started) {
            p.moveTo(xOf(i), y);
            started = true;
          } else {
            p.lineTo(xOf(i), y);
          }
        }
        if (started) {
          canvas.drawPath(
            p,
            Paint()
              ..color = (k < maColors.length ? maColors[k] : text).withValues(
                alpha: 0.9,
              )
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1,
          );
        }
      }
    }

    // ---- 最新价线 ----
    final ly = yOf(bars.last.c);
    canvas.drawLine(
      Offset(padLeft, ly),
      Offset(padLeft + chartW, ly),
      Paint()
        ..color = (bars.last.c >= bars.last.o ? up : down).withValues(
          alpha: 0.65,
        )
        ..strokeWidth = 0.8,
    );

    // ---- 选中高亮 + 十字光标 ----
    final fi = focusIndex - offset;
    if (fi >= 0 && fi < bars.length) {
      canvas.drawRect(
        Rect.fromLTRB(
          padLeft + fi * step,
          padTop,
          padLeft + (fi + 1) * step,
          padTop + mainH,
        ),
        Paint()..color = up.withValues(alpha: 0.06),
      );
    }
    final ci = crossIndex - offset;
    if (ci >= 0 && ci < bars.length) {
      final cx = xOf(ci);
      final crossPaint = Paint()
        ..color = text.withValues(alpha: 0.65)
        ..strokeWidth = 0.9;
      canvas.drawLine(
        Offset(cx, padTop),
        Offset(cx, size.height - 2),
        crossPaint,
      );
      final cy = yOf(bars[ci].c);
      canvas.drawLine(
        Offset(padLeft, cy),
        Offset(padLeft + chartW, cy),
        crossPaint,
      );
      // 右侧价格气泡
      final tp = TextPainter(
        text: TextSpan(
          text: bars[ci].c.toStringAsFixed(2),
          style: TextStyle(
            color: (bars[ci].c >= bars[ci].o ? up : down),
            fontSize: 9,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final bh = tp.height + 4;
      final rect = Rect.fromLTWH(
        padLeft + chartW + 1,
        cy - bh / 2,
        padRight - 2,
        bh,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        Paint()..color = grid,
      );
      tp.paint(canvas, Offset(rect.left + 3, rect.top + 2));
    }

    // ---- 用户画线 ----
    _paintShapes(canvas, padLeft, padTop, chartW, step, xOf, yOf, mainH);

    // ---- 副图 ----
    _paintSub(canvas, size, chartW, padLeft, subH, maxV);
  }

  /// 画用户图层。坐标是「K 线索引 + 价格」，这里换算成像素。
  void _paintShapes(
    Canvas canvas,
    double padLeft,
    double padTop,
    double chartW,
    double step,
    double Function(int) xOf,
    double Function(double) yOf,
    double mainH,
  ) {
    if (shapes.isEmpty) return;

    // 索引 → x。可视区外的点照样能画（会超出边界，靠裁剪挡住）。
    double xAt(int idx) => padLeft + (idx - offset + 0.5) * step;

    for (final sh in shapes) {
      final color = shapeColorValue(sh.color);
      final paint = Paint()
        ..color = color
        ..strokeWidth = 1.2
        ..style = PaintingStyle.stroke;

      switch (sh.kind) {
        case ShapeKind.hline:
          final y = yOf(sh.p1);
          if (y < padTop || y > padTop + mainH) break;
          canvas.drawLine(
            Offset(padLeft, y),
            Offset(padLeft + chartW, y),
            paint,
          );
          _label(
            canvas,
            sh.p1.toStringAsFixed(2),
            Offset(padLeft + chartW + 3, y - 8),
            color,
          );

        case ShapeKind.trendline:
          if (sh.i2 == null || sh.p2 == null) break;
          canvas.drawLine(
            Offset(xAt(sh.i1), yOf(sh.p1)),
            Offset(xAt(sh.i2!), yOf(sh.p2!)),
            paint,
          );

        case ShapeKind.ray:
          if (sh.i2 == null || sh.p2 == null) break;
          final x1 = xAt(sh.i1);
          final y1 = yOf(sh.p1);
          final x2 = xAt(sh.i2!);
          final y2 = yOf(sh.p2!);
          if (x2 == x1) break;
          // 延伸到右边界
          final t = (padLeft + chartW - x1) / (x2 - x1);
          canvas.drawLine(
            Offset(x1, y1),
            Offset(x1 + (x2 - x1) * t, y1 + (y2 - y1) * t),
            paint,
          );

        case ShapeKind.rect:
          if (sh.i2 == null || sh.p2 == null) break;
          final r = Rect.fromPoints(
            Offset(xAt(sh.i1), yOf(sh.p1)),
            Offset(xAt(sh.i2!), yOf(sh.p2!)),
          );
          canvas.drawRect(r, Paint()..color = color.withValues(alpha: 0.08));
          canvas.drawRect(r, paint);

        case ShapeKind.text:
          _label(canvas, sh.text ?? '', Offset(xAt(sh.i1), yOf(sh.p1)), color);

        case ShapeKind.arrow:
          if (sh.i2 == null || sh.p2 == null) break;
          final from = Offset(xAt(sh.i1), yOf(sh.p1));
          final to = Offset(xAt(sh.i2!), yOf(sh.p2!));
          canvas.drawLine(from, to, paint);
          _arrowHead(canvas, from, to, color);

        case ShapeKind.dot:
          canvas.drawCircle(
            Offset(xAt(sh.i1), yOf(sh.p1)),
            2.6,
            Paint()..color = color,
          );
      }
    }
  }

  void _label(Canvas canvas, String text, Offset at, Color color) {
    if (text.isEmpty) return;
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: 9.5),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }

  void _arrowHead(Canvas canvas, Offset from, Offset to, Color color) {
    final dir = to - from;
    final len = dir.distance;
    if (len < 1) return;
    final unit = dir / len;
    final normal = Offset(-unit.dy, unit.dx);
    const size = 6.0;
    final p1 = to - unit * size + normal * (size * 0.45);
    final p2 = to - unit * size - normal * (size * 0.45);
    final path = Path()
      ..moveTo(to.dx, to.dy)
      ..lineTo(p1.dx, p1.dy)
      ..lineTo(p2.dx, p2.dy)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  /// 副图：按选中的指标平分副图区域，从上到下依次排列。
  void _paintSub(
    Canvas canvas,
    Size size,
    double chartW,
    double padLeft,
    double subH,
    double maxV,
  ) {
    if (subInds.isEmpty || subH <= 0) return;

    final top = size.height - subH;
    final each = subH / subInds.length;

    for (var i = 0; i < subInds.length; i++) {
      final kind = subInds[i];
      final panelTop = top + i * each;

      // 每个副图区域之间的分隔线
      canvas.drawLine(
        Offset(padLeft, panelTop),
        Offset(padLeft + chartW, panelTop),
        Paint()
          ..color = grid
          ..strokeWidth = 0.6,
      );

      // 左上角标出指标名，多副图并排时不至于看不懂
      final tp = TextPainter(
        text: TextSpan(
          text: indLabel(kind),
          style: TextStyle(color: text, fontSize: 8.5),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(padLeft + 2, panelTop + 1));

      _paintOneSub(canvas, kind, chartW, padLeft, panelTop, each, maxV);
    }
  }

  void _paintOneSub(
    Canvas canvas,
    String kind,
    double chartW,
    double padLeft,
    double top,
    double subH,
    double maxV,
  ) {
    final step = chartW / bars.length;
    double xOf(int i) => padLeft + (i + 0.5) * step;
    final bottom = top + subH;

    if (kind == 'VOL') {
      final vma = volMaSeries(allBars, [5, 10]);
      for (var i = 0; i < bars.length; i++) {
        final b = bars[i];
        final h = maxV == 0 ? 0.0 : b.v / maxV * (subH - 8);
        final isUp = b.c >= b.o;
        canvas.drawRect(
          Rect.fromLTRB(
            xOf(i) - step * 0.31,
            bottom - 3 - h,
            xOf(i) + step * 0.31,
            bottom - 3,
          ),
          Paint()..color = (isUp ? up : down).withValues(alpha: 0.5),
        );
      }
      for (var k = 0; k < 2; k++) {
        final vals = vma[['VMA5', 'VMA10'][k]]!;
        final p = Path();
        var started = false;
        for (var i = 0; i < bars.length; i++) {
          final v = vals[offset + i];
          if (v == null) continue;
          final y = bottom - 3 - (maxV == 0 ? 0 : v / maxV * (subH - 8));
          if (!started) {
            p.moveTo(xOf(i), y);
            started = true;
          } else {
            p.lineTo(xOf(i), y);
          }
        }
        if (started) {
          canvas.drawPath(
            p,
            Paint()
              ..color = maColors[k]
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.9,
          );
        }
      }
      return;
    }

    if (kind == 'MACD') {
      final m = macd(allBars);
      var lo = 0.0;
      var hi = 0.0;
      for (var i = offset; i < allBars.length; i++) {
        for (final v in [m.dif[i], m.dea[i], m.bar[i]]) {
          if (v == null) continue;
          if (v < lo) lo = v;
          if (v > hi) hi = v;
        }
      }
      final rng = (hi - lo) == 0 ? 1.0 : hi - lo;
      double yOf(double v) => top + 4 + (hi - v) / rng * (subH - 10);
      final zero = yOf(0);

      for (var i = 0; i < bars.length; i++) {
        final v = m.bar[offset + i];
        if (v == null) continue;
        final y = yOf(v);
        canvas.drawRect(
          Rect.fromLTRB(
            xOf(i) - step * 0.28,
            math.min(y, zero),
            xOf(i) + step * 0.28,
            math.max(y, zero),
          ),
          Paint()..color = (v >= 0 ? up : down).withValues(alpha: 0.65),
        );
      }
      _drawSeries(canvas, bars, offset, [m.dif, maColors[0]], xOf, yOf);
      _drawSeries(canvas, bars, offset, [m.dea, maColors[1]], xOf, yOf);
      return;
    }

    if (kind == 'KDJ') {
      final kd = kdj(allBars);
      _paintLines(
        canvas,
        bars,
        offset,
        top,
        subH,
        xOf,
        [
          [kd.k, maColors[0]],
          [kd.d, maColors[1]],
          [kd.j, maColors[2]],
        ],
        fixedLo: null,
        fixedHi: null,
      );
      return;
    }

    final r = rsi(allBars);
    _paintLines(
      canvas,
      bars,
      offset,
      top,
      subH,
      xOf,
      [
        [r, maColors[0]],
      ],
      fixedLo: 0,
      fixedHi: 100,
    );
  }

  /// 画一条线（值为 null 处断开）。
  void _drawSeries(
    Canvas canvas,
    List<Bar> bars,
    int offset,
    List<Object?> series,
    double Function(int) xOf,
    double Function(double) yOf,
  ) {
    final vals = series[0] as List<double?>;
    final color = series[1] as Color;
    final p = Path();
    var started = false;
    for (var i = 0; i < bars.length; i++) {
      final v = vals[offset + i];
      if (v == null) continue;
      final y = yOf(v);
      if (!started) {
        p.moveTo(xOf(i), y);
        started = true;
      } else {
        p.lineTo(xOf(i), y);
      }
    }
    if (started) {
      canvas.drawPath(
        p,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
  }

  void _paintLines(
    Canvas canvas,
    List<Bar> bars,
    int offset,
    double top,
    double subH,
    double Function(int) xOf,
    List<List<Object?>> series, {
    required double? fixedLo,
    required double? fixedHi,
  }) {
    var lo = fixedLo ?? double.infinity;
    var hi = fixedHi ?? double.negativeInfinity;
    if (fixedLo == null) {
      for (final s in series) {
        final vals = s[0] as List<double?>;
        for (var i = offset; i < vals.length; i++) {
          final v = vals[i];
          if (v == null) continue;
          if (v < lo) lo = v;
          if (v > hi) hi = v;
        }
      }
      if (lo == double.infinity) {
        lo = 0;
        hi = 100;
      }
    }
    final rng = (hi - lo) == 0 ? 1.0 : hi - lo;
    double yOf(double v) => top + 3 + (hi - v) / rng * (subH - 8);

    if (fixedLo != null) {
      // 画 20/80 参考线
      for (final lv in [20.0, 80.0]) {
        final y = yOf(lv);
        canvas.drawLine(
          Offset(xOf(0), y),
          Offset(xOf(bars.length - 1), y),
          Paint()
            ..color = grid
            ..strokeWidth = 0.5,
        );
      }
    }

    for (final s in series) {
      final vals = s[0] as List<double?>;
      final p = Path();
      var started = false;
      for (var i = 0; i < bars.length; i++) {
        final v = vals[offset + i];
        if (v == null) continue;
        final y = yOf(v);
        if (!started) {
          p.moveTo(xOf(i), y);
          started = true;
        } else {
          p.lineTo(xOf(i), y);
        }
      }
      if (started) {
        canvas.drawPath(
          p,
          Paint()
            ..color = s[1] as Color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.1,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_KlinePainter old) =>
      old.bars != bars ||
      old.chan != chan ||
      old.offset != offset ||
      old.crossIndex != crossIndex ||
      old.focusIndex != focusIndex ||
      !listEquals(old.subInds, subInds) ||
      old.showMA != showMA ||
      old.showBoll != showBoll ||
      old.hollow != hollow ||
      old.shapes != shapes;
}
