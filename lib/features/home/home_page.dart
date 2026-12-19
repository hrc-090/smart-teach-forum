import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/draft_store.dart';
import '../../core/services/app_state.dart';
import '../../core/test_fixtures.dart';
import '../../widgets/checkin_banner.dart';
import '../../widgets/discussion_list.dart';
import '../../widgets/draft_morph_fab.dart';
import '../../widgets/user_avatar.dart';
import '../auth/web_login_page.dart';
import '../checkin/checkin_sheet.dart';
import '../compose/compose_discussion_page.dart';
import '../discussion/super_sticky_page.dart';
import '../profile/user_page.dart';
import '../search/search_page.dart';

/// 首页：最新 / 最热 / 最近回复 讨论流。
class HomePage extends StatefulWidget {
  const HomePage({Key? key}) : super(key: key);

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  /// 是否有未发布的发帖草稿。有就在「发帖」上方浮一条草稿条。
  bool _hasComposeDraft = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _refreshDraft();
  }

  Future<void> _refreshDraft() async {
    final has = await DraftStore.hasComposeDraft();
    if (!mounted || has == _hasComposeDraft) return;
    setState(() => _hasComposeDraft = has);
  }

  /// 打开发帖页；回来时刷新草稿条（可能发出去了，也可能刚存下草稿）。
  Future<void> _openCompose() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ComposeDiscussionPage()),
    );
    if (!mounted) return;
    await _refreshDraft();
  }

  /// 长按草稿条：确认后删除。
  Future<void> _confirmDeleteDraft() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除草稿？'),
        content: const Text('删掉后这次发帖的内容就找不回来了。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除',
                style: TextStyle(color: Color(0xFFE53935))),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await DraftStore.clearComposeDraft();
    if (!mounted) return;
    setState(() => _hasComposeDraft = false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 草稿可能在别的页面被写或清（发帖页存盘、抽屉里清空），
    // 每次回到首页都重新核一次。
    _refreshDraft();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsState>();
    // 签到横幅挂在每个 Tab 列表的顶部，而不是塞进 NestedScrollView 的头部：
    // 头部里的固定标题栏滚动量为 0，紧跟其后的 sliver 会被布局到 0 位置，
    // 横幅就压到标题栏上了（v1.8.1 的位置异常）。放进列表后它既能跟着内容
    // 上滑，也只会被标题栏盖住。
    final banner = settings.showCheckinBanner && !settings.testHome
        ? const CheckinBanner()
        : null;
    return Scaffold(
      // 标题栏与三个 Tab 固定在顶部：往下翻时只有列表（含顶部横幅）向上
      // 滚走，不再是整段头部折叠。NestedScrollView 让三个 Tab 共用同一段
      // 固定头部，切换 Tab 时位置不会跳。
      body: NestedScrollView(
        headerSliverBuilder: (context, innerScrolled) => [
          SliverOverlapAbsorber(
            handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            sliver: SliverAppBar(
              pinned: true,
              // 顶部栏照社区 App 样式：左头像 + 中间圆角搜索框 + 右侧图标，
              // 三个 Tab 放在搜索框正下方。
              leadingWidth: 64,
              leading: const _TopAvatar(),
              titleSpacing: 0,
              title: const _SearchField(),
              actions: [
                IconButton(
                  icon: const Icon(Icons.push_pin_outlined),
                  tooltip: '超级置顶',
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const SuperStickyPage()),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.event_available_outlined),
                  tooltip: '签到',
                  onPressed: () => showCheckinSheet(context),
                ),
              ],
              bottom: PreferredSize(
                // 搜索框和 TabBar 之间不留额外间距，TabBar 直接贴住搜索框。
                preferredSize: const Size.fromHeight(kTextTabBarHeight),
                child: TabBar(
                  controller: _tabController,
                  tabs: const [
                    Tab(text: '最新'),
                    Tab(text: '最热'),
                    Tab(text: '最近回复'),
                  ],
                ),
              ),
            ),
          ),
        ],
        body: TabBarView(
          controller: _tabController,
          children: [
            _tab((handle) => DiscussionList(
                  sort: '-createdAt',
                  showTags: settings.showDiscussionTags,
                  overlapHandle: handle,
                  header: banner,
                  testData: settings.testHome,
                )),
            _tab((handle) => DiscussionList(
                  sort: '-commentCount',
                  showTags: settings.showDiscussionTags,
                  overlapHandle: handle,
                  header: banner,
                  testData: settings.testHome,
                )),
            _tab((handle) => DiscussionList(
                  sort: '-lastPostedAt',
                  showTags: settings.showDiscussionTags,
                  overlapHandle: handle,
                  header: banner,
                  testData: settings.testHome,
                )),
          ],
        ),
      ),
      // 发帖和草稿是同一个入口的两种状态，交给 DraftMorphFab 在
      // 一个容器里形变，不要三元硬换（会直接跳变）。
      floatingActionButton: DraftMorphFab(
        hasDraft: _hasComposeDraft,
        draftIcon: Icons.edit_note,
        draftLabel: '发帖草稿',
        normalIcon: Icons.edit,
        normalLabel: '发帖',
        isExtended: false,
        onTap: _openCompose,
        onLongPressDraft: _confirmDeleteDraft,
      ),
    );
  }

  /// TabBarView 的每个子页都要拿到折叠头部的重叠量，否则列表首条会被
  /// 固定的标题栏盖住。
  Widget _tab(Widget Function(SliverOverlapAbsorberHandle) build) {
    return Builder(
      builder: (context) => build(
        NestedScrollView.sliverOverlapAbsorberHandleFor(context),
      ),
    );
  }
}

/// 顶部左侧的头像：登录后点头像进「我的」页，未登录进登录页。
class _TopAvatar extends StatelessWidget {
  const _TopAvatar();

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();
    final testProfile = context.watch<SettingsState>().testUserProfile;
    final scheme = Theme.of(context).colorScheme;
    final loggedIn = auth.isLoggedIn;
    final user = loggedIn
        ? ForumUser.fromJson(<String, dynamic>{
            'id': auth.userId ?? '',
            'attributes': <String, dynamic>{
              'username': auth.username ?? '',
              'displayName': auth.displayName ?? '',
              'avatarUrl': auth.avatarUrl,
            },
          })
        : null;

    return Center(
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () {
          if (testProfile) {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => UserPage(
                  user: TestFixtures.user,
                  testData: true,
                ),
              ),
            );
            return;
          }
          if (!loggedIn) {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const WebLoginPage()),
            );
            return;
          }
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => UserPage(user: user!)),
          );
        },
        child: user != null
            ? UserAvatar(user: user, radius: 17)
            : Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: scheme.primary.withOpacity(0.12),
                  shape: BoxShape.circle,
                ),
                child:
                    Icon(Icons.person_outline, size: 20, color: scheme.primary),
              ),
      ),
    );
  }
}

/// 顶部中间的圆角搜索框：点按进入搜索页。
class _SearchField extends StatelessWidget {
  const _SearchField();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const SearchPage()),
      ),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: scheme.onSurface.withOpacity(0.06),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: [
            Icon(Icons.search, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Text(
              '搜索',
              style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
