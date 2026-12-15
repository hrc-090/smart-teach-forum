import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../widgets/tag_mention_chip.dart';
import '../../widgets/tag_chip.dart';
import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../core/tag_icons.dart';
import '../../core/tag_subscription.dart';
import '../../core/utils.dart';
import 'tag_discussions_page.dart';
import 'tag_subscription_sheet.dart';

/// 板块浏览：按父标签分组，一个主板一张白卡，子版用胶囊平铺。
/// 关注设置作为新增入口放在卡片头部，其余外观与原版一致。
class TagsPage extends StatefulWidget {
  const TagsPage({Key? key}) : super(key: key);

  @override
  State<TagsPage> createState() => _TagsPageState();
}

class _TagsPageState extends State<TagsPage> {
  List<Tag>? _tags;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 拉取板块列表。已有数据时保留旧内容，避免刷新把滚动位置顶回顶部。
  Future<void> _load() async {
    try {
      final tags = await ForumService.instance.getTags();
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
      MaterialPageRoute(builder: (_) => TagDiscussionsPage(tag: tag)),
    );
  }

  /// 打开某个板块的关注设置；选「隐藏」后该板块会进入我的屏蔽列表。
  Future<void> _openSubscription(Tag tag) async {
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
    final scheme = Theme.of(context).colorScheme;
    // 回到原版外观：白卡 + 板块色圆点 + 名称 + 子版胶囊，一个主板一张卡。
    // 之前改成大面积彩色块内嵌双列子版卡，整页色块很重、和原版的
    // 轻量列表差别很大。关注设置按钮作为新功能保留在卡片头部。
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => onTapTag(parent),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: parent.color != null
                          ? Color(Tag.parseColor(parent.color) ?? 0xFF26A03D)
                          : scheme.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      parent.name,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                  // 关注设置入口：图标直接反映当前状态，点开是五档选择。
                  _SubscriptionButton(
                    subscription: TagSubscription.fromApi(parent.subscription),
                    onPressed: () => onSubscription(parent),
                  ),
                  Icon(Icons.chevron_right,
                      size: 18, color: scheme.onSurfaceVariant),
                ],
              ),
            ),
            if (children.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in children)
                    TagChip(tag: c, onTap: () => onTapTag(c)),
                ],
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
    // 卡片已回到原版白底，原来那套「白色图标 + 白色半透明底」是给
    // 彩色色块当背景时用的，放在白卡上等于白字白底、整个消失。
    // 这里改成跟随主题：激活用主色，未激活用次级前景色。
    final scheme = Theme.of(context).colorScheme;
    final fg = active ? scheme.primary : scheme.onSurfaceVariant;
    return Tooltip(
      message: active ? '关注设置：${subscription.label}' : '关注设置',
      child: InkResponse(
        onTap: onPressed,
        radius: 20,
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: active
                ? scheme.primary.withOpacity(0.12)
                : scheme.onSurface.withOpacity(0.06),
            shape: BoxShape.circle,
          ),
          child: Icon(
            active ? subscription.icon : Icons.notifications_none_rounded,
            size: 17,
            color: fg,
          ),
        ),
      ),
    );
  }
}
