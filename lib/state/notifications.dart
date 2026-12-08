import 'dart:ui';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Local "reply finished" notifications. Permission is requested lazily,
/// only when the user turns the option on.
class Notifier {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  static Future<void> init() async {
    if (_ready) return;
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@drawable/ic_stat_mewhub'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    await _plugin.initialize(settings: settings);
    _ready = true;
  }

  static Future<bool> requestPermission() async {
    await init();
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }
    final ios = _plugin
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >();
    if (ios != null) {
      return await ios.requestPermissions(alert: true, sound: true) ?? false;
    }
    return false;
  }

  /// [accent] tints the small icon and app name, matching the chosen theme colour.
  static Future<void> showDone(
    String title,
    String body, {
    required String conversationId,
    required Color accent,
  }) async {
    try {
      await init();
      await _plugin.show(
        id: _notificationId(conversationId),
        title: title,
        body: body.length > 120 ? '${body.substring(0, 120)}…' : body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'reply',
            'Replies',
            channelDescription: 'Notifies when a reply finishes',
            importance: Importance.defaultImportance,
            icon: '@drawable/ic_stat_mewhub',
            color: accent,
          ),
          iOS: const DarwinNotificationDetails(
            presentAlert: false,
            presentBanner: false,
          ),
        ),
      );
    } catch (_) {}
  }

  /// 股票预警通知。
  ///
  /// 与 [showDone] 分开一个 channel：用户可能想留「回复完成」但关掉「行情预警」，
  /// 共用 channel 就做不到。id 用秒级时间戳，保证多条预警不会互相覆盖。
  /// 返回是否真的发出去了。发失败返回 false，让上层**不要记账**——
  /// 否则这条预警今天再也不会提醒，等于静默丢掉一件该提醒的事。
  static Future<bool> showAlert(
    String title,
    String body, {
    required Color accent,
  }) async {
    try {
      await init();
      await _plugin.show(
        id: DateTime.now().millisecondsSinceEpoch.remainder(1 << 31),
        title: title,
        body: body.length > 160 ? '${body.substring(0, 160)}…' : body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'stock_alert',
            'Stock alerts',
            channelDescription: 'Notifies when a price alert triggers',
            importance: Importance.high,
            priority: Priority.high,
            icon: '@drawable/ic_stat_mewhub',
            color: accent,
          ),
          iOS: const DarwinNotificationDetails(
            presentAlert: true,
            presentBanner: true,
          ),
        ),
      );
      return true;
    } catch (_) {
      // 通知发不出去不影响 App 主流程，但要如实返回 false。
      return false;
    }
  }

  static int _notificationId(String conversationId) => conversationId.codeUnits
      .fold<int>(0, (hash, unit) => (hash * 31 + unit) & 0x7fffffff);
}
