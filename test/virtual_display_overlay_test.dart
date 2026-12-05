import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/core/virtual_display_overlay_state.dart';
import 'package:mewhub/ui/widgets/virtual_display_overlay.dart';

/// 虚拟屏缩略图的尺寸回归。
///
/// 说明：这个缩略图**不是**用户说的「悬浮图标」——那个是原生侧的保活悬浮条
/// （`KeepAliveBridge.kt` 的 FloatingBadge）。2026-12-05 曾误把这个缩略图改小，
/// 现已还原为 104dp。
///
/// 这里锁死三件事，防止以后又被动到：
///  1. 缩略图宽度就是 104dp（不能悄悄改小）
///  2. 缩略图高度不超过 320dp（比例异常时也不能长成一条）
///  3. 整个悬浮窗落在屏幕内
void main() {
  setUp(() => VirtualDisplayOverlayState.hide());

  /// 把悬浮窗挂到一个固定尺寸的屏幕上，返回测量结果。
  Future<Size> mount(WidgetTester tester, {Size screen = const Size(393, 851)}) async {
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    VirtualDisplayOverlayState.show();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Stack(children: [VirtualDisplayOverlay()])),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    // 悬浮窗的可见部分：带圆角阴影的那块 DecoratedBox
    final box = find.byType(DecoratedBox).first;
    return tester.getSize(box);
  }

  testWidgets('缩略图宽度是 104dp（不是悬浮图标，别改它）', (tester) async {
    final size = await mount(tester);
    expect(size.width, closeTo(104.0, 2.0));
  });

  testWidgets('缩略图高度不超过 320dp', (tester) async {
    final size = await mount(tester);
    expect(size.height, lessThanOrEqualTo(320.0));
  });

  testWidgets('小屏（360dp）上也落在屏幕内', (tester) async {
    const screen = Size(360, 640);
    await mount(tester, screen: screen);
    final rect = tester.getRect(find.byType(VirtualDisplayOverlay));
    expect(rect.left, greaterThanOrEqualTo(-1));
    expect(rect.top, greaterThanOrEqualTo(-1));
    expect(rect.right, lessThanOrEqualTo(screen.width + 1));
    expect(rect.bottom, lessThanOrEqualTo(screen.height + 1));
  });

  testWidgets('隐藏时没有关闭按钮', (tester) async {
    VirtualDisplayOverlayState.hide();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Stack(children: [VirtualDisplayOverlay()])),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byIcon(Icons.close_rounded), findsNothing);
  });
}
