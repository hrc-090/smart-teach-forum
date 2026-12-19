import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config.dart';
import '../../core/draft_store.dart';
import '../../core/design_tokens.dart';
import '../../core/logger.dart';
import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../core/test_fixtures.dart';
import '../../core/utils.dart';
import '../../widgets/draft_morph_fab.dart';
import '../../widgets/html_content.dart';
import '../../widgets/tag_chip.dart';
import '../../widgets/user_avatar.dart';
import '../auth/web_login_page.dart';
import '../compose/reply_page.dart';
import '../profile/user_page.dart';
import '../tags/tag_discussions_page.dart';
import 'edit_history_page.dart';
import 'image_viewer_page.dart';

part 'widgets/detail_badge.dart';
part 'widgets/floor_tile.dart';
part 'widgets/flag_dialog.dart';
part 'widgets/keep_alive.dart';
part 'widgets/quick_jump_sheet.dart';
part 'widgets/warning_banner.dart';

/// 帖子详情页：标题 + 楼层列表。
///
/// 列表用「中心锚点」结构（[CustomScrollView.center]）承载：
///
/// - 内部按**楼层号**（而不是列表下标）定位每一项。向上补更早的回复时，
///   新增内容只是往反向 sliver 的尾部追加，已渲染楼层的下标一个都不动。
/// - 滚动偏移 0 永远对着锚点楼层。反向内容变多只会让 `minScrollExtent`
///   变得更负，`pixels` 本身纹丝不动——所以「加载更早」不需要任何补偿
///   计算，画面天生钉在原处。
///
/// 旧实现用普通 ListView + 前后插入 + 事后补偿，先后试过 maxScrollExtent
/// 差值和实测锚点位移，两者都会在大量插入时失真（前者实测外推值从
/// 10624 跳到 391201，后者算出 NaN）。换成这个结构后，补偿逻辑整段消失。
class DiscussionPage extends StatefulWidget {
  const DiscussionPage({
    Key? key,
    required this.discussionId,
    this.initialTitle = '',
    this.initialPostNumber,
    this.testData = false,
  }) : super(key: key);

  final String discussionId;
  final String initialTitle;

  /// 进入后自动定位到的楼层号（如来自通知、引用跳转）。
  final int? initialPostNumber;

  /// 功能测试模式：展示内置示例主题与楼层，不请求接口。
  final bool testData;

  @override
  State<DiscussionPage> createState() => _DiscussionPageState();
}

class _DiscussionPageState extends State<DiscussionPage> {
  /// 已加载的楼层，键是楼层号。用楼层号而不是下标，是整套滚动稳定性的
  /// 地基：向前补内容时下标会整体平移，楼层号不会。
  final Map<int, Post> _byNumber = {};
  final Map<int, GlobalKey> _keys = {};
  final ScrollController _scroll = ScrollController();

  /// 楼层号升序缓存，`_byNumber` 变化时置空。
  List<int>? _order;

  /// 中心锚点楼层号：偏移 0 时贴着视口顶部的那一层。
  int _anchor = 0;

  /// 中心 sliver 的键。`CustomScrollView.center` 必须拿到某个 sliver 的 Key。
  static const Key _centerKey = ValueKey('stream-center');

  int _minNumber = 0;
  int _maxNumber = 0;

  Discussion? _discussion;
  String _title = '';
  bool _loading = true;
  bool _loadingMore = false;

  /// 本讨论下是否有未发送的回复草稿。有就在「回复」按钮上方浮一条草稿条。
  bool _hasReplyDraft = false;
  bool _loadingEarlier = false;
  bool _hasMoreAfter = true;
  bool _hasMoreBefore = false;
  String? _error;
  int? _highlightFloor;

  /// 当前视口顶部所在的楼层，供快速跳转面板显示进度。
  int _currentFloor = 0;

  /// 正文大标题滚出视口后，顶栏才浮现标题。
  bool _showAppBarTitle = false;

  List<Reaction> _reactions = const [];
  final Set<String> _pendingVote = {};
  final Set<String> _pendingReact = {};
  final Set<String> _pendingDelete = {};

  /// 服务端已确认的阅读楼层（Flarum 的 `lastReadPostNumber`）。
  int _serverReadFloor = 0;

  /// 当前阅读进度楼层。随滚动实时更新，可前进也可后退，
  /// 下次打开直接定位到这一层。
  int _maxReadFloor = 0;

  DateTime? _lastProgressSave;
  DateTime? _lastServerSync;

  /// 游客不能写服务端进度（Flarum 的 `assertRegistered` 会直接 403）。
  bool _canSyncProgress = false;

  String? _subscription;
  bool _savingSubscription = false;
  late final bool _testMode;

  /// 滚动位置计算防抖，对齐网页端 PostStream 的 100ms。
  Timer? _positionDebounce;

  /// 自动补前文的最小间隔，防止一次上滑连触三次把列表顶飞。
  DateTime _earlierCooldownUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// 首屏锚点是否已落位。落位前一律不做自动补前文。
  bool _anchored = false;

  /// 首屏落位是否已经完成。完成前列表以 Offstage 渲染：既参与布局
  /// （能算出目标偏移），又不会先把锚点楼层画在最上方再跳走，
  /// 避免「闪一下最上方，再被拽到末尾」的跳动。
  bool _placed = false;

  /// 上一次的滚动偏移，仅用于诊断日志。
  double _lastPixels = 0;

  /// 用户是否真的滚过这条列表。
  bool _userScrolled = false;

  /// 是否记录并恢复阅读楼层（设置里的开关）。
  bool _rememberReadFloor = true;

