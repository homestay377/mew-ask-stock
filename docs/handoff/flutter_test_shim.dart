/// 极简 flutter_test 替身：在没有 Flutter SDK 的环境里跑断言逻辑。
///
/// 用法：把它放到项目的 tool/ 目录，然后用 `dart run` 跑测试文件。
/// 见 HANDOFF.md 的「本地跑测试」一节。
///
/// 支持：group / test / setUp / tearDown（按组隔离）、异步 body、
/// expect 的 closeTo / contains / containsAll / isNull / isNotNull /
/// isTrue / isFalse / isEmpty / isNotEmpty / isNot / greaterThan /
/// returnsNormally、List 逐元素比较、Map 判空。
library;

class _Fail implements Exception {
  _Fail(this.msg);
  final String msg;
  @override
  String toString() => msg;
}

class _CloseTo { _CloseTo(this.value, this.tolerance); final num value; final num tolerance; }
class _Contains { _Contains(this.needle); final String needle; }
class _ContainsAll { _ContainsAll(this.items); final List<dynamic> items; }
class _IsNull {}
class _IsNotNull {}
class _IsTrue {}
class _IsFalse {}
class _IsEmpty {}
class _IsNotEmpty {}
class _IsNot { _IsNot(this.inner); final dynamic inner; }
class _GreaterThan { _GreaterThan(this.value); final num value; }
class _ReturnsNormally {}

_CloseTo closeTo(num v, num t) => _CloseTo(v, t);
_Contains contains(String s) => _Contains(s);
_ContainsAll containsAll(List<dynamic> v) => _ContainsAll(v);
final isNull = _IsNull();
final isNotNull = _IsNotNull();
final isTrue = _IsTrue();
final isFalse = _IsFalse();
final isEmpty = _IsEmpty();
final isNotEmpty = _IsNotEmpty();
_IsNot isNot(dynamic v) => _IsNot(v);
_GreaterThan greaterThan(num v) => _GreaterThan(v);
final returnsNormally = _ReturnsNormally();

/// 支持 List / Map / Set / String 的长度。
int _lenOf(dynamic v) {
  if (v is Map) return v.length;
  if (v is Set) return v.length;
  if (v is String) return v.length;
  if (v is Iterable) return v.length;
  return -1;
}

void expect(dynamic actual, dynamic matcher, {String? reason}) {
  String fail(String d) => reason == null ? d : '$d（$reason）';

  if (matcher is _IsNot) {
    var failed = false;
    try { expect(actual, matcher.inner); failed = true; } catch (_) {}
    if (failed) throw _Fail(fail('期望不等于 ${matcher.inner}，实际 $actual'));
    return;
  }
  if (matcher is _ContainsAll) {
    final a = (actual as Iterable).toList();
    final missing = matcher.items.where((e) => !a.contains(e)).toList();
    if (missing.isNotEmpty) throw _Fail(fail('缺少 $missing'));
    return;
  }
  if (matcher is _ReturnsNormally) {
    try {
      final r = (actual as dynamic Function())();
      if (r is Future) throw _Fail(fail('returnsNormally 不支持异步'));
    } catch (e) {
      throw _Fail(fail('期望正常返回，实际抛了：$e'));
    }
    return;
  }

  bool ok;
  String desc;
  if (matcher is _CloseTo) {
    ok = ((actual as num) - matcher.value).abs() <= matcher.tolerance;
    desc = '期望 $actual ≈ ${matcher.value} (±${matcher.tolerance})';
  } else if (matcher is _Contains) {
    ok = '$actual'.contains(matcher.needle);
    desc = '期望含 "${matcher.needle}"';
  } else if (matcher is _IsNull) {
    ok = actual == null; desc = '期望 null，实际 $actual';
  } else if (matcher is _IsNotNull) {
    ok = actual != null; desc = '期望非 null';
  } else if (matcher is _IsTrue) {
    ok = actual == true; desc = '期望 true，实际 $actual';
  } else if (matcher is _IsFalse) {
    ok = actual == false; desc = '期望 false，实际 $actual';
  } else if (matcher is _IsEmpty) {
    ok = _lenOf(actual) == 0; desc = '期望空，实际 $actual';
  } else if (matcher is _IsNotEmpty) {
    ok = _lenOf(actual) > 0; desc = '期望非空';
  } else if (matcher is _GreaterThan) {
    ok = (actual as num) > matcher.value; desc = '期望 > ${matcher.value}';
  } else if (actual is List && matcher is List) {
    ok = actual.length == matcher.length;
    if (ok) {
      for (var i = 0; i < actual.length; i++) {
        if (actual[i] != matcher[i]) { ok = false; break; }
      }
    }
    desc = '期望 $matcher，实际 $actual';
  } else {
    ok = actual == matcher; desc = '期望 $matcher，实际 $actual';
  }
  if (!ok) throw _Fail(fail(desc));
}

class _Case {
  _Case(this.name, this.body, this.setUp, this.tearDown, this.group);
  final String name;
  final dynamic Function() body;
  final List<dynamic Function()> setUp;
  final List<dynamic Function()> tearDown;
  final String group;
}

final List<_Case> _cases = <_Case>[];
final List<String> _groupStack = <String>[];
final List<dynamic Function()> _setUps = <dynamic Function()>[];
final List<dynamic Function()> _tearDowns = <dynamic Function()>[];

void group(String name, void Function() body) {
  _groupStack.add(name);
  // 与 flutter_test 一致：setUp/tearDown 按组作用域隔离。
  // 这条很重要——早期版本做成全局累积，掩盖了真实的测试隔离 bug。
  final savedUp = List<dynamic Function()>.of(_setUps);
  final savedDown = List<dynamic Function()>.of(_tearDowns);
  _setUps.clear();
  _tearDowns.clear();
  try {
    body();
  } finally {
    _setUps..clear()..addAll(savedUp);
    _tearDowns..clear()..addAll(savedDown);
    _groupStack.removeLast();
  }
}

void setUp(dynamic Function() f) => _setUps.add(f);
void tearDown(dynamic Function() f) => _tearDowns.add(f);

void test(String name, dynamic Function() body) {
  _cases.add(_Case(name, body, List.of(_setUps), List.of(_tearDowns), _groupStack.join(' > ')));
}

/// 跑已注册的用例，返回失败数。
Future<int> runRegistered() async {
  var failed = 0;
  var passed = 0;
  String? lastGroup;
  for (final c in _cases) {
    if (c.group != lastGroup) {
      print('\n[${c.group}]');
      lastGroup = c.group;
    }
    try {
      for (final s in c.setUp) {
        final r = s();
        if (r is Future) await r;
      }
      final r = c.body();
      if (r is Future) await r;
      print('  ok   ${c.name}');
      passed++;
    } catch (e) {
      print('  FAIL ${c.name}\n       $e');
      failed++;
    } finally {
      for (final t in c.tearDown) {
        try {
          final r = t();
          if (r is Future) await r;
        } catch (_) {}
      }
    }
  }
  print('\n通过 $passed / ${_cases.length}，失败 $failed');
  return failed;
}
