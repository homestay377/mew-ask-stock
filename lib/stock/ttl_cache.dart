/// 极简内存 TTL 缓存。只读数据（消息面/基本面/主线）用它避免重复请求、降低风控风险。
library;

class TtlCache {
  TtlCache._();
  static final Map<String, ({Object? value, DateTime at})> _m = {};

  static T? get<T>(String key, Duration ttl) {
    final e = _m[key];
    if (e == null) return null;
    if (DateTime.now().difference(e.at) > ttl) {
      _m.remove(key);
      return null;
    }
    final v = e.value;
    return v is T ? v : null;
  }

  static void put(String key, Object? value) => _m[key] = (value: value, at: DateTime.now());

  static void clear() => _m.clear();
}