  @override
  void initState() {
    super.initState();
    var testMode = widget.testData;
    if (!testMode) {
      try {
        final settings = context.read<SettingsState>();
        testMode = settings.testPostDetail;
        _rememberReadFloor = settings.rememberReadFloor;
      } on ProviderNotFoundException {
        testMode = false;
      }
    } else {
      try {
        _rememberReadFloor = context.read<SettingsState>().rememberReadFloor;
      } on ProviderNotFoundException {
        _rememberReadFloor = true;
      }
    }
    _testMode = testMode;
    _title = widget.initialTitle;
    _scroll.addListener(_onScroll);
    AppLogger.instance.i(
      'discussion_page',
      '页面创建 #$hashCode',
      detail: 'discussion=${widget.discussionId} '
          'initialPost=${widget.initialPostNumber ?? "-"} '
          'testMode=$_testMode',
    );
    if (_testMode) {
      _reactions = TestFixtures.reactions;
      _bootstrap();
      _refreshDraftPreview();
    } else {
      _bootstrap();
      _loadReactions();
      _loadTags();
      _refreshDraftPreview();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _canSyncProgress = context.read<AuthState>().isLoggedIn;
  }

  @override
  void dispose() {
    _positionDebounce?.cancel();
    AppLogger.instance.i(
      'discussion_page',
      '页面销毁 #$hashCode',
      detail: 'maxRead=$_maxReadFloor floor=$_currentFloor '
          'posts=${_byNumber.length}',
    );
    _persistProgress(_maxReadFloor, force: true);
    _syncServerProgress(_maxReadFloor, force: true);
    _scroll.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------
  // 数据
  // ---------------------------------------------------------------------

  String get _progressKey =>
      '${AppConfig.kReadProgressPrefix}${widget.discussionId}';

  int get _totalFloors {
    final d = _discussion;
    if (d != null && d.lastPostNumber > 0) return d.lastPostNumber;
    return _maxNumber;
  }

  List<int> get _sortedNumbers {
    final cached = _order;
    if (cached != null) return cached;
    return _order = _byNumber.keys.toList()..sort();
  }

  Post? _postForFloor(int floor) => _byNumber[floor];

  void _recomputeBounds() {
    if (_byNumber.isEmpty) {
      _minNumber = 0;
      _maxNumber = 0;
      return;
    }
    var lo = 1 << 30;
    var hi = 0;
    for (final n in _byNumber.keys) {
      if (n < lo) lo = n;
      if (n > hi) hi = n;
    }
    _minNumber = lo;
    _maxNumber = hi;
  }

  /// 首次加载。目标楼层取上次记录的楼层（服务端 `lastReadPostNumber` 或本地
  /// `read_progress_*` 中较大者），打开帖子时直接定位到那一层。
  /// 设置里关掉「记录阅读楼层」后不再恢复，从第 1 楼开始。
  Future<void> _bootstrap() async {
    try {
      final prefsFuture = SharedPreferences.getInstance();
      final discussion = _testMode
          ? TestFixtures.discussion
          : await ForumService.instance.getDiscussion(widget.discussionId);
      final prefs = await prefsFuture;
      if (!mounted) return;
      final total = discussion.lastPostNumber;
      final server = discussion.lastReadPostNumber;
      _serverReadFloor = server;
      _subscription = discussion.subscription;
      final local = prefs.getInt(_progressKey) ?? 0;
      // 服务端是权威值；本地值可能更新（刚读完但同步请求失败），取较大者。
      final saved = _rememberReadFloor ? (local > server ? local : server) : 0;
      _maxReadFloor = saved;

      var target = 1;
      final explicit = widget.initialPostNumber ?? 0;
      if (explicit > 0) {
        target = explicit;
      } else if (saved > 0) {
        target = saved;
      }
      if (total > 0 && target > total) target = total;
      if (target < 1) target = 1;

      final posts = _testMode
          ? TestFixtures.posts
          : await ForumService.instance
              .getPostsNear(widget.discussionId, target, limit: 40);
      if (!mounted) return;
      _applySegment(discussion, posts, target);
      _anchored = true;
      if (target > 1) _highlightFloor = target;
      // 必须先结束 loading：占位状态下列表还没挂到 controller 上，
      // 此刻去归零偏移会直接被 `hasClients` 挡掉，落点就失效了。
      if (mounted) setState(() => _loading = false);
      // 落在第 1 楼时页头（标题 / 板块 / 作者）在锚点上方，要把偏移推到
      // 列表最顶端才能看见它；落在中间楼层时锚点贴住视口顶部即可。
      await _resetScrollToAnchor(showHeader: _anchor <= 1);
      if (mounted) setState(() => _placed = true);
      // 等一帧再做首次进度计算，此时楼层已有真实高度。
      _schedulePositionCalc();
      AppLogger.instance.i(
        'discussion_page',
        '首屏落位',
        detail: 'target=$target total=$total 已加载 $_minNumber-$_maxNumber '
            '共 ${_byNumber.length} 层 '
            'hasMoreBefore=$_hasMoreBefore hasMoreAfter=$_hasMoreAfter',
      );
    } catch (e, s) {
      AppLogger.instance.e('discussion_page', '帖子加载失败', error: e, stack: s);
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
        _placed = true;
      });
    }
  }

  /// 用一段楼层重建整条列表，并把锚点设在 [anchor] 上。
  void _applySegment(Discussion discussion, List<Post> raw, int anchor) {
    final visible = raw.where((p) => !p.isHiddenPost).toList()
      ..sort((a, b) => (a.number ?? 0).compareTo(b.number ?? 0));
    final total = discussion.lastPostNumber;
    _discussion = discussion;
    if (discussion.title.isNotEmpty) _title = discussion.title;
    _byNumber.clear();
    _keys.clear();
    _order = null;
    for (final p in visible) {
      final n = p.number;
      if (n != null) _byNumber[n] = p;
    }
    _recomputeBounds();
    _anchor = _byNumber.containsKey(anchor)
        ? anchor
        : (_minNumber > 0 ? _minNumber : 1);
    _hasMoreBefore = _minNumber > 1;
    _hasMoreAfter = total > 0 ? _maxNumber < total : visible.length >= 20;
    _error = null;
    _loadingMore = false;
    _loadingEarlier = false;
    if (mounted) setState(() {});
  }

  /// 重新锚定后的落位。
  ///
  /// 重新锚定（跳转、换段）后旧的偏移指向的是上一段内容，必须清掉，
  /// 否则会落在新段的随机位置。
  ///
  /// [showHeader] 为真时把列表推到最顶端，让页头露出来（落在第 1 楼）。
  ///
  /// 其余情况默认让锚点楼层贴住视口上沿。但如果锚点到列表末尾的内容
  /// （含底部留白）总高度不满一屏，贴顶会让底部留出一条空白；倒数第二、
  /// 第三层同样如此。此时仅把偏移改成负数只能暂时补满底部——中心锚点
  /// 视口的 maxScrollExtent 仍停在 0，用户继续往下滑还是会露出底部留白。
  /// 所以这里把锚点移到当前已加载段的最前一层，让整段变成普通的正向
  /// 列表，再停到它真正的 maxScrollExtent；滚动范围由内容末端决定，
  /// 无法再往下滑出空白。
  Future<void> _resetScrollToAnchor({bool showHeader = false}) async {
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_scroll.hasClients) return;
    var pos = _scroll.position;

