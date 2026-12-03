import 'package:flutter_test/flutter_test.dart';
import 'package:mewhub/stock/theme_tags.dart';

/// 题材词库注入的回归测试。
///
/// 守两条纪律：
///  1. 用户词库能替换内置词库，且替换后立即生效
///  2. 恢复内置词库后行为与改造前一致
void main() {
  tearDown(() => ThemeTagger.reset());

  test('默认用内置词库：预填词能命中', () {
    expect(ThemeTagger.tag('公司发布固态电池新品').tier, 1);
    expect(ThemeTagger.tag('公司发布业绩预告').tier, 4);
    expect(ThemeTagger.tag('今天天气不错').tier, 0);
  });

  test('注入用户词库后按新词命中', () {
    ThemeTagger.use([
      const ThemeTier(1, '改变世界', ['我的题材']),
      const ThemeTier(4, '改变个股', ['个股词']),
    ]);
    final hit = ThemeTagger.tag('出现我的题材利好');
    expect(hit.tier, 1);
    expect(hit.keyword, '我的题材');
    // 内置词库里的词不再生效
    expect(ThemeTagger.tag('固态电池').tier, 0);
  });

  test('恢复内置词库', () {
    ThemeTagger.use([
      const ThemeTier(1, '改变世界', ['我的题材']),
    ]);
    ThemeTagger.reset();
    expect(ThemeTagger.tag('固态电池').tier, 1);
    expect(ThemeTagger.tag('我的题材').tier, 0);
  });

  test('取命中的最高档（数字最小）', () {
    ThemeTagger.use([
      const ThemeTier(1, '改变世界', ['机器人']),
      const ThemeTier(4, '改变个股', ['新品']),
    ]);
    expect(ThemeTagger.tag('机器人公司发布新品').tier, 1);
  });
}
