import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../ai/provider_config.dart';
import '../core/i18n.dart';
import '../core/net.dart';
import '../core/paths.dart';
import '../core/util.dart';
import '../data/assistant.dart';
import '../data/defaults.dart';
import '../data/provider_branding.dart';
import '../data/models_misc.dart';
import '../data/proxy_config.dart';
import '../data/settings.dart';
import '../data/stock_defaults.dart';
import '../core/log.dart';

/// Holds [AppSettings] and persists them.
///
/// Non-secret settings go to a JSON file in the app sandbox. Secrets (API
/// keys, passwords, auth headers) are split out and kept in the platform
/// keystore (iOS Keychain, Android Keystore-backed storage).
class SettingsStore extends ChangeNotifier {
  SettingsStore._(this._settings);

  static const _secretsKey = 'mewhub.secrets.v1';
  static const _secure = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  AppSettings _settings;
  AppSettings get value => _settings;
  Timer? _saveTimer;
  Future<void> _flushQueue = Future<void>.value();

  static Future<SettingsStore> load() async {
    final file = File(AppPaths.settingsPath);
    Map<String, dynamic> json = {};
    if (await file.exists()) {
      try {
        json = asMap(jsonDecode(await file.readAsString()));
      } catch (e) {
        // Corrupt file: keep a copy for recovery and start fresh.
        await file.copy('${file.path}.corrupt-${DateTime.now().millisecondsSinceEpoch}');
      }
    }
    Map<String, dynamic> secrets = {};
    try {
      final raw = await _secure.read(key: _secretsKey);
      if (raw != null) secrets = asMap(jsonDecode(raw));
    } catch (e, st) {
      logCaught(e, st, 'settings_store.load');
    }
    final s = _injectSecrets(AppSettings.fromJson(json), secrets);
    final store = SettingsStore._(await _ensureBuiltinStockKnowledge(s));
    store._applyRuntime();
    return store;
  }

  /// 内置股票知识的版本号。
  ///
  /// ★ 改世界书/模式/快捷短语内容时**必须**把这个数字 +1，
  ///   否则老用户永远拿不到更新：种子逻辑靠标记文件判断「装过没有」，
  ///   标记在就一直跳过。v1 是初版，v2 重写了世界书关键词、
  ///   修掉了与新报告口径冲突的表述。
  static const stockKnowledgeVersion = 2;

  /// 补齐内置的缠论世界书与股票模式。
  ///
  /// **按版本补**：标记文件里存版本号，低于当前版本就重新补一遍。
  /// 用户手动删掉的条目会被重新加回来——这是刻意的：
  /// 世界书是「口径说明」，删掉会让模型用错定义，比多一条更危险。
  static Future<AppSettings> _ensureBuiltinStockKnowledge(AppSettings s) async {
    final flag = File('${AppPaths.support.path}/.stock_knowledge_seeded');
    if (await flag.exists()) {
      final v = int.tryParse((await flag.readAsString()).trim()) ?? 0;
      if (v >= stockKnowledgeVersion) return s;
    }

    try {
      if (await flag.parent.exists()) {
        await flag.writeAsString('$stockKnowledgeVersion', flush: true);
      }
    } catch (_) {
      // 标记写不进去就退化成「每次都补」，不影响使用
    }

    final existingBooks = {for (final b in s.lorebooks) b.id};
    final existingModes = {for (final m in s.modes) m.id};

    final newBooks = [
      for (final b in defaultStockLorebooks())
        if (!existingBooks.contains(b.id)) b,
    ];
    final newModes = [
      for (final m in defaultStockModes())
        if (!existingModes.contains(m.id)) m,
    ];
    // 顺带补上股票分析快捷短语（同一标记控制，只装一次）。
    final existingQuick = {for (final q in s.quickMessages) q.id};
    final newQuick = [
      for (final q in [...defaultStockQuickMessages(), ...defaultStockAnalysisQuickMessages()])
        if (!existingQuick.contains(q.id)) q,
    ];

    if (newBooks.isEmpty && newModes.isEmpty && newQuick.isEmpty) return s;

    final books = [...s.lorebooks, ...newBooks];

    // 世界书和模式都是「按助手挂载」的（assistant.lorebookIds / modeIds）。
    // 开了股票工具的助手自动挂上，否则装了却没人引用，等于没写。
    //
    // ★ 模式之前一直没挂：defaultStockModes() 装进 settings.modes，
    //   但没有任何地方给 assistant.modeIds 赋值，三个模式写了却从没生效。
    final bookIds = {for (final b in newBooks) b.id};
    final modeIds = {for (final m in newModes) m.id};
    final assistants = [
      for (final a in s.assistants)
        if (a.enableStockTools)
          a.copyWith(lorebookIds: {...a.lorebookIds, ...bookIds}, modeIds: {...a.modeIds, ...modeIds})
        else
          a,
    ];

    return s.copyWith(
      lorebooks: books,
      modes: [...s.modes, ...newModes],
      assistants: assistants,
      quickMessages: [...s.quickMessages, ...newQuick],
    );
  }

