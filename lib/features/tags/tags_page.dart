import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../widgets/tag_mention_chip.dart';
import '../../core/design_tokens.dart';
import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../core/tag_icons.dart';
import '../../core/tag_subscription.dart';
import '../../core/test_fixtures.dart';
import '../../core/utils.dart';
import 'tag_discussions_page.dart';
import 'tag_subscription_sheet.dart';

/// 板块浏览（方案 E · 杂志色块包裹）：
/// 每个主板是一整块取自官网配色的渐变 section，子版以白卡内嵌其中，
/// 用「封闭色块」本身表达「主板 → 子版」的归属关系。
class TagsPage extends StatefulWidget {
  const TagsPage({Key? key}) : super(key: key);

  @override
  State<TagsPage> createState() => _TagsPageState();
}

class _TagsPageState extends State<TagsPage> {
  List<Tag>? _tags;
  String? _error;
  bool _testMode = false;

  @override
  void initState() {
    super.initState();
    _testMode = _readTestMode();
    _load();
  }

  bool _readTestMode() {
    try {
      return context.read<SettingsState>().testTags;
    } on ProviderNotFoundException {
      return false;
    }
  }

  /// 拉取板块列表。已有数据时保留旧内容，避免刷新把滚动位置顶回顶部。
  Future<void> _load() async {
    _testMode = _readTestMode();
    try {
      final tags = _testMode
          ? TestFixtures.tags
          : await ForumService.instance.getTags();
      if (!mounted) return;
      setState(() {
        _tags = tags;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  void _openTag(Tag tag) {
    // login-only 对游客是 404，进去只会是一页空白 + 报错。
    // 与其让它跳进去失败，不如在这里说明白：登录后才看得到。
    if (tag.slug == 'login-only' && !context.read<AuthState>().isLoggedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该板块仅登录可见，请先登录')),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TagDiscussionsPage(tag: tag, testData: _testMode),
      ),
    );
  }

  /// 打开某个板块的关注设置；选「隐藏」后该板块会进入我的屏蔽列表。
  Future<void> _openSubscription(Tag tag) async {
    if (_testMode) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('功能测试模式不提交操作')),
      );
      return;
    }
    if (!context.read<AuthState>().isLoggedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('登录后才能设置板块关注')),
      );
      return;
    }
    final result = await showTagSubscriptionSheet(context, tag);
    if (!mounted || result == null) return;

    // 只改这一个板块的状态：重新拉整个列表会让 FutureBuilder 闪一下加载态，
    // 还会把用户正看着的位置弹回顶部。
    final tags = _tags;
    if (tags != null) {
      setState(() {
        _tags = [
          for (final t in tags)
            if (t.id == tag.id) t.copyWithSubscription(result.apiValue) else t,
        ];
      });
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result == TagSubscription.hide
              ? '${tag.name} 已隐藏，可在「我的 → 屏蔽列表」里恢复'
              : '${tag.name} 的关注方式已设为「${result.label}」',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final testMode = context.watch<SettingsState>().testTags;
    if (testMode != _testMode) {
      _testMode = testMode;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
    final tags = _tags;

    return Scaffold(
      appBar: AppBar(title: const Text('板块')),
      body: tags == null
          ? (_error == null
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2.5))
              : _errorView(scheme))
          : _listView(tags),
    );
  }

  Widget _errorView(ColorScheme scheme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: scheme.primary.withOpacity(0.08),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.cloud_off, size: 34, color: scheme.primary),
          ),
          const SizedBox(height: 16),
          Text('板块加载失败',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface)),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: () {
              setState(() => _error = null);
              _load();
            },
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _listView(List<Tag> tags) {
    // 这两个是「性质」标签，不是内容板块：它们在官网也没有子版和板块卡，
    // 混在板块列表里会让人以为是个普通分区。抽出来放到页尾当胶囊。
    const footerSlugs = <String>{'ai-generate', 'login-only'};
    final footer = <Tag>[
      for (final t in tags)
        if (footerSlugs.contains(t.slug)) t,
    ];
    // login-only 板块对游客不返回：`/api/tags` 里根本没有它，
    // 直接访问 `/t/login-only` 也是 404。可它确实存在，只是要登录才看得到。
    // 不补一枚占位胶囊，游客就完全不知道有这么一个板块。
    if (!footer.any((t) => t.slug == 'login-only')) {
      footer.add(Tag.fromJson(const {
        'id': 'login-only',
        'attributes': {
          'name': '仅登录可见',
          'slug': 'login-only',
        },
      }));
    }
    final grouped = ForumService.groupTags(
      tags.where((t) => !footerSlugs.contains(t.slug)).toList(),
    );
    final parents = grouped.keys.toList();

    if (parents.isEmpty && footer.isEmpty) {
      return const Center(child: Text('暂无板块'));
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
        // 多出来的一格留给页尾胶囊。
        itemCount: parents.length + (footer.isEmpty ? 0 : 1),
        itemBuilder: (context, i) {
          if (i >= parents.length) return _footerTags(footer);
          final parent = parents[i];
          return Padding(
            padding: const EdgeInsets.only(bottom: 13),
            child: _TagGroup(
              parent: parent,
              children: grouped[parent]!,
              onTapTag: _openTag,
              onSubscription: _openSubscription,
            ),
          );
        },
      ),
    );
  }

  /// 页尾的「性质」标签，和正文里的板块标签用同一套胶囊。
  Widget _footerTags(List<Tag> tags) {
    return Padding(
      padding: const EdgeInsets.only(top: 3, bottom: 8),
      child: Wrap(
        spacing: 7,
        runSpacing: 7,
        alignment: WrapAlignment.center,
        children: [
          for (final t in tags)
            TagMentionChip(
              name: t.name,
              icon: TagIcons.of(t),
              color: colorFromHex(t.color,
                  fallback: Theme.of(context).colorScheme.primary),
              padding: EdgeInsets.zero,
              dense: false,
              onTap: () => _openTag(t),
            ),
        ],
      ),
    );
  }
}

