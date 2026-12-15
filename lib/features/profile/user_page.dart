import 'dart:ui' show ImageFilter;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/config.dart';
import '../../core/follow_level.dart';
import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../core/user_group_cache.dart';
import '../../core/utils.dart';
import '../../widgets/discussion_list.dart';
import '../../widgets/post_list.dart';
import '../../widgets/user_avatar.dart';
import '../../widgets/user_group_badge.dart';
import 'ignored_users_page.dart';

/// 用户主页：背景图 + 信息 + 分类标签（回复/主题/徽章/投票/被提及 + Feed）。
/// 个人主页标签栏高度（375dp 基准）。
const double _kTabBarHeight = 48;

class UserPage extends StatefulWidget {
  const UserPage({Key? key, required this.user, this.initialTab = 0})
      : super(key: key);

  final ForumUser user;

  /// 初始选中的标签：0 回复 / 1 主题 / 2 徽章 / 3 投票 / 4 被提及。
  final int initialTab;

  @override
  State<UserPage> createState() => _UserPageState();
}

class _UserPageState extends State<UserPage>
    with SingleTickerProviderStateMixin {
  late ForumUser _user;
  late TabController _tab;

  /// 关注级别的本地覆盖：点完立即变，不必整页重拉。
  FollowLevel? _followOverride;
  bool _followBusy = false;

  @override
  void initState() {
    super.initState();
    _user = widget.user;
    _tab = TabController(
      length: 5,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 4),
    );
    _loadFullUser();
  }

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  /// 列表页带入的用户对象通常只有昵称/头像，这里补拉完整统计字段。
  Future<void> _loadFullUser() async {
    if (widget.user.id.isEmpty) return;
    final full = await ForumService.instance.getUser(widget.user.id);
    if (full == null) return;
    // 把组信息写进全局缓存，帖子列表里的头像框才能和主页一致。
    UserGroupCache.instance.remember(full);
    if (mounted) setState(() => _user = full);
  }

  String get _rssFeed => '${AppConfig.baseUrl}/rss/u/${_user.username}/posts';
  String get _atomFeed => '${AppConfig.baseUrl}/atom/u/${_user.username}/posts';

  void _showFeedSheet() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text('Feed 订阅链接',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.rss_feed),
              title: const Text('RSS'),
              subtitle:
                  Text(_rssFeed, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                icon: const Icon(Icons.copy),
                onPressed: () => _copy(ctx, _rssFeed),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.rss_feed),
              title: const Text('Atom'),
              subtitle:
                  Text(_atomFeed, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                icon: const Icon(Icons.copy),
                onPressed: () => _copy(ctx, _atomFeed),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _copy(BuildContext ctx, String text) {
    Clipboard.setData(ClipboardData(text: text));
    Navigator.pop(ctx);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('链接已复制'), duration: Duration(seconds: 1)),
    );
  }

  FollowLevel get _followLevel => _followOverride ?? _user.followLevel;

  /// 去重后的身份组。
  ///
  /// 站点会把同一身份同时挂在多个组上（例如「站长」既是一个组，又由 staff
  /// badge 再标一次），直接遍历会出现两个一模一样的「站长」胶囊。这里按组
  /// 名去重，徽章区与名字区共用同一份结果。
  List<UserGroup> get _identityGroups {
    final seen = <String>{};
    final out = <UserGroup>[];
    for (final g in _user.groups) {
      if (g.name.isEmpty || !seen.add(g.name)) continue;
      out.add(g);
    }
    return out;
  }

  /// staff badge 只有在该身份还没有对应组时才单独补一枚，避免重复。
  bool get _showStaffBadge =>
      _user.staffBadge && !_identityGroups.any((g) => g.name.contains('站长'));

  /// 弹出关注级别选择（与网页端 ianm/follow-users 三档一致）。
  Future<void> _pickFollowLevel() async {
    final auth = context.read<AuthState>();
    if (!auth.isLoggedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('登录后才能关注')),
      );
      return;
    }
    if (_followBusy) return;
    final current = _followLevel;
    final picked = await showModalBottomSheet<FollowLevel>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                // 顶部留白拉大，标题「关注 xxx」不再顶死面板上边缘，
                // 与下方选项的留白对称，给标题呼吸空间。
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Text(
                  '关注 ${_user.displayName}',
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              for (final level in FollowLevel.values)
                ListTile(
                  leading: Icon(
                    level.icon,
                    color: level == current ? scheme.primary : null,
                  ),
                  title: Text(
                    level.label,
                    style: TextStyle(
                      fontWeight:
                          level == current ? FontWeight.w700 : FontWeight.w400,
                    ),
                  ),
                  subtitle: Text(level.description),
                  trailing: level == current
                      ? Icon(Icons.check_rounded, color: scheme.primary)
                      : null,
                  onTap: () => Navigator.pop(ctx, level),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (picked == null || picked == current) return;
    await _setFollow(picked);
  }

  Future<void> _setFollow(FollowLevel level) async {
    setState(() => _followBusy = true);
    try {
      await ForumService.instance.setFollowUser(_user.id, level);
      if (!mounted) return;
      setState(() {
        _followOverride = level;
        _followBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _followBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('操作失败：$e')),
      );
    }
  }

  Future<void> _toggleIgnore(ForumUser u, bool currentlyIgnored) async {
    final auth = context.read<AuthState>();
    if (u.id.isEmpty) return;

    if (!currentlyIgnored) {
      final name =
          u.displayName.isNotEmpty ? u.displayName : (u.username.isNotEmpty ? u.username : '该用户');
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('屏蔽此用户？'),
          content: Text('屏蔽后将不再看到「$name」发布的帖子和回复。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('屏蔽')),
          ],
        ),
      );
      if (ok != true) return;
    }

    try {
      await auth.setUserIgnored(u.id, !currentlyIgnored);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(currentlyIgnored ? '已取消屏蔽' : '已屏蔽')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('操作失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final u = _user;
    final auth = context.watch<AuthState>();
    final username = u.username.isNotEmpty ? u.username : u.slug;
    final title = u.displayName.isNotEmpty
        ? u.displayName
        : (username.isEmpty ? '用户' : username);
    final scheme = Theme.of(context).colorScheme;
    // 顶栏文字/图标：收起后顶栏是中性表面色，用中性对比色最稳。
    final onHeader = Theme.of(context).brightness == Brightness.dark
        ? Colors.white
        : const Color(0xFF1A1C1A);
    final ignored = auth.isIgnored(u.id);
    final isSelf = auth.isLoggedIn &&
        auth.userId != null &&
        auth.userId!.isNotEmpty &&
        auth.userId == u.id;

    return Scaffold(
      body: NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) {
          return [
            SliverOverlapAbsorber(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              sliver: SliverAppBar(
                pinned: true,
                expandedHeight: 440,
                elevation: innerBoxIsScrolled ? 4 : 0,
                // 折叠与展开都用主题色，保持视觉一致（沿用改动前的表现）。
                backgroundColor: scheme.primary,
                foregroundColor: onHeader,
                title: AnimatedOpacity(
                  opacity: innerBoxIsScrolled ? 1 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: onHeader),
                  ),
                ),
                actions: [
                  if (isSelf)
                    IconButton(
                      icon: const Icon(Icons.block),
                      tooltip: '屏蔽列表',
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) => const IgnoredUsersPage()),
                      ),
                    ),
                  if (u.canBeIgnored)
                    IconButton(
                      icon: Icon(
                        ignored ? Icons.person_add_alt_1 : Icons.block,
                        color: onHeader,
                      ),
                      tooltip: ignored ? '取消屏蔽' : '屏蔽此用户',
                      onPressed: () => _toggleIgnore(u, ignored),
                    ),
                  IconButton(
                    icon: const Icon(Icons.rss_feed),
                    tooltip: 'Feed 订阅链接',
                    onPressed: _showFeedSheet,
                  ),
                ],
                flexibleSpace: FlexibleSpaceBar(
                  collapseMode: CollapseMode.parallax,
                  background: _HeaderBlur(
                    child: _buildHeaderBackground(u),
                  ),
                ),
                bottom: PreferredSize(
                  preferredSize: const Size.fromHeight(_kTabBarHeight),
                  child: SizedBox(
                    height: _kTabBarHeight,
                    child: TabBar(
                      controller: _tab,
                      // 五等分铺满整行：可滚动时每格宽度由文字长度决定，
                      // 「回复」两个字会比「被提及」窄，一排看过去大小不齐、
                      // 还靠左堆叠。关掉之后 Flutter 把可用宽度均分，
                      // 五个 Tab 各占 20%、文字在各自格内居中。
                      isScrollable: false,
                      // 横向内距为 0：等宽模式下每格本来就居中，再加横向
                      // 内距会挤压每格可用宽度，五等分就不再均匀。
                      labelPadding: EdgeInsets.zero,
                      // 背景透明，直接透出页面的 surface 底色。
                      // 这里是 SliverAppBar 的 bottom，底色由 flexibleSpace
                      // 的 _buildHeaderBackground（ColoredBox(surface)）铺好，
                      // 标签栏自己再上色就会出现色块边界和断层。
                      // 不写死颜色：切封面、切主题、切深浅色都跟着页面走。
                      // 高度固定 48，留出上下各一段空白让文字垂直居中。
                      // 不设分割线和阴影：3.0.5 的 TabBar 本身不画分割线，
                      // 只要不额外包 Container 就不会有底色。
                      labelStyle: const TextStyle(
                        fontSize: 15,
                        height: 22 / 15,
                        fontWeight: FontWeight.w600,
                      ),
                      unselectedLabelStyle: const TextStyle(
                        fontSize: 15,
                        height: 22 / 15,
                        fontWeight: FontWeight.w500,
                      ),
                      // 选中：onSurface（主文字色）；未选中：onSurfaceVariant
                      // （次文字色）。两者都取自主题，深浅色和动态取色下
                      // 对比度由主题保证，不会因背景变化而看不清。
                      labelColor: scheme.onSurface,
                      unselectedLabelColor: scheme.onSurfaceVariant,
                      // 下划线：2dp、圆角 1dp、颜色走主色。
                      // 绘制搬到了每个标签内部（见 _ProfileTabLabel）。
                      // TabBar 自带的 label 指示器宽度取
                      // tabKeys[i].currentContext!.size!.width，而这个
                      // context 挂在包住整个 Tab 的 KeyedSubtree 上，量到的
                      // 是 Tab 的宽度而非文字宽度，等宽模式下和文字对不齐，
                      // 调 indicatorPadding / labelPadding 只能凑近似值。
                      // 这里换成不画东西的指示器，由标签内部用
                      // IntrinsicWidth 量出文字宽度后自己画线。
                      indicator: const _NoIndicator(),
                      // 去掉 Material 默认的水波纹、胶囊底色和点击高亮。
                      splashFactory: NoSplash.splashFactory,
                      overlayColor: WidgetStateProperty.all(
                        Colors.transparent,
                      ),
                      enableFeedback: false,
                      // 每个 Tab 显式占满 48：Tab 自身默认 46，
                      // 不指定的话文字会被按 46 的盒子居中，和外层 48
                      // 的高度的下划线位置错开，看着文字偏上。
                      tabs: [
                        for (var i = 0; i < _kProfileTabs.length; i++)
                          Tab(
                            height: _kTabBarHeight,
                            child: _ProfileTabLabel(
                              label: _kProfileTabs[i],
                              index: i,
                              controller: _tab,
                              color: scheme.primary,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ];
        },
        body: TabBarView(
          controller: _tab,
          children: [
            Builder(
              builder: (context) => PostList(
                author: username,
                commentsOnly: true,
                overlapHandle:
                    NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              ),
            ),
            Builder(
              builder: (context) => DiscussionList(
                author: username,
                sort: '-createdAt',
                overlapHandle:
                    NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              ),
            ),
            Builder(
              builder: (context) => _BadgesTab(
                userId: u.id,
                overlapHandle:
                    NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              ),
            ),
            Builder(
              builder: (context) => PostList(
                votedUserId: u.id,
                overlapHandle:
                    NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              ),
            ),
            Builder(
              builder: (context) => PostList(
                mentionedUserId: u.id,
                overlapHandle:
                    NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 可折叠的头部背景：封面 + 简介信息（上滑时整体收起，给栏目让出空间）。
  Widget _buildHeaderBackground(ForumUser u) {
    final scheme = Theme.of(context).colorScheme;
    final auth = context.watch<AuthState>();
    final isSelf = auth.isLoggedIn &&
        auth.userId != null &&
        auth.userId!.isNotEmpty &&
        auth.userId == u.id;
    final cover = resolveAssetUrl(u.cover);

    return ColoredBox(
      color: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                cover.isNotEmpty
                    ? CachedNetworkImage(
                        imageUrl: cover,
                        fit: BoxFit.cover,
                        placeholder: (_, __) => _coverPlaceholder(scheme),
                        errorWidget: (_, __, ___) => _coverPlaceholder(scheme),
                      )
                    : _coverPlaceholder(scheme),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withOpacity(0.40),
                        Colors.transparent,
                        Colors.black.withOpacity(0.50),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    UserAvatar(user: u, radius: 26, showGroupRing: true),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            u.displayName.isNotEmpty
                                ? u.displayName
                                : (u.username.isNotEmpty ? u.username : '用户'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 19, fontWeight: FontWeight.bold),
                          ),
                          if (u.username.isNotEmpty &&
                              u.username != u.displayName) ...[
                            const SizedBox(height: 2),
                            Text('@${u.username}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 13, color: Colors.grey)),
                          ],
                          if (_identityGroups.isNotEmpty ||
                              _showStaffBadge) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final g in _identityGroups.take(3))
                                  UserGroupChip(group: g),
                                if (_showStaffBadge) const StaffBadgeChip(),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (!isSelf && u.canBeFollowed) ...[
                      const SizedBox(width: 8),
                      _followButton(),
                    ],
                  ],
                ),
                if (u.statusText != null && u.statusText!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (u.statusEmoji != null &&
                          u.statusEmoji!.isNotEmpty) ...[
                        Text(u.statusEmoji!),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          u.statusText!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13, color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ],
                if (u.bio != null && u.bio!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(u.bio!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, height: 1.4)),
                ],
                const SizedBox(height: 6),
                Row(
                  children: [
                    _stat(u.discussionCount, '主题'),
                    _stat(u.commentCount, '回复'),
                    _stat(u.points ?? 0, '积分'),
                    _stat(u.money, '金钱'),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _meta('关注 ${u.followingCount}'),
                    const SizedBox(width: 16),
                    _meta('粉丝 ${u.followerCount}'),
                    const SizedBox(width: 16),
                    if (u.joinTime != null)
                      Expanded(
                          child: _meta('加入于 ${formatDateTime(u.joinTime)}')),
                  ],
                ),
              ],
            ),
          ),
          // 为底部 TabBar 预留高度，避免简介信息与标签栏重叠。
          const SizedBox(height: _kTabBarHeight),
        ],
      ),
    );
  }

  Widget _followButton() {
    final scheme = Theme.of(context).colorScheme;
    final level = _followLevel;
    final active = level != FollowLevel.unfollow;
    final label = level == FollowLevel.follow
        ? '已关注'
        : level == FollowLevel.lurk
            ? '默默关注'
            : '关注';
    // 关注按钮只留文字，和网页端一致；忙时依然显示小转圈。
    final child = _followBusy
        ? SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              // 已关注是描边按钮（透明底），用 onSurfaceVariant；
              // 未关注是主色实心按钮，得用 onPrimary 才看得见。
              color: active ? scheme.onSurfaceVariant : scheme.onPrimary,
            ),
          )
        : Text(
            label,
            style: const TextStyle(
                fontSize: 12.5, fontWeight: FontWeight.w600),
          );

    // 点按钮不是直接切换，而是弹出和网页端一致的三档选择。
    return SizedBox(
      height: 30,
      child: active
          ? TextButton(
              onPressed: _followBusy ? null : _pickFollowLevel,
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSurfaceVariant,
                // 已关注态不用描边：细边框在卡片上会显脏，也和整体
                // 「无描边」的卡片风格不一致，改用淡底色区分状态。
                backgroundColor: scheme.onSurface.withOpacity(0.06),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: child,
            )
          : ElevatedButton(
              onPressed: _followBusy ? null : _pickFollowLevel,
              style: ElevatedButton.styleFrom(
                // 底色是主色，文字必须用 onPrimary。之前两者都写
                // scheme.primary，文字和底色完全一样，按钮看起来是
                // 一片没有字的纯色块。
                foregroundColor: scheme.onPrimary,
                backgroundColor: scheme.primary,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: child,
            ),
    );
  }

  Widget _coverPlaceholder(ColorScheme scheme) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [scheme.primary, scheme.secondary],
        ),
      ),
    );
  }

  Widget _stat(int value, String label) {
    return Expanded(
      child: Column(
        children: [
          Text('$value',
              style:
                  const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
        ],
      ),
    );
  }

  Widget _meta(String text) {
    return Text(text, style: const TextStyle(fontSize: 12, color: Colors.grey));
  }
}