  void update(AppSettings Function(AppSettings s) fn) {
    final next = fn(_settings);
    _settings = next.copyWith(providers: normalizeProviders(next.providers));
    _applyRuntime();
    notifyListeners();
    _scheduleSave();
  }

  void replace(AppSettings s) => update((_) => s);

  void _applyRuntime() {
    I18n.apply(_settings.language);
    final proxyById = {for (final proxy in _settings.proxies) proxy.id: proxy.url};
    final defaultProxy = proxyById[_settings.defaultProxyId] ?? _settings.proxy;
    final providerProxies = <String, String>{};
    for (final provider in _settings.providers) {
      final url = proxyById[provider.proxyId];
      if (provider.proxyId.isNotEmpty && url != null && url.isNotEmpty) providerProxies[provider.id] = url;
    }
    final changed =
        NetConfig.userAgent != _settings.userAgent ||
        NetConfig.proxy != defaultProxy ||
        NetConfig.connectTimeout != Duration(seconds: _settings.network.connectTimeoutSeconds) ||
        NetConfig.responseTimeout != Duration(seconds: _settings.network.responseTimeoutSeconds) ||
        NetConfig.streamIdleTimeout != Duration(seconds: _settings.network.streamIdleSeconds) ||
        !_sameMap(NetConfig.providerProxies, providerProxies);
    NetConfig.userAgent = _settings.userAgent;
    NetConfig.proxy = defaultProxy;
    NetConfig.providerProxies = providerProxies;
    NetConfig.connectTimeout = Duration(seconds: _settings.network.connectTimeoutSeconds);
    NetConfig.responseTimeout = Duration(seconds: _settings.network.responseTimeoutSeconds);
    NetConfig.streamIdleTimeout = Duration(seconds: _settings.network.streamIdleSeconds);
    if (changed) Net.reconfigure();
  }

