/// 被吞掉的异常，统一在这里留一行现场。
///
/// 项目里原先散着二十多处 `catch (_) {}`：从控制流看是「忽略即可」——备份写不成、
/// 主题存不住、定位停在旧值，界面照常跑，用户只看到「设置没生效」。
/// 但真出问题时没有人能回答「到底哪一步失败了」：日志里连一句被吞掉的异常都没有。
///
/// 这个文件**不改变控制流**，只补现场：
///  - 仍然不向上抛（调用方原本就没打算处理）；
///  - 一律打一行（release 也打，否则线上等于没记）；
///  - 堆栈只在 debug 打，避免 release 刷屏；
///  - [tag] 用「模块.动作」，方便 `adb logcat | grep caught` 定位。
library;

import 'package:flutter/foundation.dart';

/// 记录一个被 `catch` 接住、但选择不向上抛的异常。
void logCaught(Object error, StackTrace stack, String tag, {String? detail}) {
  final extra = detail == null || detail.isEmpty ? '' : ' ($detail)';
  debugPrint('[caught] $tag$extra: $error');
  if (kDebugMode) debugPrintStack(stackTrace: stack, maxFrames: 8);
}