/// 徽章标签页。
class _BadgesTab extends StatefulWidget {
  const _BadgesTab({required this.userId, this.overlapHandle});

  final String userId;
  final SliverOverlapAbsorberHandle? overlapHandle;

  @override
  State<_BadgesTab> createState() => _BadgesTabState();
}

class _BadgesTabState extends State<_BadgesTab>
    with AutomaticKeepAliveClientMixin {
  List<UserBadge> _badges = const [];
  bool _loading = true;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final list = await ForumService.instance.getUserBadges(widget.userId);
    if (!mounted) return;
    setState(() {
      _badges = list;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_badges.isEmpty) {
      final handle = widget.overlapHandle;
      const emptyChildren = [
        SizedBox(height: 120),
        Icon(Icons.military_tech_outlined, size: 56, color: Colors.grey),
        SizedBox(height: 12),
        Center(child: Text('暂无徽章')),
      ];
      return RefreshIndicator(
        onRefresh: _load,
        child: handle == null
            ? ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: emptyChildren,
              )
            : CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverOverlapInjector(handle: handle),
                  SliverToBoxAdapter(
                    child: Column(children: emptyChildren),
                  ),
                ],
              ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: _badgesList(),
    );
  }

  Widget _badgesList() {
    final handle = widget.overlapHandle;
    if (handle == null) {
      return ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 12),
        itemCount: _badges.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (context, i) => _BadgeTile(badge: _badges[i]),
      );
    }
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverOverlapInjector(handle: handle),
        SliverPadding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _BadgeTile(badge: _badges[i]),
              ),
              childCount: _badges.length,
            ),
          ),
        ),
      ],
    );
  }
}

