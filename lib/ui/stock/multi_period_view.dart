/// 多周期对照：周 / 日 / 60 分 / 30 分 四栏竖排。
///
/// ## 这个视图是干什么用的
///
/// 看「哪个周期有中枢、中枢在哪一段」，**不是**用来读分型和买卖点的。
/// 360dp 宽、每栏约 80dp 高时，一根 K 线只有 2~3px：
/// 中枢的矩形和跨度看得出来，笔的方向看得出来，但分型与买卖点标签挤不下。
/// 所以这里刻意只画 K 线 + 中枢 + 笔，不画标签——画了也是糊的，属于骗人。
///
/// 想读结构就点那一栏，切到单周期的完整面板。
///
/// ## 数据来源
///
/// 走 `klineCached`，与主图共用缓存：主图已经加载过日线的话，这里点开
/// 只多打 3 个请求（周/60/30），不会把同一只股票重复取四遍。
/// 缠论走 `analyzeShared`，与面板、AI 工具共用同一份结果——
/// 保证「对照里看到的周线中枢」和「AI 说的周线中枢」是同一个数。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../stock/chan_cache.dart';
import '../../stock/chanlun.dart';
import '../../stock/stock_source.dart';

/// 对照用的四个周期。顺序即显示顺序：大级别在上，小级别在下。
const multiPeriods = <({String key, String label})>[
  (key: 'week', label: '周'),
  (key: 'day', label: '日'),
  (key: 'm60', label: '60分'),
  (key: 'm30', label: '30分'),
];

/// 一个周期的取数 + 缠论结果。
class PeriodSlot {
  PeriodSlot({required this.key, required this.label});

  final String key;
  final String label;

  KlineSeries? series;
  ChanResult? chan;
  String? error;
  bool loading = true;

  /// 这一栏摘要，底部对比行用。缺数据时为 null，**不写 0**。
  int? get boxCount => chan?.boxes.length;
}

/// 四栏对照视图。
class MultiPeriodView extends StatefulWidget {
  const MultiPeriodView({
    super.key,
    required this.symbol,
    required this.name,
    required this.formula,
    required this.onPick,
    required this.onClose,
  });

  final String symbol;
  final String name;

  /// 缠论公式原文。由面板传入，避免这里再读一次 asset。
  final Future<String> Function() formula;

  /// 点了某一栏：把面板切到那个周期。
  final void Function(String period) onPick;

  final VoidCallback onClose;

  @override
  State<MultiPeriodView> createState() => _MultiPeriodViewState();
}

