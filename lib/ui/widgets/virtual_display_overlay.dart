import 'package:flutter/material.dart';

import 'package:mewhub/core/i18n.dart';
import 'package:mewhub/core/virtual_display_overlay_state.dart';
import 'package:mewhub/core/virtual_display_shot.dart';
import 'package:mewhub/tools/virtual_display_channel.dart';
import 'package:mewhub/ui/widgets/virtual_display_preview.dart';

/// 虚拟屏的悬浮窗：一小块实时画面飘在界面上。
///
/// 交互照 Mika 的来：
/// - **可以拖到任意位置**（拖动不会误触放大）；
/// - **点一下放大**，放大时背景变暗、点画面以外任何地方就缩回去；
/// - 右上角 × 直接关掉（关掉后不会自己再冒出来，除非 AI 又动那块屏）。
///
/// 尺寸**按真实画面的宽高比**算（[VirtualDisplayShot.aspect]），
/// 不用固定的 9:16——手机是 9:19.5 左右，写死比例会把上下裁掉一截。
class VirtualDisplayOverlay extends StatefulWidget {
  const VirtualDisplayOverlay({super.key, this.channel});

  final VirtualDisplayChannel? channel;

  @override
  State<VirtualDisplayOverlay> createState() => _VirtualDisplayOverlayState();
}

class _VirtualDisplayOverlayState extends State<VirtualDisplayOverlay> {
  /// 缩略图宽度。
  ///
  /// 104 → 72：原来 104dp 宽 × 手机 9:19.5 比例 = 约 225dp 高，
  /// 在聊天页上盖住小半屏，比它承担的作用（「AI 正在操作另一块屏」的提示）大得多。
  /// 72dp 宽时高度约 156dp，仍然能看出界面轮廓，但不挡内容。
  static const double _thumbW = 72;
  static const double _edge = 10;

  bool _expanded = false;
  Offset? _pos;

  late final VirtualDisplayChannel _ch = widget.channel ?? VirtualDisplayChannel();

  /// 缩略图高度 = 宽度 × 画面高宽比；还没有画面时按常见手机比例估一个。
  double get _thumbH {
    final ratio = VirtualDisplayShot.aspect.value ?? (2772 / 1280);
    // 上限 200 是硬顶：比例异常（比如拿到的是横屏截图）时不要长成一整条。
    return (_thumbW * ratio).clamp(96.0, 200.0).toDouble();
  }

  void _drag(Size size, Offset delta) {
    final cur = _pos ?? _defaultPos(size);
    final h = _thumbH;
    setState(() {
      _pos = Offset(
        (cur.dx + delta.dx).clamp(_edge, size.width - _thumbW - _edge).toDouble(),
        (cur.dy + delta.dy).clamp(_edge, size.height - h - _edge).toDouble(),
      );
    });
  }

  Offset _defaultPos(Size size) => Offset(size.width - _thumbW - _edge, size.height * 0.18);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: VirtualDisplayOverlayState.visible,
      builder: (ctx, on, _) {
        if (!on) return const SizedBox.shrink();
        final size = MediaQuery.of(ctx).size;
        if (_expanded) return _expandedLayer(size);
        // 画面比例一到就重排，免得缩略图停在旧尺寸上
        return ValueListenableBuilder<double?>(
          valueListenable: VirtualDisplayShot.aspect,
          builder: (_, _, _) => _thumbLayer(size),
        );
      },
    );
  }

  Widget _thumbLayer(Size size) {
    final h = _thumbH;
    final pos = _pos ?? _defaultPos(size);
    return Stack(
      children: [
        Positioned(
          left: pos.dx.clamp(_edge, size.width - _thumbW - _edge).toDouble(),
          top: pos.dy.clamp(_edge, size.height - h - _edge).toDouble(),
          child: GestureDetector(
            onTap: () => setState(() => _expanded = true),
            onPanUpdate: (d) => _drag(size, d.delta),
            child: Stack(
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 14, offset: Offset(0, 4))],
                  ),
                  child: VirtualDisplayPreview(channel: widget.channel, width: _thumbW, fit: BoxFit.cover, radius: 16),
                ),
                Positioned(top: -4, right: -4, child: _closeButton()),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _expandedLayer(Size size) {
    return Stack(
      children: [
        // 点画面以外任何地方都会缩回去
        Positioned.fill(
          child: GestureDetector(
            onTap: () => setState(() => _expanded = false),
            child: ColoredBox(color: Colors.black.withValues(alpha: 0.62)),
          ),
        ),
        Center(
          child: GestureDetector(
            onTap: () {}, // 点画面本身不缩回
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  t('虚拟屏（AI 正在操作）', 'Virtual display (the AI is on it)'),
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
                const SizedBox(height: 8),
                VirtualDisplayPreview(channel: widget.channel, height: size.height * 0.58),
                const SizedBox(height: 10),
                // 虚拟屏没有系统导航栏（小米手势导航下更没有），这里给一排自己的：
                // 返回 / 桌面 / 最近任务，点一下就是往那块屏注入对应的系统键。
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _navButton(Icons.arrow_back_rounded, 'back', t('返回', 'Back')),
                    const SizedBox(width: 18),
                    _navButton(Icons.home_rounded, 'home', t('桌面', 'Home')),
                    const SizedBox(width: 18),
                    _navButton(Icons.crop_square_rounded, 'recents', t('最近任务', 'Recents')),
                  ],
                ),
              ],
            ),
          ),
        ),
        Positioned(top: 12, right: 12, child: SafeArea(child: _closeButton(onDark: true))),
      ],
    );
  }

  Widget _navButton(IconData icon, String key, String label) {
    return Semantics(
      label: label,
      button: true,
      child: GestureDetector(
        onTap: () async {
          await _ch.pressKey(key);
          await Future<void>.delayed(const Duration(milliseconds: 250));
        },
        child: Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white.withValues(alpha: 0.16),
            border: Border.all(color: Colors.white24),
          ),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }

  Widget _closeButton({bool onDark = false}) {
    return GestureDetector(
      onTap: () {
        setState(() => _expanded = false);
        VirtualDisplayOverlayState.hide();
      },
      // 视觉上是 23dp 的小圆点，但触控区扩到 44dp：
      // 72dp 宽的缩略图上，23dp 的点击目标太难点中（手指约 9mm）。
      // 用 behavior: opaque + 外扩 padding 把命中区做大，视觉尺寸不变。
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Container(
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: onDark ? Colors.black45 : Colors.black.withValues(alpha: 0.45),
          ),
          child: Icon(Icons.close_rounded, size: onDark ? 20 : 12, color: Colors.white),
        ),
      ),
    );
  }
}