    // 计算锚点及之后所有楼层的总高度（正向 sliver 的实际内容高度）。
    // 只有末尾已全部加载且这些楼层都已构建时才能算准；否则按贴顶处理。
    double? forwardExtent;
    if (!showHeader && !_hasMoreAfter) {
      var sum = 0.0;
      var complete = true;
      for (final n in _sortedNumbers) {
        if (n < _anchor) continue;
        final box = _keys[n]?.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) {
          complete = false;
          break;
        }
        sum += box.size.height;
        // 楼层上方的 1px 分隔线也属于正向 sliver（第 1 楼没有）。
        if (n > 1) sum += 1;
      }
      if (complete) {
        sum += 72 + MediaQuery.of(context).padding.bottom;
        forwardExtent = sum;
      }
    }

    if (!showHeader &&
        forwardExtent != null &&
        forwardExtent < pos.viewportDimension &&
        _anchor > _minNumber) {
      setState(() => _anchor = _minNumber);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scroll.hasClients) return;
      pos = _scroll.position;
      final target = pos.maxScrollExtent;
      if (pos.pixels != target) {
        _lastPixels = target;
        pos.jumpTo(target);
      }
      _lastPixels = target;
      return;
    }

    final double want;
    if (showHeader) {
      want = pos.minScrollExtent;
    } else {
      want = 0.0;
    }
    final target = want.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (pos.pixels != target) {
      // 先记下目标偏移再跳：jumpTo 会同步触发 _onScroll，若仍拿旧偏移
      // 比较，程序自己的落位会被当成用户滚动。
      _lastPixels = target;
      pos.jumpTo(target);
    }
    _lastPixels = target;
  }

  /// 静默刷新：只更新讨论元信息、就地替换同号楼层，绝不重建列表。
  ///
  /// 回复完成、下拉刷新都会走这里。旧实现在这条路径上 clear() + addAll()，
  /// 等于把整段楼层换掉，滚动位置随之丢失——这正是「回了条消息回来就被
  /// 扔回第一页」的直接原因。
  Future<void> _refresh() async {
    if (_anchor <= 0) return _bootstrap();
    if (_testMode) {
      _applySegment(
        TestFixtures.discussion,
        TestFixtures.posts,
        _anchor,
      );
      return;
    }
    try {
      final discussion =
          await ForumService.instance.getDiscussion(widget.discussionId);
      if (!mounted) return;
      final posts = await ForumService.instance
          .getPostsNear(widget.discussionId, _anchor, limit: 40);
      if (!mounted) return;
      _subscription = discussion.subscription;
      _serverReadFloor = discussion.lastReadPostNumber;
      for (final p in posts) {
        final n = p.number;
        if (n == null || n < _minNumber || n > _maxNumber) continue;
        if (p.isHiddenPost) {
          _byNumber.remove(n);
        } else {
          _byNumber[n] = p;
        }
      }
      _order = null;
      _recomputeBounds();
      final total = discussion.lastPostNumber;
      // 锚点楼层如果被删掉了，就近重新落位。
      final anchorLost =
          !_byNumber.containsKey(_anchor) && _byNumber.isNotEmpty;
      if (anchorLost) _anchor = _minNumber;
      setState(() {
        _discussion = discussion;
        if (discussion.title.isNotEmpty) _title = discussion.title;
        _hasMoreBefore = _minNumber > 1;
        _hasMoreAfter = total > 0 ? _maxNumber < total : _hasMoreAfter;
        _error = null;
      });
      // 必须等这次重建落地后再归零：否则量的是旧布局的位置。
      if (anchorLost) await _resetScrollToAnchor(showHeader: _anchor <= 1);
      AppLogger.instance.i(
        'discussion_page',
        '后台刷新完成（未重建列表）',
        detail: 'anchor=$_anchor 已加载 $_minNumber-$_maxNumber '
            'pixels=${_scroll.hasClients ? _scroll.position.pixels.toStringAsFixed(0) : "-"}',
      );
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_page', '_refresh', e, s);
    }
  }

  /// 测试模式按 ID 取本地示例帖正文，供正文里的楼层提及弹窗使用。
  Future<String?> _loadTestPostHtml(String postId) async {
    for (final post in TestFixtures.posts) {
      if (post.id == postId) return post.contentHtml;
    }
    return null;
  }

  /// 跳到指定楼层：以目标为中心重新取一段，并把锚点设到它上面。
  ///
  /// 不再做「估算层高 → jumpTo → ensureVisible 收口」那一套。估算值会随
  /// 懒构建不断漂移，每一轮都算出不同的目标，表现出来就是页面自己往下蹦。
  /// 重新锚定是一次性的、确定性的。
  Future<void> _jumpTo(int number) async {
    final total = _totalFloors;
    var target = number;
    if (total > 0) target = target.clamp(1, total);
    if (target < 1) return;
    if (_byNumber.containsKey(target) && target == _anchor) {
      // 已经锚在这一层，只是用户滑走了：把视图拉回锚点即可。
      await _resetScrollToAnchor(showHeader: target <= 1);
      return;
    }

    // 目标已在当前段内：只需改锚点，不必再请求网络。
    if (_byNumber.containsKey(target)) {
      _anchor = target;
      setState(() {});
      _highlightFloor = target;
      await _resetScrollToAnchor(showHeader: target <= 1);
      _schedulePositionCalc();
      _clearHighlightLater(target);
      return;
    }

    try {
      final posts = _testMode
          ? TestFixtures.posts
          : await ForumService.instance
              .getPostsNear(widget.discussionId, target, limit: 40);
      if (!mounted) return;
      final d = _discussion;
      if (d == null) return;
      _applySegment(d, posts, target);
      await _resetScrollToAnchor(showHeader: _anchor <= 1);
      _highlightFloor = target;
      if (mounted) setState(() {});
      _schedulePositionCalc();
      _clearHighlightLater(target);
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_page', '_jumpTo', e, s);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法跳转到该楼层')),
        );
      }
    }
  }

  void _clearHighlightLater(int number) {
    Future.delayed(const Duration(milliseconds: 2500), () {
      if (mounted && _highlightFloor == number) {
        setState(() => _highlightFloor = null);
      }
    });
  }

  /// 楼层引用跳转。
  Future<void> _jumpToFloor(String discussionId, int number) async {
    if (number <= 0) return;
    if (discussionId != widget.discussionId) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => DiscussionPage(
            discussionId: discussionId,
            initialPostNumber: number,
            testData: _testMode,
          ),
        ),
      );
      return;
    }
    await _jumpTo(number);
  }

  // ---------------------------------------------------------------------
  // 分页
  // ---------------------------------------------------------------------

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMoreAfter || _byNumber.isEmpty) return;
    if (_testMode) {
      if (mounted) setState(() => _hasMoreAfter = false);
      return;
    }
    _loadingMore = true;
    final from = _maxNumber;
    try {
      final posts = await ForumService.instance
          .getPostsNear(widget.discussionId, from + 20, limit: 40);
      if (!mounted) return;
      final fresh = posts
          .where((p) => (p.number ?? 0) > from && !p.isHiddenPost)
          .toList();
      final total = _totalFloors;
      setState(() {
        for (final p in fresh) {
          final n = p.number;
          if (n != null) _byNumber[n] = p;
        }
        _order = null;
        _recomputeBounds();
        _hasMoreAfter =
            fresh.isNotEmpty && (total > 0 ? _maxNumber < total : true);
        _loadingMore = false;
      });
      AppLogger.instance.debug(
        'discussion_page',
        '加载更多：$from → $_maxNumber（+${fresh.length} 层）',
      );
      _schedulePositionCalc();
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_page', '_loadMore', e, s);
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// 向上补更早的楼层。
  ///
  /// 新楼层被追加到反向 sliver 的尾部（离锚点更远的那一端），已渲染楼层
  /// 的下标不变，`pixels` 也不变——画面完全不动。这正是网页端 anchorScroll
  /// 想要达到的效果，只是这里由布局结构天然保证，不需要事后再修位置。
  Future<void> _loadEarlier() async {
    if (_loading || _loadingEarlier || !_hasMoreBefore || _byNumber.isEmpty) {
      return;
    }
    if (_testMode) {
      if (mounted) setState(() => _hasMoreBefore = false);
      return;
    }
    final from = _minNumber;
    if (from <= 1) {
      if (mounted) setState(() => _hasMoreBefore = false);
      return;
    }
    _loadingEarlier = true;
    _earlierCooldownUntil = DateTime.now().add(const Duration(seconds: 2));
    final beforePixels = _scroll.hasClients ? _scroll.position.pixels : 0.0;
    try {
      final near = (from - 20).clamp(1, from - 1);
      final posts = await ForumService.instance
          .getPostsNear(widget.discussionId, near, limit: 40);
      if (!mounted) return;
      final fresh = posts
          .where((p) => (p.number ?? 0) < from && !p.isHiddenPost)
          .toList();
      setState(() {
        for (final p in fresh) {
          final n = p.number;
          if (n != null) _byNumber[n] = p;
        }
        _order = null;
        _recomputeBounds();
        _hasMoreBefore = fresh.isNotEmpty && _minNumber > 1;
        _loadingEarlier = false;
      });
      AppLogger.instance.i(
        'scroll',
        '前文插入：$from → $_minNumber',
        detail: '插入 ${fresh.length} 层',
      );
      // 漂移要在这一帧重建落地之后量，否则量到的还是插入前的旧布局，
      // 恒等于 0，等于没测。
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && _scroll.hasClients) {
        final drift = (_scroll.position.pixels - beforePixels).abs();
        if (drift > 1) {
          AppLogger.instance.w(
            'scroll',
            '前文插入后偏移漂移 ${drift.toStringAsFixed(1)}px',
            detail: 'pixels=${_scroll.position.pixels.toStringAsFixed(0)} '
                'min=${_scroll.position.minScrollExtent.toStringAsFixed(0)} '
                'anchor=$_anchor',
          );
        } else {
          AppLogger.instance.debug('scroll', '前文插入：偏移未动（符合预期）');
        }
      }
      _schedulePositionCalc();
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_page', '_loadEarlier', e, s);
      if (mounted) {
        setState(() {
          _loadingEarlier = false;
          _earlierCooldownUntil =
              DateTime.now().add(const Duration(seconds: 8));
        });
      }
    }
  }

  // ---------------------------------------------------------------------
  // 滚动与阅读进度
  // ---------------------------------------------------------------------

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final pixels = pos.pixels;

    // 诊断：只记「程序自己动了位置」的证据。手势 fling 一帧约 130px 属正常，
    // 超过 400px 的一帧位移只可能来自列表被重建。
    final delta = pixels - _lastPixels;
    _lastPixels = pixels;
    // 用手指/惯性真正移动过才算读过。程序自己归零偏移（首屏落位、
    // 跳楼层）也会走到这里，所以按位移量过滤掉。
    if (delta.abs() > 2) _userScrolled = true;
    if (delta.abs() > 400) {
      AppLogger.instance.w(
        'scroll',
        '异常位移 ${delta.toStringAsFixed(0)}px',
        detail: 'pixels=${pixels.toStringAsFixed(0)} '
            'min=${pos.minScrollExtent.toStringAsFixed(0)} '
            'max=${pos.maxScrollExtent.toStringAsFixed(0)} '
            'anchor=$_anchor posts=${_byNumber.length} '
            'activity=${pos.isScrollingNotifier.value ? "滚动中" : "静止"}',
      );
    }

    // 300px 预取距离，对齐网页端的 loadAheadDistance。
    if (pos.maxScrollExtent > 0 && pixels >= pos.maxScrollExtent - 300) {
      _loadMore();
    }
    if (_hasMoreBefore &&
        _anchored &&
        !_loadingEarlier &&
        !_loading &&
        DateTime.now().isAfter(_earlierCooldownUntil) &&
        pixels <= pos.minScrollExtent + 300) {
      _loadEarlier();
    }

    final shouldShow = _anchor > 1 || pixels > 180;
    if (shouldShow != _showAppBarTitle && mounted) {
      setState(() => _showAppBarTitle = shouldShow);
    }

    // 网页端在滚动里 100ms 防抖后再算阅读位置；这里照做，避免每帧遍历
    // 所有已渲染楼层做全局坐标换算。
    _positionDebounce?.cancel();
    _positionDebounce =
        Timer(const Duration(milliseconds: 100), _calculatePosition);
  }

  /// 计算当前阅读位置。
  ///
  /// 口径对齐网页端 PostStream.calculatePosition 的 `endNumber`：以**视口
  /// 底边**为界，取最后一层已经实质可见的楼层。旧实现用「视口中心线」，
  /// 短帖的最后几层永远够不到中心线，读完了也记不成已读。
  void _calculatePosition() {
    if (!mounted || !_scroll.hasClients || _byNumber.isEmpty) return;
    final pos = _scroll.position;
    final viewport = pos.context.storageContext.findRenderObject();
    if (viewport is! RenderBox || !viewport.attached) return;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    final bottomLine = viewportTop + viewport.size.height - 40;

    var topFloor = 0;
    var bottomFloor = 0;
    for (final n in _sortedNumbers) {
      final box = _keys[n]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= viewportTop + 1) {
        topFloor = n;
      }
      if (top <= bottomLine) {
        bottomFloor = n;
      }
    }

    if (topFloor > 0 && topFloor != _currentFloor) {
      // 不 setState：楼层变化在滚动时极频繁，重建整页会让每个可见楼层
      // 重新解析一遍正文 HTML，正是长文滚动卡顿的来源。
      _currentFloor = topFloor;
    }
    if (topFloor <= 0) return;
    // 没滚动过就不记进度：首屏落位后的自动计算只反映初始位置，
    // 记下来会让短帖一打开就「读完」，也会让长帖每次打开都往前漂。
    if (!_userScrolled || !_rememberReadFloor) return;
    // 记录视口底边所在的楼层（已读到的最深一层），而不是顶边楼层，
    // 否则进度会停在屏幕最上面那一层，看起来总是旧楼层。
    final floor = bottomFloor > 0 ? bottomFloor : topFloor;
    if (floor != _maxReadFloor) {
      _maxReadFloor = floor;
      _persistProgress(floor);
    }
    // 服务端口径只前进，只在超过已同步楼层时提交。
    _syncServerProgress(floor);
  }

  void _schedulePositionCalc() {
    _positionDebounce?.cancel();
    _positionDebounce =
        Timer(const Duration(milliseconds: 120), _calculatePosition);
  }

  /// 把进度写到服务端。只提交更大的楼层，游客不发，加载中不发。
  void _syncServerProgress(int floor, {bool force = false}) {
    if (_testMode || !_canSyncProgress || !_rememberReadFloor) return;
    if (floor <= 1 || floor <= _serverReadFloor) return;
    if (_loading || _loadingEarlier || _loadingMore) return;
    final now = DateTime.now();
    if (!force &&
        _lastServerSync != null &&
        now.difference(_lastServerSync!).inSeconds < 5) {
      return;
    }
    _lastServerSync = now;
    final previous = _serverReadFloor;
    _serverReadFloor = floor;
    ForumService.instance
        .saveReadProgress(widget.discussionId, floor)
        .catchError((Object _) {
      if (_serverReadFloor == floor) _serverReadFloor = previous;
    });
  }

  Future<void> _persistProgress(int floor, {bool force = false}) async {
    if (floor <= 0 || !_rememberReadFloor) return;
    final now = DateTime.now();
    if (!force &&
        _lastProgressSave != null &&
        now.difference(_lastProgressSave!).inMilliseconds < 1500) {
      return;
    }
    _lastProgressSave = now;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_progressKey, floor);
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_page', '_persistProgress', e, s);
    }
  }

  // ---------------------------------------------------------------------
  // 表情 / 投票 / 其它交互
  // ---------------------------------------------------------------------

  Future<void> _loadReactions() async {
    if (_testMode) {
      if (mounted) setState(() => _reactions = TestFixtures.reactions);
      return;
    }
    try {
      final list = await ForumService.instance.getReactions();
      if (mounted) setState(() => _reactions = list);
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_page', '_loadReactions', e, s);
    }
  }

  Future<void> _loadTags() async {
    if (_testMode) return;
    try {
      await ForumService.instance.getTags();
      if (mounted) setState(() {});
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_page', '_loadTags', e, s);
    }
  }

  void _copyLink({int? postNumber}) {
    const base = AppConfig.baseUrl;
    final url = postNumber == null
        ? '$base/d/${widget.discussionId}'
        : '$base/d/${widget.discussionId}/$postNumber';
    Clipboard.setData(ClipboardData(text: url));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('链接已复制'), duration: Duration(seconds: 1)),
    );
  }

  Future<void> _openInBrowser() async {
    final uri = Uri.tryParse('${AppConfig.baseUrl}/d/${widget.discussionId}');
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_page', '_openInBrowser', e, s);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法打开浏览器')),
        );
      }
    }
  }

  String _yearMonth(String? iso) {
    if (iso == null || iso.isEmpty) return '';
    final t = DateTime.tryParse(iso)?.toLocal();
    if (t == null) return '';
    return '${t.year}年${t.month}月';
  }

  void _showQuickJump() {
    final total = _totalFloors;
    if (total <= 0) return;
    final initialFloor = _currentFloor > 0 ? _currentFloor.clamp(1, total) : 1;
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => _QuickJumpSheet(
        total: total,
        initialFloor: initialFloor,
        yearMonthFor: (floor) => _yearMonth(_postForFloor(floor)?.createdAt),
        onJump: (floor) => _jumpTo(floor),
        onEarliest: () => _jumpTo(1),
        onLatest: () => _jumpTo(total),
      ),
    );
  }

  Future<void> _openUser(String username) async {
    if (_testMode) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => UserPage(
            user: TestFixtures.user,
            testData: true,
          ),
        ),
      );
      return;
    }
    final user = await ForumService.instance.getUserByUsername(username);
    if (!mounted) return;
    if (user != null && user.id.isNotEmpty) {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => UserPage(user: user)),
      );
      return;
    }
    // 查不到用户时**不要**丢给外部浏览器。
    //
    // 这里原本是 launchUrl(externalApplication)，接口失败（限流、离线、
    // 用户名带编码）就会把人从帖子里踢到浏览器，看着就像「点 @ 跳浏览器」。
    // 站内用户打不开就在原地说明，别换应用。
    AppLogger.instance.w(
      'discussion_page',
      '用户主页打开失败',
      detail: 'username=$username',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('打不开用户主页：$username')),
    );
  }

  /// 查一次草稿状态，决定是否显示草稿条。
  Future<void> _refreshDraftPreview() async {
    final has = await DraftStore.hasReplyDraft(widget.discussionId);
    if (!mounted || has == _hasReplyDraft) return;
    setState(() => _hasReplyDraft = has);
  }

  /// 长按草稿条：确认后删除。
  Future<void> _confirmDeleteDraft() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除草稿？'),
        content: const Text('删掉后这条回复就没法恢复了。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除', style: TextStyle(color: Color(0xFFE53935))),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await DraftStore.clearReplyDraft(widget.discussionId);
    if (!mounted) return;
    setState(() => _hasReplyDraft = false);
  }

  bool _blockTestWrite() {
    if (!_testMode) return false;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('功能测试模式不提交操作')),
    );
    return true;
  }

  void _openReply({Post? quote, String? selectedQuote}) {
    if (_blockTestWrite()) return;
    String? quoteContent;
    String? quoteAuthor;
    String? quotePostId;
    if (quote != null) {
      // 只有「选中一段文字再点引用」才把那段原文带过去。
      // 普通点回复不带引用内容：回复框里已经显示被回复的是哪一层，
      // 再抄一遍原文是重复信息，还把正文顶得很长。
      quoteContent = selectedQuote;
      // 提及必须用显示名：`@"显示名"#p{id}`。
      final author = quote.author;
      quoteAuthor = (author == null || author.displayName.isEmpty)
          ? author?.username
          : author.displayName;
      quotePostId = quote.id;
    }
    Navigator.of(context)
        .push(MaterialPageRoute(
      builder: (_) => ReplyPage(
        discussionId: widget.discussionId,
        quoteContent: quoteContent,
        quoteAuthor: quoteAuthor,
        postId: quotePostId,
      ),
    ))
        .then((_) {
      _refresh();
      // 回来时草稿可能已经被发出去或又改过，草稿条要跟着变。
      _refreshDraftPreview();
    });
  }

  void _replacePost(Post updated) {
    final n = updated.number;
    if (n == null || !mounted) return;
    setState(() => _byNumber[n] = updated);
  }

  void _openEditHistory(Post post) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => EditHistoryPage(
          postId: post.id,
          postNumber: post.number,
          authorName: post.author?.displayName,
        ),
      ),
    );
  }

  Future<void> _openEdit(Post post) async {
    if (_blockTestWrite()) return;
    if (!_loggedIn) return _requireLogin();
    if (post.rawContent == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没有取到原文，请到网页端编辑这条回复')),
      );
      return;
    }
    final updated = await Navigator.of(context).push<Post>(
      MaterialPageRoute<Post>(
        builder: (_) => ReplyPage(
          discussionId: widget.discussionId,
          editingPost: post,
        ),
      ),
    );
    if (!mounted || updated == null) return;
    setState(() {
      final n = updated.number ?? post.number;
      if (n != null) _byNumber[n] = updated;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('修改已保存'), duration: Duration(seconds: 2)),
    );
  }

  Future<void> _reportPost(Post post) async {
    if (_blockTestWrite()) return;
    if (!_loggedIn) return _requireLogin();
    final result = await showDialog<Map<String, String?>>(
      context: context,
      builder: (ctx) => FlagDialog(postNumber: post.number ?? 0),
    );
    if (result == null || !mounted) return;
    try {
      await ForumService.instance.flagPost(
        post.id,
        reason: result['reason'],
        reasonDetail: result['detail'],
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已提交举报，感谢反馈')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('举报失败：$e')),
      );
    }
  }

  Future<void> _setSubscription(String? value) async {
    if (_blockTestWrite()) return;
    if (!_loggedIn) return _requireLogin();
    if (_savingSubscription) return;
    setState(() => _savingSubscription = true);
    try {
      final updated = await ForumService.instance
          .setDiscussionSubscription(widget.discussionId, value);
      if (!mounted) return;
      // 只更新关注状态：PATCH 返回体不含 tags 等关系，整个替换会冲掉页头。
      setState(() => _subscription = updated.subscription);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('关注方式已更新：${_subscriptionLabel(_subscription)}'),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('设置失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _savingSubscription = false);
    }
  }

  String _subscriptionLabel(String? v) {
    if (v == 'follow') return '关注';
    if (v == 'ignore') return '忽略';
    return '不关注';
  }

  Widget _subscriptionAction(ColorScheme scheme) {
    final v = _subscription;
    final icon = v == 'follow'
        ? Icons.star
        : (v == 'ignore' ? Icons.visibility_off_outlined : Icons.star_border);
    return PopupMenuButton<String>(
      icon: Icon(icon),
      tooltip: '关注设置：${_subscriptionLabel(v)}',
      onSelected: (choice) =>
          _setSubscription(choice == 'none' ? null : choice),
      itemBuilder: (_) => [
        _subscriptionItem('none', Icons.star_border, '不关注', '仅在被提及时通知我', v),
        _subscriptionItem('follow', Icons.star, '关注', '有新回复时通知我', v),
        _subscriptionItem(
            'ignore', Icons.visibility_off_outlined, '忽略', '不再收到该主题的通知', v),
      ],
    );
  }

  PopupMenuItem<String> _subscriptionItem(
    String value,
    IconData icon,
    String label,
    String hint,
    String? current,
  ) {
    final selected = (value == 'none' ? null : value) == current;
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Icon(icon,
              size: 19,
              color: selected ? Theme.of(context).colorScheme.primary : null),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label,
                    style: TextStyle(
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500)),
                Text(hint,
                    style: const TextStyle(fontSize: 11, color: Colors.grey)),
              ],
            ),
          ),
          if (selected)
            Icon(Icons.check,
                size: 16, color: Theme.of(context).colorScheme.primary),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(Post post) async {
    if (_blockTestWrite()) return;
    if (!_loggedIn) return _requireLogin();
    if (_pendingDelete.contains(post.id)) return;
    final number = post.number ?? 0;
    final isFirst = number <= 1;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isFirst ? '删除主题？' : '删除这条回复？'),
        content: Text(
          isFirst
              ? '这是主题的首帖，删除后整个主题（含全部回复）都会消失，且无法在 App 内恢复。'
              : '删除后该回复将从帖子中移除。管理员仍可在后台恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(ctx).colorScheme.error,
            ),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _pendingDelete.add(post.id));
    try {
      await ForumService.instance.deletePost(post.id);
      if (!mounted) return;
      if (isFirst) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('主题已删除')),
        );
        Navigator.of(context).pop();
        return;
      }
      setState(() {
        _byNumber.remove(number);
        _keys.remove(number);
        _order = null;
        _recomputeBounds();
        if (_anchor == number && _byNumber.isNotEmpty) _anchor = _minNumber;
      });
      await _resetScrollToAnchor(showHeader: _anchor <= 1);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('回复已删除')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    } finally {
      if (mounted) setState(() => _pendingDelete.remove(post.id));
    }
  }

  bool get _loggedIn => context.read<AuthState>().isLoggedIn;

  bool _isOwnPost(Post post) {
    final uid = context.read<AuthState>().userId;
    return uid != null && uid.isNotEmpty && post.author?.id == uid;
  }

  void _requireLogin() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('请先登录后再操作')),
    );
  }

  Future<void> _onVote(
    Post post, {
    required bool upvote,
    required bool downvote,
  }) async {
    if (_blockTestWrite()) return;
    if (_pendingVote.contains(post.id)) return;
    if (!_loggedIn) return _requireLogin();
    setState(() => _pendingVote.add(post.id));
    try {
      final updated = await ForumService.instance
          .vote(post.id, upvote: upvote, downvote: downvote);
      _replacePost(updated);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _pendingVote.remove(post.id));
    }
  }

  Future<void> _onReact(Post post, String? reactionId) async {
    if (_blockTestWrite()) return;
    if (_pendingReact.contains(post.id)) return;
    if (!_loggedIn) return _requireLogin();
    setState(() => _pendingReact.add(post.id));
    try {
      final updated = await ForumService.instance.react(post.id, reactionId);
      _replacePost(updated);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _pendingReact.remove(post.id));
    }
  }

  String? _reactionEmoji(String? id) {
    if (id == null) return null;
    for (final r in _reactions) {
      if (r.id == id) return r.emoji;
    }
    return null;
  }

  Map<String, String> get _reactionEmojiMap => {
        for (final r in _reactions) r.id: r.emoji,
      };

  void _showReactions(Post post) {
    final options = _reactions
        .where(
            (r) => r.identifier != 'thumbsup' && r.identifier != 'thumbsdown')
        .toList();
    final current = post.userReactionIdentifier;

    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Row(
                  children: [
                    const Text('选择表情',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    const Spacer(),
                    if (current != null)
                      TextButton(
                        onPressed: () {
                          Navigator.pop(sheetContext);
                          _onReact(post, null);
                        },
                        child: const Text('取消回应'),
                      ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      for (final r in options)
                        _reactionOption(sheetContext, post, r, current),
                      if (options.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('暂无可用表情'),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
  }

  Widget _reactionOption(
    BuildContext sheetContext,
    Post post,
    Reaction reaction,
    String? current,
  ) {
    final selected = current == reaction.id;
    return InkWell(
      onTap: () {
        Navigator.pop(sheetContext);
        _onReact(post, selected ? null : reaction.id);
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: selected
              ? Theme.of(context).colorScheme.primary.withOpacity(0.12)
              : Colors.transparent,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(reaction.emoji, style: const TextStyle(fontSize: 24)),
            const SizedBox(height: 4),
            Text(
              '${post.reactionCounts[reaction.id] ?? 0}',
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: AnimatedOpacity(
          opacity: _showAppBarTitle ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 180),
          child: Text(
            _title.isEmpty ? '帖子' : _title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        actions: [
          if (_loggedIn) _subscriptionAction(Theme.of(context).colorScheme),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            tooltip: '更多',
            onSelected: (v) {
              if (v == 'copy') _copyLink();
              if (v == 'jump') _showQuickJump();
              if (v == 'browser') _openInBrowser();
            },
            itemBuilder: (ctx) => [
              PopupMenuItem<String>(
                value: 'copy',
                child: Row(
                  children: [
                    Icon(Icons.link, size: 20),
                    SizedBox(width: 10),
                    Text('复制链接'),
                  ],
                ),
              ),
              PopupMenuItem<String>(
                value: 'jump',
                child: Row(
                  children: [
                    Icon(Icons.swap_vert, size: 20),
                    SizedBox(width: 10),
                    Text('快速跳转'),
                  ],
                ),
              ),
              PopupMenuItem<String>(
                value: 'browser',
                child: Row(
                  children: [
                    Icon(Icons.open_in_browser, size: 20),
                    SizedBox(width: 10),
                    Text('从浏览器打开'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      // 回复和草稿是同一个入口的两种状态，形变交给 DraftMorphFab。
      floatingActionButton: DraftMorphFab(
        hasDraft: _hasReplyDraft,
        draftIcon: Icons.edit_note,
        draftLabel: '回复草稿',
        normalIcon: Icons.reply,
        normalLabel: '回复',
        isExtended: true,
        onTap: () => _openReply(),
        onLongPressDraft: _confirmDeleteDraft,
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _byNumber.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('帖子加载失败'),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: () {
                setState(() {
                  _loading = true;
                  _error = null;
                });
                _bootstrap();
              },
              icon: const Icon(Icons.refresh),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_byNumber.isEmpty) {
      return const Center(child: Text('这里还没有回复'));
    }

    // 单 sliver 不能同时向两头生长，所以用两个 sliver 夹住中心锚点：
    // 反向那个承载比锚点更早的楼层（越靠后离锚点越远 = 越靠上），
    // 正向那个承载锚点及其之后的楼层。
    final reverseCount = _anchor - _minNumber;
    final forwardCount = _maxNumber - _anchor + 1;

    final list = CustomScrollView(
      controller: _scroll,
      // 中心锚点：偏移 0 时锚点楼层的顶部贴住视口顶部。
      center: _centerKey,
      cacheExtent: MediaQuery.of(context).size.height * 1.5,
      slivers: [
        // ---- 锚点之前（越往后越早）----
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, i) {
              if (i == reverseCount) return _buildEarlierRow();
              // 反向 sliver 的最远端就是整条列表的最顶端。只有真正加载到
              // 第 1 楼之后，那里才是页头该在的位置；还没加载到就留零高度，
              // 免得页头浮在「加载更早」上方冒充顶部。
              if (i == reverseCount + 1) {
                return _minNumber <= 1
                    ? KeyedSubtree(
                        key: const ValueKey('header'),
                        child: _buildHeader(),
                      )
                    : const SizedBox.shrink(key: ValueKey('header-empty'));
              }
              return _buildFloor(_anchor - 1 - i);
            },
            childCount: reverseCount + 2,
          ),
        ),
        // ---- 锚点及之后 ----
        SliverList(
          key: _centerKey,
          delegate: SliverChildBuilderDelegate(
            (context, i) {
              if (i == forwardCount) return _buildMoreRow();
              return _buildFloor(_anchor + i);
            },
            childCount: forwardCount + 1,
          ),
        ),
        // 底部留白：右下角那个「回复」悬浮按钮会盖住最后一楼，
        // 给它让出高度，楼层内容才能完整滚到按钮上方。
        SliverToBoxAdapter(
          child: SizedBox(
            height: 72 + MediaQuery.of(context).padding.bottom,
          ),
        ),
      ],
    );
    // 首屏落位前不显示列表，防止先画出锚点贴顶的画面再跳到末尾。
    return Offstage(offstage: !_placed, child: list);
  }

  Widget _buildFloor(int number) {
    final post = _byNumber[number];
    // 该楼层尚未加载（例如中间有隐藏楼层留下的空档）：占位零高度，
    // 不能凭空生成高度，否则锚点坐标会跟着漂。
    if (post == null) return SizedBox.shrink(key: ValueKey('gap-$number'));
    final key = _keys.putIfAbsent(number, () => GlobalKey());
    final author = post.author;
    return _KeepAlive(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 楼层之间加一条细分隔线。首层不加：它紧贴正文，加一条
          // 会和下方标签栏挤在一起。
          if (number > 1)
            Divider(
              height: 1,
              thickness: 1,
              color: Theme.of(context).colorScheme.onSurface.withOpacity(0.12),
            ),
          PostTile(
            key: key,
            post: post,
            isHighlighted: _highlightFloor == number,
            postHtmlLoader: _testMode ? _loadTestPostHtml : null,
            onImageTap: (urls, index) => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) =>
                    ImageViewerPage(urls: urls, initialIndex: index),
              ),
            ),
            onFloorLink: _jumpToFloor,
            onUserLink: _openUser,
            onAuthorTap: author == null
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => UserPage(user: author)),
                    ),
            onReply: () => _openReply(quote: post),
            // 选中一段正文后点「引用」：把选中那段原文带进回复页。
            onQuote: (selected) => _openReply(
              quote: post,
              selectedQuote: selected,
            ),
            onCopyLink: () => _copyLink(postNumber: number),
            // 编辑记录：只按「是否编辑过」判断，与登录状态无关。
            //
            // 站点在未登录时会把 canViewEditHistory 恒下发为 false，用它当门槛
            // 游客就永远看不到入口；而实测「编辑过一次」的楼层 revisionCount
            // 就是 1（首个版本也占一条），旧口径 `> 1` 同样几乎不成立。
            // 因此只要有编辑时间或存在版本记录就给出入口，权限交给页面内判定。
            onEditHistory: (post.editedAt != null ||
                    post.revisionCount > 0 ||
                    post.canViewEditHistory)
                ? () => _openEditHistory(post)
                : null,
            onEdit: post.canEdit == true ? () => _openEdit(post) : null,
            onDelete:
                post.canDelete == true ? () => _confirmDelete(post) : null,
            onReport: post.canFlag ? () => _reportPost(post) : null,
            onVote: (up, down) => _onVote(post, upvote: up, downvote: down),
            onReact: () => _showReactions(post),
            currentReactionEmoji: _reactionEmoji(post.userReactionIdentifier),
            reactionEmojis: _reactionEmojiMap,
            isOwnPost: _isOwnPost(post),
          ),
        ],
      ),
    );
  }

  /// 反向 sliver 的尾端：更早内容的加载中提示 / 到位提示。
  ///
  /// 这个槽位永远存在，只是没有更早内容时高度为 0。槽位恒定才能保证
  /// 楼层下标不随 `_hasMoreBefore` 变化而整体平移。
  Widget _buildEarlierRow() {
    if (!_hasMoreBefore) {
      return const SizedBox.shrink(key: ValueKey('earlier-empty'));
    }
    return KeyedSubtree(
      key: const ValueKey('earlier'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: _loadingEarlier
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '正在加载更早的回复',
                      style: TextStyle(
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.keyboard_double_arrow_up,
                        size: 18, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 6),
                    Text('继续上滑加载更早回复',
                        style: TextStyle(
                            fontSize: 13,
                            color: Theme.of(context).colorScheme.primary)),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildMoreRow() {
    if (!_hasMoreAfter) {
      return const SizedBox.shrink(key: ValueKey('more-empty'));
    }
    return const KeyedSubtree(
      key: ValueKey('more'),
      child: Padding(
        padding: EdgeInsets.all(16),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final scheme = Theme.of(context).colorScheme;
    final d = _discussion;
    final tags = d?.tags ?? const <Tag>[];
    final firstPost = _byNumber[1];

    final badges = <Widget>[];
    if (d != null) {
      // 三种置顶是三个层级，分别给徽标，不能合并成两种。
      if (d.isStickiest) {
        badges
            .add(const _DetailBadge(text: '超级置顶', color: AppTokens.stickiest));
      } else if (d.isSticky) {
        badges.add(const _DetailBadge(text: '置顶', color: AppTokens.sticky));
      } else if (d.isTagSticky) {
        badges
            .add(const _DetailBadge(text: '板块置顶', color: AppTokens.tagSticky));
      }
      if (d.hasBestAnswer) {
        badges.add(const _DetailBadge(text: '✓ 已解决', color: AppTokens.solved));
      }
      if (d.isLocked) {
        badges.add(const _DetailBadge(text: '已锁定', color: AppTokens.locked));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (badges.isNotEmpty || tags.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ...badges,
                    for (final t in tags.take(2))
                      TagChip(
                        tag: t,
                        compact: true,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => TagDiscussionsPage(
                          tag: t,
                          testData: _testMode,
                        ),
                          ),
                        ),
                      ),
                  ],
                ),
              const SizedBox(height: 12),
              Text(
                _title,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                  letterSpacing: -0.4,
                  color: scheme.onSurface,
                ),
              ),
              if (firstPost != null) ...[
                const SizedBox(height: 14),
                Row(
                  children: [
                    if (firstPost.author != null)
                      UserAvatar(user: firstPost.author!, radius: 15),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  firstPost.author?.displayName ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurface,
                                  ),
                                ),
                              ),
                              if (firstPost.author?.isAdmin ?? false) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 5, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: AppTokens.orange.withOpacity(0.14),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Text('LV. ADMIN',
                                      style: TextStyle(
                                          fontSize: 8.5,
                                          fontWeight: FontWeight.w700,
                                          color: AppTokens.orange)),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            formatDateTime(firstPost.createdAt),
                            style: TextStyle(
                                fontSize: 11.5,
                                color:
                                    scheme.onSurfaceVariant.withOpacity(0.75)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        // 页头和第 1 楼之间也要有分隔线：楼层之间的线从第 2 楼起，
        // 没有这一条的话标题区会直接贴着首条回复。
        Divider(
          height: 1,
          thickness: 1,
          color: scheme.onSurface.withOpacity(0.12),
        ),
      ],
    );
  }
}