class _MultiPeriodViewState extends State<MultiPeriodView> {
  final _slots = [for (final p in multiPeriods) PeriodSlot(key: p.key, label: p.label)];
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAll());
  }

  @override
  void didUpdateWidget(covariant MultiPeriodView old) {
    super.didUpdateWidget(old);
    // 换股了：清空重来。周期没变，不用重建 State。
    if (old.symbol != widget.symbol) {
      for (final s in _slots) {
        s.series = null;
        s.chan = null;
        s.error = null;
        s.loading = true;
      }
      unawaited(_loadAll());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// 四个周期并行取数。
  ///
  /// 并行是安全的：东财那层由 EmGate 按 host 排队，腾讯/新浪不走闸门。
  /// 这里**不用 Future.wait 的 fail-fast**——某一个周期失败不该拖垮其余三栏。
  Future<void> _loadAll() async {
    final formula = await widget.formula();
    await Future.wait([
      for (final slot in _slots)
        () async {
          try {
            final s = await sharedStockSource.klineCached(widget.symbol, period: slot.key);
            if (_disposed) return;
            final ch = analyzeShared(
              s.bars,
              formula,
              period: s.period,
              symbol: s.symbol,
              name: s.name,
            );
            if (_disposed) return;
            setState(() {
              slot.series = s;
              slot.chan = ch;
              slot.error = null;
              slot.loading = false;
            });
          } catch (e) {
            if (_disposed) return;
            setState(() {
              slot.error = '$e';
              slot.loading = false;
            });
          }
        }(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        _header(scheme),
        Expanded(
          child: Column(
            children: [
              for (final slot in _slots)
                Expanded(
                  child: _SlotRow(
                    slot: slot,
                    scheme: scheme,
                    onTap: slot.loading || slot.error != null ? null : () => widget.onPick(slot.key),
                  ),
                ),
            ],
          ),
        ),
        _summary(scheme),
      ],
    );
  }

  Widget _header(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 2),
      child: Row(
        children: [
          Icon(Icons.grid_view_rounded, size: 13, color: scheme.primary),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              t('多周期对照 · ${widget.name}', 'Multi-period · ${widget.name}'),
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: scheme.onSurface),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(
            t('点任一栏看详情', 'Tap a row'),
            style: TextStyle(fontSize: 9.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 4),
          InkWell(
            onTap: widget.onClose,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(Icons.close_rounded, size: 15, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  /// 底部横向对比：只报能算出来的数，缺数据的周期写「缺失」。
  Widget _summary(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 3, 12, 4),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.35))),
      ),
      child: Row(
        children: [
          for (final slot in _slots)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    slot.label,
                    style: TextStyle(fontSize: 9, color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    slot.loading
                        ? '…'
                        : slot.error != null
                        ? t('缺失', 'n/a')
                        : '${slot.boxCount ?? 0}${t('中枢', ' boxes')}',
                    style: TextStyle(
                      fontSize: 10,
                      color: slot.error != null ? scheme.error : scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 一栏：左侧周期标签，右侧缩略 K 线。
class _SlotRow extends StatelessWidget {
  const _SlotRow({required this.slot, required this.scheme, this.onTap});

  final PeriodSlot slot;
  final ColorScheme scheme;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 2, 10, 2),
        child: Row(
          children: [
            SizedBox(
              width: 30,
              child: Text(
                slot.label,
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: scheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: _body(scheme),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body(ColorScheme scheme) {
    if (slot.loading) {
      return Center(
        child: SizedBox(
          width: 12,
          height: 12,
          child: CircularProgressIndicator(strokeWidth: 1.4, color: scheme.onSurfaceVariant),
        ),
      );
    }
    if (slot.error != null) {
      return Center(
        child: Text(
          slot.error!,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 9, color: scheme.error),
        ),
      );
    }
    final s = slot.series;
    if (s == null || s.bars.isEmpty) {
      return Center(
        child: Text(t('无行情', 'no data'), style: TextStyle(fontSize: 9, color: scheme.onSurfaceVariant)),
      );
    }
    return CustomPaint(
      painter: _MiniPainter(
        series: s,
        chan: slot.chan,
        up: const Color(0xFFE5484D),
        down: const Color(0xFF30A46C),
        box: scheme.primary.withValues(alpha: 0.55),
        text: scheme.onSurfaceVariant,
      ),
      child: const SizedBox.expand(),
    );
  }
}

/// 缩略 K 线：只画最近 [shown] 根 + 中枢矩形 + 笔。
///
/// 刻意不画：分型、买卖点、背驰、均线、成交量、坐标轴。
/// 80dp 高度里塞这些只会糊成一片，反而看不出中枢在哪。
class _MiniPainter extends CustomPainter {
  _MiniPainter({
    required this.series,
    required this.chan,
    required this.up,
    required this.down,
    required this.box,
    required this.text,
  });

  final KlineSeries series;
  final ChanResult? chan;
  final Color up;
  final Color down;
  final Color box;
  final Color text;

  /// 缩略图最多画多少根。再多一根就不到 1px，没有信息量。
  static const shown = 60;

  @override
  void paint(Canvas canvas, Size size) {
    final all = series.bars;
    if (all.isEmpty) return;

    final start = math.max(0, all.length - shown);
    final bars = all.sublist(start);
    if (bars.isEmpty) return;

    const padRight = 30.0;
    const padTop = 2.0;
    const padBottom = 2.0;
    final w = size.width - padRight;
    final h = size.height - padTop - padBottom;
    if (w <= 0 || h <= 0) return;

    var hi = bars.first.h;
    var lo = bars.first.l;
    for (final b in bars) {
      if (b.h > hi) hi = b.h;
      if (b.l < lo) lo = b.l;
    }
    // 中枢可能超出可见 K 线的高低点，要一起纳入取值范围，否则矩形会被裁掉
    final ch = chan;
    if (ch != null) {
      for (final bx in ch.boxes) {
        if (bx.e < start) continue;
        if (bx.zg > hi) hi = bx.zg;
        if (bx.zd < lo) lo = bx.zd;
      }
    }
    final span = (hi - lo) == 0 ? 1.0 : hi - lo;
    final pad = span * 0.04;
    hi += pad;
    lo -= pad;

    double yOf(double price) => padTop + (hi - price) / (hi - lo) * h;
    final step = w / bars.length;
    final bodyW = math.max(0.8, step * 0.62);

    // ---- 中枢：先画，压在 K 线下面 ----
    if (ch != null) {
      final fill = Paint()..color = box.withValues(alpha: 0.16);
      final stroke = Paint()
        ..color = box
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7;
      for (final bx in ch.boxes) {
        if (bx.e < start) continue;
        final s = math.max(0, bx.s - start);
        final e = math.min(bars.length - 1, bx.e - start);
        if (e < s) continue;
        final rect = Rect.fromLTRB(s * step, yOf(bx.zg), (e + 1) * step, yOf(bx.zd));
        canvas.drawRect(rect, fill);
        canvas.drawRect(rect, stroke);
      }
    }

    // ---- K 线 ----
    final upPaint = Paint()..color = up;
    final downPaint = Paint()..color = down;
    final thin = 0.8;
    for (var i = 0; i < bars.length; i++) {
      final b = bars[i];
      final x = i * step + step / 2;
      final p = b.c >= b.o ? upPaint : downPaint;
      canvas.drawLine(
        Offset(x, yOf(b.h)),
        Offset(x, yOf(b.l)),
        Paint()
          ..color = p.color
          ..strokeWidth = thin,
      );
      final top = yOf(math.max(b.o, b.c));
      final bot = yOf(math.min(b.o, b.c));
      canvas.drawRect(
        Rect.fromLTRB(x - bodyW / 2, top, x + bodyW / 2, math.max(top + 0.6, bot)),
        p,
      );
    }

    // ---- 笔：细折线 ----
    //
    // pens 是**端点序列**（PenPoint，字段 idx/price），相邻两个端点连成一条笔。
    // 不按 from/to 索引去查，因为那套字段在部分周期上可能没回填。
    if (ch != null && ch.pens.length > 1) {
      final line = Paint()
        ..color = text.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8;
      final path = Path();
      var started = false;
      for (final p in ch.pens) {
        final idx = p.idx - start;
        if (idx < 0 || idx >= bars.length) {
          // 端点跑到可见范围外：断开路径，避免跨出画布拉一条长直线
          started = false;
          continue;
        }
        final pt = Offset(idx * step + step / 2, yOf(p.price));
        if (!started) {
          path.moveTo(pt.dx, pt.dy);
          started = true;
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      canvas.drawPath(path, line);
    }

    // ---- 右侧：最后一根收盘价 ----
    final last = bars.last.c;
    final label = last.toStringAsFixed(last >= 100 ? 1 : 2);
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(fontSize: 7.5, color: bars.last.c >= bars.last.o ? up : down),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(size.width - padRight + 2, yOf(last) - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _MiniPainter old) =>
      old.series != series || old.chan != chan || old.up != up || old.down != down || old.box != box;
}