/// 官网色为空时的中性回退（墨绿灰，与品牌色同色系）。
const Color _fallbackBoardColor = Color(0xFF4B5B52);

/// 主题色盘：主板从这几个色位里轮着取，跟随 App 主题（含动态取色）变化。
///
/// 不用官网 tag.color：动态取色开着时，官网色和壁纸取出来的整套配色
/// 完全不在一个色系里，一块块铺开很跳。改成从主题盘分配后，换主题
/// 或换壁纸，板块色会跟着一起变。
List<Color> _boardPalette(ColorScheme scheme) => <Color>[
      scheme.primary,
      scheme.tertiary,
      scheme.secondary,
      scheme.primaryContainer,
      scheme.tertiaryContainer,
      scheme.secondaryContainer,
    ];

/// 取主板色相，并把明度收敛到「白字对比度 ≥ 4.5:1」（WCAG AA）。
///
/// 色盘里深浅都有（primary 通常很深，container 很浅），直接配白字会
/// 看不清。这里保留色相，按真实的 gamma 相对亮度逐步压暗/提亮，直到
/// 白字对比度达标。
Color boardColor(Tag tag, [ColorScheme? scheme]) {
  final palette = scheme == null ? null : _boardPalette(scheme);
  // 按 slug 稳定散列：同一个板块每次进来都是同一个颜色，不会跳。
  final Color raw;
  if (palette != null && palette.isNotEmpty) {
    final seed = tag.slug.isEmpty ? tag.name : tag.slug;
    var h = 0;
    for (final unit in seed.codeUnits) {
      h = (h * 31 + unit) & 0x7fffffff;
    }
    raw = palette[h % palette.length];
  } else {
    final parsed = Tag.parseColor(tag.color);
    raw = parsed != null ? Color(parsed) : _fallbackBoardColor;
  }

  // sRGB 通道线性化 + WCAG 相对亮度。
  double relativeLuminance(Color c) {
    double lin(int v) {
      final s = v / 255;
      return s <= 0.03928
          ? s / 12.92
          : ((s + 0.055) / 1.055) *
              ((s + 0.055) / 1.055) *
              ((s + 0.055) / 1.055);
    }

    return 0.2126 * lin(c.red) + 0.7152 * lin(c.green) + 0.0722 * lin(c.blue);
  }

  // 白字对比度 = 1.05 / (L + 0.05)，要求 ≥ 4.5 → L ≤ 0.1833。
  const maxLuma = 0.183;
  var out = raw;
  for (var i = 0; i < 24 && relativeLuminance(out) > maxLuma; i++) {
    out = Color.lerp(out, Colors.black, 0.05)!;
  }
  // 过暗的字底色可略提亮，避免纯黑糊成一片（对比度上限无需担心）。
  for (var i = 0; i < 6 && relativeLuminance(out) < 0.025; i++) {
    out = Color.lerp(out, Colors.white, 0.04)!;
  }
  return out;
}

class _TagGroup extends StatelessWidget {
  const _TagGroup({
    required this.parent,
    required this.children,
    required this.onTapTag,
    required this.onSubscription,
  });

  final Tag parent;
  final List<Tag> children;
  final void Function(Tag) onTapTag;
  final void Function(Tag) onSubscription;

