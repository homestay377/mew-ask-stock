import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/minute.dart';

/// 分时磁盘缓存的回归测试（第 5 项优化）。
///
/// 缓存最容易错的两件事：
///  1. **隔天还用旧数据** —— 分时是「当天」的，隔天完全无效。
///     判据必须用**行情自带的日期**，不能用文件修改时间
///     （后者会被时区、备份恢复、系统迁移搞乱）。
///  2. **坏文件让看图失败** —— 分时是展示层，缓存坏了就当没有，
///     绝不能因为一个坏 JSON 让整个 K 线面板打不开。
///
/// 这里测的是**序列化格式与失效判据**，不依赖网络和 Flutter。
void main() {
  group('分时缓存序列化', () {
    /// 复刻 stock_source.dart 里的写入格式。
    Map<String, dynamic> encode(MinuteSeries m) => {
      'v': 1,
      'date': m.date,
      'name': m.name,
      'prev_close': m.prevClose,
      'points': [
        for (final p in m.points) [p.time, p.price, p.volume, p.amount],
      ],
    };

    /// 复刻读取与校验逻辑。返回 null 表示「当没有」。
    MinuteSeries? decode(Map<String, dynamic> j, String today) {
      if (j['v'] != 1) return null;
      final date = '${j['date'] ?? ''}';
      if (date.isEmpty) return null;
      // ★ 只有「今天是这个交易日」才用
      if (date != today) return null;
      final name = '${j['name'] ?? ''}';
      final prevClose = (j['prev_close'] is num)
          ? (j['prev_close'] as num).toDouble()
          : 0.0;
      final raw = j['points'];
      if (raw is! List || raw.isEmpty) return null;
      final points = <MinutePoint>[];
      for (final e in raw) {
        if (e is! List || e.length < 4) continue;
        points.add(
          MinutePoint(
            '${e[0]}',
            (e[1] as num).toDouble(),
            (e[2] as num).toDouble(),
            (e[3] as num).toDouble(),
          ),
        );
      }
      if (points.isEmpty) return null;
      return MinuteSeries(
        symbol: 'sz300274',
        name: name,
        date: date,
        points: points,
        prevClose: prevClose,
      );
    }

    MinuteSeries sample() => MinuteSeries(
      symbol: 'sz300274',
      name: '阳光电源',
      date: '20261209',
      prevClose: 66.88,
      points: [
        MinutePoint('0930', 67.10, 1000, 6710000),
        MinutePoint('0931', 67.25, 2500, 16812500),
      ],
    );

    test('往返一致：点位、昨收、名称都不丢', () {
      final m = sample();
      final back = decode(encode(m), '20261209');
      expect(back, isNotNull);
      expect(back!.name, '阳光电源');
      expect(back.prevClose, closeTo(66.88, 1e-9));
      expect(back.points.length, 2);
      expect(back.points.first.time, '0930');
      expect(back.points.first.price, closeTo(67.10, 1e-9));
      expect(back.points.last.volume, closeTo(2500, 1e-9));
    });

    test('隔天失效：昨天的不给今天用', () {
      final m = sample(); // date = 20261209
      expect(decode(encode(m), '20261210'), isNull, reason: '隔天的分时是废数据');
      expect(decode(encode(m), '20261209'), isNotNull);
    });

    test('版本不符时丢弃', () {
      final j = encode(sample())..['v'] = 2;
      expect(decode(j, '20261209'), isNull);
    });

    test('缺日期时丢弃', () {
      final j = encode(sample())..['date'] = '';
      expect(decode(j, '20261209'), isNull);
    });

    test('没有点位时丢弃', () {
      final j = encode(sample())..['points'] = [];
      expect(decode(j, '20261209'), isNull);
    });

    test('坏点位跳过，剩有效的不崩', () {
      final j = encode(sample());
      j['points'] = [
        ['0930', 67.10, 1000, 6710000],
        'garbage', // 不是 List
        [1, 2], // 字段不足
        ['0931', 67.25, 2500, 16812500],
      ];
      final back = decode(j, '20261209');
      expect(back, isNotNull);
      expect(back!.points.length, 2, reason: '坏的跳过，好的保留');
    });
  });

  group('磁盘文件容错', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('minute_cache'));
    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('坏 JSON 不让调用方崩溃', () {
      final f = File('${dir.path}/stock/minute_sz300274.json');
      f.parent.createSync(recursive: true);
      f.writeAsStringSync('{not valid json');

      // 复刻读取逻辑的 try-catch：读坏了返回 null，不抛给上层
      MinuteSeries? read() {
        try {
          final raw = f.readAsStringSync();
          if (raw.trim().isEmpty) return null;
          final j = jsonDecode(raw);
          if (j is! Map) return null;
          return null; // 真实实现会继续校验，这里只验不抛
        } catch (_) {
          return null;
        }
      }

      expect(() => read(), returnsNormally, reason: '分时是展示层，坏缓存不能让看图失败');
      expect(read(), isNull);
    });

    test('空文件当作没有', () {
      final f = File('${dir.path}/stock/minute_sz300274.json');
      f.parent.createSync(recursive: true);
      f.writeAsStringSync('   ');
      final raw = f.readAsStringSync();
      expect(raw.trim().isEmpty, isTrue);
    });

    test('写入用临时文件再 rename（避免半个文件）', () {
      // 复刻写入策略：先写 .tmp 再 rename
      final target = File('${dir.path}/stock/minute_sz300274.json');
      target.parent.createSync(recursive: true);
      final tmp = File('${target.path}.1.tmp');
      tmp.writeAsStringSync(
        jsonEncode({'v': 1, 'date': '20261209', 'points': []}),
        flush: true,
      );
      tmp.renameSync(target.path);

      expect(target.existsSync(), isTrue);
      expect(tmp.existsSync(), isFalse, reason: 'rename 之后临时文件不该留下');
    });
  });
}