  static bool _sameMap(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((entry) => b[entry.key] == entry.value);

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), flush);
  }

  Future<void> flush() {
    _saveTimer?.cancel();
    final s = _settings;
    final write = _flushQueue.then((_) => _writeSnapshot(s));
    _flushQueue = write.catchError((Object _) {});
    return write;
  }

  Future<void> _writeSnapshot(AppSettings s) async {
    final json = s.toJson(withSecrets: false);
    _stripSecrets(json);
    final file = File(AppPaths.settingsPath);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(json), flush: true);
    await tmp.rename(file.path);
    try {
      await _secure.write(key: _secretsKey, value: jsonEncode(_extractSecrets(s)));
    } catch (e) {
      debugPrint('secure storage write failed: $e');
    }
  }

  // ------------------------------------------------------------------ secrets

  static Map<String, dynamic> _extractSecrets(AppSettings s) => {
    'providers': {
      for (final p in s.providers)
        if (p.apiKey.isNotEmpty) p.id: p.apiKey,
    },
    'search': {
      for (final e in s.searchServices)
        if (e.apiKey.isNotEmpty) e.id: e.apiKey,
    },
    'mcp': {
      for (final m in s.mcpServers)
        if (m.headers.isNotEmpty) m.id: m.headers,
    },
    'webdav': s.webDav.password,
    'proxy': s.proxy,
    'proxies': {
      for (final proxy in s.proxies)
        if (proxy.url.isNotEmpty) proxy.id: proxy.url,
    },
  };

  static void _stripSecrets(Map<String, dynamic> json) {
    for (final e in asList(json['searchServices'])) {
      (e as Map)['apiKey'] = '';
    }
    for (final e in asList(json['mcpServers'])) {
      (e as Map)['headers'] = <String, String>{};
    }
    json['proxy'] = '';
    for (final e in asList(json['proxies'])) {
      if (e is Map) e['url'] = '';
    }
  }

  static AppSettings _injectSecrets(AppSettings s, Map<String, dynamic> secrets) {
    final pk = asMap(secrets['providers']);
    final sk = asMap(secrets['search']);
    final mk = asMap(secrets['mcp']);
    final proxySecrets = asMap(secrets['proxies']);
    final proxies = [
      for (final proxy in s.proxies)
        proxy.copyWith(url: proxySecrets[proxy.id] is String ? proxySecrets[proxy.id] as String : proxy.url),
    ];
    final legacyProxy = secrets['proxy'] is String ? secrets['proxy'] as String : s.proxy;
    var defaultProxyId = s.defaultProxyId;
    if (proxies.isEmpty && legacyProxy.trim().isNotEmpty) {
      proxies.add(ProxyConfig(id: 'legacy-proxy', url: legacyProxy));
      defaultProxyId = 'legacy-proxy';
    }
    return s.copyWith(
      providers: [for (final p in s.providers) pk[p.id] is String ? p.copyWith(apiKey: pk[p.id] as String) : p],
      searchServices: [
        for (final e in s.searchServices) sk[e.id] is String ? e.copyWith(apiKey: sk[e.id] as String) : e,
      ],
      mcpServers: [
        for (final m in s.mcpServers)
          mk[m.id] is Map ? m.copyWith(headers: asMap(mk[m.id]).map((k, v) => MapEntry(k, v.toString()))) : m,
      ],
      webDav: secrets['webdav'] is String ? s.webDav.copyWith(password: secrets['webdav'] as String) : null,
      proxy: '',
      proxies: proxies,
      defaultProxyId: proxies.any((e) => e.id == defaultProxyId) ? defaultProxyId : '',
    );
  }

  // ------------------------------------------------------------- conveniences

  void upsertProvider(ProviderConfig p) => update((s) {
    final list = [...s.providers];
    final i = list.indexWhere((e) => e.id == p.id);
    if (i >= 0) {
      list[i] = p;
    } else {
      list.add(p);
    }
    return s.copyWith(providers: list);
  });

  void removeProvider(String id) {
    if (id == zakoProviderId) return;
    update((s) => s.copyWith(providers: s.providers.where((e) => e.id != id).toList()));
  }

  void upsertProxy(ProxyConfig proxy) => update((s) {
    final list = [...s.proxies];
    final index = list.indexWhere((e) => e.id == proxy.id);
    if (index >= 0) {
      list[index] = proxy;
    } else {
      list.add(proxy);
    }
    return s.copyWith(proxies: list);
  });

  void removeProxy(String id) => update(
    (s) => s.copyWith(
      proxies: s.proxies.where((e) => e.id != id).toList(),
      defaultProxyId: s.defaultProxyId == id ? '' : s.defaultProxyId,
      providers: [for (final p in s.providers) p.proxyId == id ? p.copyWith(proxyId: '') : p],
    ),
  );

  void upsertAssistant(Assistant a) => update((s) {
    final list = [...s.assistants];
    final i = list.indexWhere((e) => e.id == a.id);
    if (i >= 0) {
      list[i] = a;
    } else {
      list.add(a);
    }
    return s.copyWith(assistants: list);
  });

  void removeAssistant(String id) => update((s) {
    if (s.assistants.length <= 1) return s;
    final list = s.assistants.where((e) => e.id != id).toList();
    return s.copyWith(assistants: list, currentAssistantId: s.currentAssistantId == id ? list.first.id : null);
  });

  void upsertMcp(McpServerConfig m) => update((s) {
    final list = [...s.mcpServers];
    final i = list.indexWhere((e) => e.id == m.id);
    if (i >= 0) {
      list[i] = m;
    } else {
      list.add(m);
    }
    return s.copyWith(mcpServers: list);
  });

  void upsertLorebook(Lorebook b) => update((s) {
    final list = [...s.lorebooks];
    final i = list.indexWhere((e) => e.id == b.id);
    if (i >= 0) {
      list[i] = b;
    } else {
      list.add(b);
    }
    return s.copyWith(lorebooks: list);
  });

  @override
  void dispose() {
    flush();
    super.dispose();
  }
}