  @override
  Widget build(BuildContext context) {
    // 主板用纯色，不做渐变：整块铺一个色相更干净。
    // 深色主题里压暗三成：大面积亮色块在暗背景上非常刺眼，
    // 压暗后白字对比反而更高，色相仍然认得出是哪个板块。
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final base = isDark
        ? Color.lerp(boardColor(parent, scheme), Colors.black, 0.32)!
        : boardColor(parent, scheme);
    // 透一点底，满不透明的色块占满整屏时太重。
    final alpha = isDark ? 0.86 : 0.82;
    final count = children.length;

    return Container(
      decoration: BoxDecoration(
        color: base.withOpacity(alpha),
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        boxShadow: [
          BoxShadow(
            color: base.withOpacity(0.22),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 13, 14, count > 0 ? 13 : 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 主板头部：语义图标 + 名称 + 数量聚合 + 进入箭头，整体可点。
            InkWell(
              onTap: () => onTapTag(parent),
              borderRadius: BorderRadius.circular(AppTokens.radiusMd),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.18),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(
                      TagIcons.of(parent),
                      size: 21,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          parent.name.isEmpty ? '全部板块' : parent.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 关注设置入口：图标直接反映当前状态，点开是五档选择。
                  _SubscriptionButton(
                    subscription: TagSubscription.fromApi(parent.subscription),
                    onPressed: () => onSubscription(parent),
                  ),
                  const Icon(Icons.chevron_right,
                      size: 18, color: Colors.white),
                ],
              ),
            ), // 子版白卡内嵌在主板色块内部，形成「包裹」归属。
            if (count > 0) ...[
              const SizedBox(height: 12),
              // 用 Wrap 而不是定高网格：名字要能折行，网格的
              // childAspectRatio 是死高的，一折行就被裁掉半截。
              LayoutBuilder(
                builder: (context, box) {
                  // 两列：减掉中间 8 的间距再对半。
                  final tileWidth = (box.maxWidth - 8) / 2;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final c in children)
                        SizedBox(
                          width: tileWidth,
                          child: _ChildTile(
                            tag: c,
                            accent: base,
                            onTap: () => onTapTag(c),
                            onSubscription: () => onSubscription(c),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 内嵌子版白卡：真实项目 logo + 名称 + 帖子数。

/// 主板头部的关注设置按钮：白色半透明底，图标随当前状态变化。
class _SubscriptionButton extends StatelessWidget {
  const _SubscriptionButton({
    required this.subscription,
    required this.onPressed,
  });

  final TagSubscription subscription;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final active = subscription.isActive;
    return Tooltip(
      message: active ? '关注设置：${subscription.label}' : '关注设置',
      child: InkResponse(
        onTap: onPressed,
        radius: 20,
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(active ? 0.28 : 0.14),
            shape: BoxShape.circle,
          ),
          child: Icon(
            active ? subscription.icon : Icons.notifications_none_rounded,
            size: 17,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}

class _ChildTile extends StatelessWidget {
  const _ChildTile({
    required this.tag,
    required this.accent,
    required this.onTap,
    required this.onSubscription,
  });

  final Tag tag;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback onSubscription;

  @override
  Widget build(BuildContext context) {
    // 浅色主题：主板色混白 32%，浅卡 + 深字；
    // 深色主题：卡片色混主板色 26%，深卡 + 亮字，避免暗界面里一片浅色格子。
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardSurface =
        Theme.of(context).cardTheme.color ?? Theme.of(context).cardColor;
    final cardTint = isDark
        ? Color.lerp(cardSurface, accent, 0.26)!
        : Color.lerp(Colors.white, accent, 0.32)!;
    final titleColor =
        isDark ? const Color(0xFFEAEFEA) : const Color(0xFF26332B);
    // 图标用子版自己的颜色，不再走项目 logo（logo 和板块色容易撞）。
    // 深色主题下卡底是深色，官网那些偏暗的子版色会糊掉，提亮一档。
    final raw = colorFromHex(tag.color, fallback: accent);
    final dotColor = isDark
        ? Color.lerp(raw, Colors.white, 0.35)!
        : Color.lerp(raw, Colors.black, 0.12)!;
    return Material(
      color: cardTint,
      // 不描边：卡片底色已经和主板色块拉开，细边只会显脏。
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(11),
      ),
      child: InkWell(
        onTap: onTap,
        // 长按子版开关注设置；主板上则有一个常驻图标按钮。
        onLongPress: onSubscription,
        borderRadius: BorderRadius.circular(11),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(9, 8, 9, 8),
          // 图标固定在最左一列，所有格子的文字起点一致；
          // 文字跟在图标后面，放不下就折行。图标与文字整体居中，
          // 折成两行时图标落在文字块的垂直中线上。
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // 底色和主板图标一致：白色半透明方块。
              // 主板压在 saturated 板色上，子版卡压在板色混白的浅卡上，
              // 同一档白色能同时成立；深色主题下卡片混的是深色，白底
              // 也会自然变亮，不需要另配一套。
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.18),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(TagIcons.of(tag), size: 17, color: dotColor),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  tag.name,
                  // 折行而不是省略号：板块名是唯一用来辨认的信息，
                  // 截成「InkCanvasForClass C…」反而认不出。
                  softWrap: true,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    color: titleColor,
                  ),
                ),
              ),
              // 忽略 / 隐藏会改变「全部讨论」里出现的内容，给个小角标；
              // 关注类状态不额外打扰界面。
              if (tag.subscription == 'hide' ||
                  tag.subscription == 'ignore') ...[
                const SizedBox(width: 4),
                Icon(
                  tag.subscription == 'hide'
                      ? Icons.visibility_off_rounded
                      : Icons.notifications_off_rounded,
                  size: 13,
                  color: titleColor.withOpacity(0.5),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