class _BadgeTile extends StatelessWidget {
  const _BadgeTile({required this.badge});

  final UserBadge badge;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bgColor = Tag.parseColor(badge.backgroundColor);
    final iconColor = Tag.parseColor(badge.iconColor);
    final labelColor = Tag.parseColor(badge.labelColor);
    final img = badge.image;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: bgColor != null
              ? Color(bgColor).withOpacity(0.12)
              : scheme.primary.withOpacity(0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: bgColor != null
                ? Color(bgColor).withOpacity(0.5)
                : Colors.black12,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: bgColor != null
                    ? Color(bgColor).withOpacity(0.2)
                    : scheme.primary.withOpacity(0.15),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: img != null && img.isNotEmpty
                  ? ClipOval(
                      child: CachedNetworkImage(
                        imageUrl: resolveAssetUrl(img),
                        width: 44,
                        height: 44,
                        fit: BoxFit.cover,
                      ),
                    )
                  : Icon(
                      Icons.military_tech,
                      color:
                          iconColor != null ? Color(iconColor) : scheme.primary,
                      size: 24,
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    badge.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: labelColor != null ? Color(labelColor) : null,
                    ),
                  ),
                  if (badge.description.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      badge.description,
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 跟随折叠进度的模糊层：叠在封面之上，只模糊头部自身。
///
/// 折叠进度来自 [FlexibleSpaceBarSettings]：它由 FlexibleSpaceBar 每帧下发，
/// 带 `currentExtent`（当前头部高度）、`minExtent`（收起后高度）、
/// `maxExtent`（展开时高度）。进度 = 已收起高度 / 可收起高度，是连续值，
/// 所以模糊强度也跟着连续变化，而不是到某个阈值才突然出现。
class _HeaderBlur extends StatelessWidget {
  const _HeaderBlur({required this.child});

  final Widget child;

  /// 完全收起时的最大模糊半径（逻辑像素）。
  ///
  /// 原来取 18，滑动时每帧都要重算高斯核，低端机明显掉帧；
  /// 降到 10 观感差别不大，开销却降一个量级。
  static const double _maxSigma = 10;

  @override
  Widget build(BuildContext context) {
    final settings =
        context.dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();

    // 不在 FlexibleSpaceBar 里时没有折叠进度，直接原样返回。
    if (settings == null) return child;

    final range = settings.maxExtent - settings.minExtent;
    if (range <= 0) return child;

    final collapsed = ((settings.maxExtent - settings.currentExtent) / range)
        .clamp(0.0, 1.0);

    // 展开状态完全不糊，避免影响封面观感与首屏性能。
    if (collapsed <= 0.001) return child;

    final sigma = _maxSigma * collapsed;

    // 用 ImageFiltered 而不是 BackdropFilter：
    //
    // BackdropFilter 要先把「父级已绘制内容」抓成一张巨大的离屏纹理，
    // 再逐帧重算高斯模糊——头图高度有 440，列表在下面滚动时几乎每帧都在
    // 重新截屏，这就是卡顿的来源。ImageFiltered 只对 child 自身做一次
    // 图层处理，范围固定在头图内，开销小得多。
    //
    // 封面本就是一张静态图，糊它和糊底层内容在观感上没有差别。
    return ClipRect(
      child: ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: child,
      ),
    );
  }
}

/// 不绘制任何东西的指示器。
///
/// 只是把 TabBar 自带的指示器顶掉 —— 下划线改由标签内部自己画，
/// 见 [_ProfileTabLabel]。留 null 会退回主题默认的指示器。
class _NoIndicator extends Decoration {
  const _NoIndicator();

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _NoIndicatorPainter();
}

class _NoIndicatorPainter extends BoxPainter {
  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {}
}

/// 个人主页五个标签的文案，顺序与 TabController 一致。
const List<String> _kProfileTabs = <String>[
  '回复',
  '主题',
  '徽章',
  '投票',
  '被提及',
];

/// 单个标签：文字 + 选中时位于文字正下方的圆角下划线。
///
/// 为什么不用 TabBar 自带的指示器：`TabBarIndicatorSize.label` 的宽度取
/// `tabKeys[i].currentContext!.size!.width`，而这个 context 挂在包住整个
/// [Tab] 的 KeyedSubtree 上。等宽（isScrollable: false）模式下 Tab 拿到的是
/// 固定宽度约束，量出来的宽度并不等于文字宽度，线就会偏长、偏窄或偏左，
/// 调 indicatorPadding / labelPadding 都只能凑近似值。
///
/// 这里改成自己量：外层 [IntrinsicWidth] 收出文字的真实宽度，Column 居中，
/// 线宽严格等于文字宽度，三字的「被提及」自动比两字的宽。
class _ProfileTabLabel extends StatelessWidget {
  const _ProfileTabLabel({
    required this.label,
    required this.index,
    required this.controller,
    required this.color,
  });

