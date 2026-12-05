import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/core/virtual_display_overlay_state.dart';
import 'package:mewhub/ui/widgets/virtual_display_overlay.dart';

/// 虚拟屏悬浮窗的尺寸回归。
///
/// 为什么值得单独测：这个窗是**覆盖在聊天页上的**，尺寸一旦变大，
/// 用户看内容时会被挡。之前 104dp 宽 × 手机 9:19.5 比例 ≈ 225dp 高，
/// 在小屏上盖住小半屏，用户反馈「太大了」。
///
/// 这里锁死三件事：
///  1. 缩略图宽度不超过 80dp
///  2. 缩略图高度不超过 200dp（比例异常时也不能长成一条）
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

  testWidgets('缩略图宽度不超过 80dp', (tester) async {
    final size = await mount(tester);
    expect(size.width, lessThanOrEqualTo(80.0));
    expect(size.width, greaterThan(40.0), reason: '太窄就看不见画面了');
  });

  testWidgets('缩略图高度不超过 200dp', (tester) async {
    final size = await mount(tester);
    expect(size.height, lessThanOrEqualTo(200.0));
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