  final String label;
  final int index;
  final TabController controller;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        // controller.animation 的值是标签索引的浮点位置：停在第 i 个时
        // 恰好等于 i。1 - |value - i| 就是本标签的选中程度，切换过程中
        // 连续的从 0 涨到 1，来回点都有过渡。
        final value =
            controller.animation?.value ?? controller.index.toDouble();
        final t = (1 - (value - index).abs()).clamp(0.0, 1.0);
        return SizedBox.expand(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            mainAxisSize: MainAxisSize.max,
            children: [
              Center(
                child: IntrinsicWidth(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 文字样式由 TabBar 通过 DefaultTextStyle 注入，
                      // 选中与未选中的颜色、字重都在那里插值。这里指定
                      // 样式反而会和选中态脱节，所以只给对齐方式。
                      Text(
                        label,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        softWrap: false,
                      ),
                      const SizedBox(height: 6),
                      // 宽度来源于外层 IntrinsicWidth，严格等于文字宽度，
                      // 两字标签就是两字宽，三字的「被提及」自动更宽。
                      AnimatedOpacity(
                        opacity: t,
                        duration: const Duration(milliseconds: 150),
                        child: Container(
                          height: 2,
                          decoration: BoxDecoration(
                            color: color,
                            borderRadius: BorderRadius.circular(1),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
            ],
          ),
        );
      },
    );
  }
}