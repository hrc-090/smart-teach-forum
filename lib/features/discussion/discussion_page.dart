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
  }) : super(key: key);

  final String discussionId;
  final String initialTitle;

  /// 进入后自动定位到的楼层号（如来自通知、引用跳转）。
  final int? initialPostNumber;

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

  /// 列表最末一行（底部悬浮留白）的键。它的下边缘就是整条内容的

  int _minNumber = 0;
  int _maxNumber = 0;

  Discussion? _discussion;
  String _title = '';
  bool _loading = true;
  bool _loadingMore = false;

  /// 首屏落位期间盖住列表。列表必须挂载才能归零偏移，但挂载的那一刻
  /// 它还停在顶部，直接显示就是「闪一下再跳到底」。
  bool _bootstrapHiding = false;

  /// 本讨论下是否有未发送的回复草稿。有就在「回复」按钮上方浮一条草稿条。
  bool _hasReplyDraft = false;
  bool _loadingEarlier = false;
  bool _hasMoreAfter = true;
  bool _hasMoreBefore = false;
  String? _error;
  int? _highlightFloor;

  /// 当前视口顶部所在的楼层，供快速跳转面板显示进度。
  int _currentFloor = 0;


  List<Reaction> _reactions = const [];
  final Set<String> _pendingVote = {};
  final Set<String> _pendingReact = {};
  final Set<String> _pendingDelete = {};

  /// 服务端已确认的阅读楼层（Flarum 的 `lastReadPostNumber`）。
  int _serverReadFloor = 0;

  /// 读到过的最深楼层。进度只前进不后退，与网页端一致。
  int _maxReadFloor = 0;

  DateTime? _lastProgressSave;
  DateTime? _lastServerSync;

  /// 游客不能写服务端进度（Flarum 的 `assertRegistered` 会直接 403）。
  bool _canSyncProgress = false;

  String? _subscription;
  bool _savingSubscription = false;

  /// 滚动位置计算防抖，对齐网页端 PostStream 的 100ms。
  Timer? _positionDebounce;

  /// 自动补前文的最小间隔，防止一次上滑连触三次把列表顶飞。
  DateTime _earlierCooldownUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// 首屏锚点是否已落位。落位前一律不做自动补前文。
  bool _anchored = false;

  /// 上一次的滚动偏移，仅用于诊断日志。
  double _lastPixels = 0;
  /// 上一次记录的滚动范围，用来只记「范围变了」的日志。
  double _lastMinExtent = 0;
  double _lastMaxExtent = 0;

  /// 末层贴底时，列表上方需要补的空白高度。
  ///
  /// 落在全帖最后一层时，理想效果是这一层贴着屏幕底部，上面是前文。
  /// 但如果它之后的楼层太少、总内容不足一屏，滚动量为 0，`jumpTo` 无处
  /// 可去，末层就只能顶在屏幕最上方、下面空一大片。
  ///
  /// 这里在列表顶部补一段等于「视口高 - 内容高」的空白，把内容整体压到
  /// 底部。补上之后内容刚好占满一屏，滚动量为 0 也不会露白。

  /// 用户是否真的滚过这条列表。
  ///
  /// 阅读进度按「视口底边那一层」记，短帖一屏就能显示完，首屏一落位
  /// 底边就已经是最后一层，于是「打开即读完」——下次再进来
  /// `已读 + 1` 被夹到总楼层，直接跳到末尾。必须等用户实际滚动过
  /// 才认为他在读，否则一律停在第 1 楼。
  bool _userScrolled = false;

  @override
  void initState() {
    super.initState();
    _title = widget.initialTitle;
    _scroll.addListener(_onScroll);
    AppLogger.instance.i(
      'discussion_page',
      '页面创建 #$hashCode',
      detail: 'discussion=${widget.discussionId} '
          'initialPost=${widget.initialPostNumber ?? "-"}',
    );
    _bootstrap();
    _loadReactions();
    _loadTags();
    _refreshDraftPreview();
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

  /// 首次加载。目标楼层按网页端口径：`min(总楼层, 已读楼层 + 1)`。
  ///
  /// 网页端在 `DiscussionListItem.tsx` 里就是
  /// `jumpTo = Math.min(lastPostNumber, (lastReadPostNumber || 0) + 1)`，
  /// 即落在「已读的下一层」，不是已读那一层本身。
  Future<void> _bootstrap() async {
    try {
      final results = await Future.wait([
        ForumService.instance.getDiscussion(widget.discussionId),
        SharedPreferences.getInstance(),
      ]);
      if (!mounted) return;
      final discussion = results[0] as Discussion;
      final prefs = results[1] as SharedPreferences;
      final total = discussion.lastPostNumber;
      final server = discussion.lastReadPostNumber;
      _serverReadFloor = server;
      _subscription = discussion.subscription;
      final local = prefs.getInt(_progressKey) ?? 0;
      // 服务端是权威值；本地值可能更新（刚读完但同步请求失败），取较大者。
      final saved = local > server ? local : server;
      _maxReadFloor = saved;

      var target = 1;
      final explicit = widget.initialPostNumber ?? 0;
      if (explicit > 0) {
        target = explicit;
      } else if (saved > 0) {
        target = saved + 1;
      }
      if (total > 0 && target > total) target = total;
      if (target < 1) target = 1;

      final posts = await ForumService.instance
          .getPostsNear(widget.discussionId, target, limit: 40);
      if (!mounted) return;
      _applySegment(discussion, posts, target);
      _anchored = true;
      if (target > 1) _highlightFloor = target;
      // 列表必须先挂到 controller 上，否则归零偏移会被 `hasClients` 挡掉；
      // 但直接撤掉 loading 会让列表以「顶部」那一帧先渲染出来，下一帧才
      // 跳到底部位置，用户看到的就是闪一下。
      //
      // 这里先把 loading 撤掉让列表挂载，紧接着用 _bootstrapHiding 占住
      // 画面：落位完成前不把这一帧显示出来，落好后一起放开。
      _bootstrapHiding = true;
      if (mounted) setState(() => _loading = false);
      // 落在第 1 楼时页头（标题 / 板块 / 作者）在锚点上方，要把偏移推到
      // 列表最顶端才能看见它；落在中间楼层时锚点贴住视口顶部即可。
      await _resetScrollToAnchor(showHeader: _anchor <= 1);
      if (mounted) {
        setState(() => _bootstrapHiding = false);
        // 撤遮罩之后位置还在不在：这是上一版栽的地方，留一条长期日志。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          final sp = _scroll.position;
          AppLogger.instance.i(
            'scroll',
            '撤遮罩后位置',
            detail: 'pixels=${sp.pixels.toStringAsFixed(0)} '
                'min=${sp.minScrollExtent.toStringAsFixed(0)} '
                'max=${sp.maxScrollExtent.toStringAsFixed(0)} '
                'anchor=$_anchor',
          );
        });
      }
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

  /// 重新锚定后的落位：把第 [_anchor] 层滚进视野。
  ///
  /// 列表结构见 [_buildBody]：锚点是「已加载的最早一层」，所以偏移为 0
  /// 表示最早一层贴视口顶；往下是后面的楼层，往上是「加载更早」和页头。
  /// 这个结构本身是对的——短帖从顶部顺排、长帖能滚到底、末层贴底。
  ///
  /// 难点只在于「打开时怎么滚到上次读的那层」。SliverList 是懒构建的，
  /// 目标楼层一开始根本没画出来，量不到它的位置。上一版死守「只用实测
  /// 值」，量不到就退回归零，于是每次都停在顶部。
  ///
  /// 现在改成「估 → 跳 → 量 → 补」，最多五轮：
  ///   1. 先用已画出来的楼层估个平均高度，按「第几层 × 平均高」跳过去；
  ///   2. 跳完等一帧重建，目标楼层若已进视野，量它实际在屏幕上的位置；
  ///   3. 差多少补多少，再等一帧；
  ///   4. 误差小于 2px 就收工，五轮还不准就停在当前（不会再跑飞）。
  ///
  /// 每一步量的都是「真实画出来的位置」，不做跨帧外推，所以误差不会像
  /// 老实现那样越滚越离谱，只会一轮比一轮小。
  Future<void> _resetScrollToAnchor({bool showHeader = false}) async {
    AppLogger.instance.i(
      'scroll',
      '落位开始',
      detail: 'anchor=$_anchor showHeader=$showHeader '
          'bootstrapHiding=$_bootstrapHiding '
          'loaded=$_minNumber-$_maxNumber total=$_totalFloors '
          'pixels=${_scroll.hasClients ? _scroll.position.pixels.toStringAsFixed(0) : "-"}'
          ' min=${_scroll.hasClients ? _scroll.position.minScrollExtent.toStringAsFixed(0) : "-"}'
          ' max=${_scroll.hasClients ? _scroll.position.maxScrollExtent.toStringAsFixed(0) : "-"}',
    );
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_scroll.hasClients) return;

    // 1) 要露页头：直接滚到最顶。
    if (showHeader || _anchor <= 1) {
      final pos = _scroll.position;
      final t = pos.minScrollExtent;
      AppLogger.instance.i(
        'scroll',
        '落位分支出：贴顶',
        detail: 't=${t.toStringAsFixed(0)} '
            'pixels=${pos.pixels.toStringAsFixed(0)} '
            'min=${pos.minScrollExtent.toStringAsFixed(0)} '
            'max=${pos.maxScrollExtent.toStringAsFixed(0)} '
            'viewport=${pos.viewportDimension.toStringAsFixed(0)}',
      );
      if (pos.pixels != t) pos.jumpTo(t);
      _lastPixels = t;
      return;
    }

    // 2) 先估个位置跳过去，让目标楼层进入构建范围。
    final pos = _scroll.position;
    final guess = _estimateOffsetFor(_anchor);
    AppLogger.instance.i(
      'scroll',
      '落位估算',
      detail: 'anchor=$_anchor guess=${guess?.toStringAsFixed(0) ?? "-"} '
          'pixels=${pos.pixels.toStringAsFixed(0)} '
          'min=${pos.minScrollExtent.toStringAsFixed(0)} '
          'max=${pos.maxScrollExtent.toStringAsFixed(0)}',
    );
    if (guess != null) {
      final t = guess.clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if ((pos.pixels - t).abs() > 1) {
        AppLogger.instance.i(
          'scroll',
          '落位先跳',
          detail: 'from=${pos.pixels.toStringAsFixed(0)} '
              'to=${t.toStringAsFixed(0)}',
        );
        pos.jumpTo(t);
      }
    }

    // 3) 量实际位置、补差，最多五轮。
    //
    // 每轮都要求「上一步真的跳了」才继续：已经对齐就提前收工；连续两轮
    // 都量不到目标楼层（比如跳过了头）就放弃，宁可停在原处也不乱跑。
    var missed = 0;
    for (var round = 0; round < 5; round++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scroll.hasClients) return;
      final p = _scroll.position;
      final delta = _deltaToShowFloor(_anchor);
      if (delta == null) {
        AppLogger.instance.i(
          'scroll',
          '落位校正第${round + 1}轮：目标层量不到',
          detail: 'anchor=$_anchor pixels=${p.pixels.toStringAsFixed(0)} '
              'min=${p.minScrollExtent.toStringAsFixed(0)} '
              'max=${p.maxScrollExtent.toStringAsFixed(0)} '
              'missed=${missed + 1}',
        );
        // 量不到：目标楼层还没建出来。跳了还没效果就再等一轮，
        // 连等两轮都没有说明估算偏得太远，收手。
        if (++missed >= 2) break;
        continue;
      }
      missed = 0;
      AppLogger.instance.i(
        'scroll',
        '落位校正第${round + 1}轮',
        detail: 'anchor=$_anchor delta=${delta.toStringAsFixed(0)} '
            'pixels=${p.pixels.toStringAsFixed(0)} '
            'min=${p.minScrollExtent.toStringAsFixed(0)} '
            'max=${p.maxScrollExtent.toStringAsFixed(0)}',
      );
      // 误差已经很小，把当前偏移记下来就结束。
      if (delta.abs() <= 2) {
        _lastPixels = p.pixels;
        AppLogger.instance.i(
          'scroll',
          '落位完成（已对齐）',
          detail: 'pixels=${p.pixels.toStringAsFixed(0)} rounds=${round + 1}',
        );
        return;
      }
      final t = (p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent);
      if ((p.pixels - t).abs() < 1) {
        AppLogger.instance.w(
          'scroll',
          '落位补偿被夹住',
          detail: 'pixels=${p.pixels.toStringAsFixed(0)} '
              't=${t.toStringAsFixed(0)} '
              'min=${p.minScrollExtent.toStringAsFixed(0)} '
              'max=${p.maxScrollExtent.toStringAsFixed(0)}',
        );
        // 补偿量被滚动范围截断了（已经贴底或贴顶），再补也没用。
        break;
      }
      AppLogger.instance.i(
        'scroll',
        '落位补偿跳',
        detail: 'from=${p.pixels.toStringAsFixed(0)} '
            'to=${t.toStringAsFixed(0)} 差=${delta.toStringAsFixed(0)}',
      );
      p.jumpTo(t);
    }

    if (mounted && _scroll.hasClients) {
      _lastPixels = _scroll.position.pixels;
    }
  }

  /// 目标楼层顶部离视口顶部还有多远（正数表示还在下方，需要继续往下滚）。
  ///
  /// 返回 null 表示这一层当前没被构建出来，量不到。
  double? _deltaToShowFloor(int number) {
    final box = _keys[number]?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final viewport = _scroll.position.context.storageContext.findRenderObject();
    if (viewport is! RenderBox || !viewport.attached) return null;
    return box.localToGlobal(Offset.zero).dy -
        viewport.localToGlobal(Offset.zero).dy;
  }

  /// 粗估「让第 [number] 层贴住视口顶部」需要的偏移。
  ///
  /// 列表是懒构建的，目标楼层通常还没画出来，没法直接量。这里改用已经
  /// 画出来的楼层反推：量出这些楼层跨越的总高度和楼层跨度，得到平均每层
  /// 多高，再乘上目标楼层相对最早一层的序号。
  ///
  /// 估得准不准无所谓——它只负责把目标楼层「拽进」构建范围，后面几轮会
  /// 用实测值把误差补掉。但也**不能偏大**：跳过头会让目标楼层跑到视口
  /// 上方甚至被回收，反而量不到。所以只求贴近，不额外加余量。
  double? _estimateOffsetFor(int number) {
    final numbers = _sortedNumbers;
    if (numbers.isEmpty) return null;
    final first = numbers.first;

    // 从已渲染楼层里取楼层跨度最大的两个，估平均高度。
    var avg = 0.0;
    var spanLo = 0;
    var spanHi = 0;
    double? loTop;
    double? hiTop;
    for (final n in numbers) {
      final box = _keys[n]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (loTop == null || top < loTop) {
        loTop = top;
        spanLo = n;
      }
      if (hiTop == null || top > hiTop) {
        hiTop = top;
        spanHi = n;
      }
    }
    if (loTop != null && hiTop != null && spanHi > spanLo) {
      avg = (hiTop - loTop) / (spanHi - spanLo);
    }
    // 量不到任何楼层、或者算出来不合理时，用一个保守的经验值。
    // 一层正文加头像行通常 150-400px，取 200 略微偏小：宁可差一点让第二
    // 轮继续往下补，也不要跳过头把目标楼层甩到视口上方。
    if (avg < 40) avg = 200;

    AppLogger.instance.i(
      'scroll',
      '落位估算细节',
      detail: 'target=$number first=$first 已渲染=${numbers.where((n) {
        final b = _keys[n]?.currentContext?.findRenderObject();
        return b is RenderBox && b.attached && b.hasSize;
      }).toList()} avg=${avg.toStringAsFixed(1)} '
          'spanLo=$spanLo spanHi=$spanHi',
    );
    return ((number - first) * avg).roundToDouble();
  }

  /// 静默刷新：只更新讨论元信息、就地替换同号楼层，绝不重建列表。
  ///
  /// 回复完成、下拉刷新都会走这里。旧实现在这条路径上 clear() + addAll()，
  /// 等于把整段楼层换掉，滚动位置随之丢失——这正是「回了条消息回来就被
  /// 扔回第一页」的直接原因。
  Future<void> _refresh() async {
    if (_anchor <= 0) return _bootstrap();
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
      final posts = await ForumService.instance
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
      if (_scroll.hasClients) {
        final p = _scroll.position;
        AppLogger.instance.i(
          'scroll',
          '加载更多：$from → $_maxNumber（+${fresh.length} 层）',
          detail: 'pixels=${p.pixels.toStringAsFixed(0)} '
              'min=${p.minScrollExtent.toStringAsFixed(0)} '
              'max=${p.maxScrollExtent.toStringAsFixed(0)} '
              'content=${(p.viewportDimension + p.maxScrollExtent - p.minScrollExtent).toStringAsFixed(0)}',
        );
      } else {
        AppLogger.instance.i(
          'discussion_page',
          '加载更多：$from → $_maxNumber（+${fresh.length} 层）',
        );
      }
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
    // 补前文期间放行：贴底那轮要靠它把楼层拉下来。对外面按住的场景
    // （用户滚动到顶自动加载）仍旧走正常路径。
    final from = _minNumber;
    if (from <= 1) {
      if (mounted) setState(() => _hasMoreBefore = false);
      return;
    }
    _loadingEarlier = true;
    _earlierCooldownUntil = DateTime.now().add(const Duration(seconds: 2));
    // 插入前正看着哪一层。补偿时以它为准，画面才不会跳。
    final beforeTop = _currentFloor > 0 ? _currentFloor : _minNumber;
    final beforeDelta = _deltaToShowFloor(beforeTop);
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
        detail: '插入 ${fresh.length} 层 '
            'beforeDelta=${beforeDelta?.toStringAsFixed(0) ?? "-"} '
            'beforeTop=$beforeTop '
            'pixels=${_scroll.hasClients ? _scroll.position.pixels.toStringAsFixed(0) : "-"} '
            'min=${_scroll.hasClients ? _scroll.position.minScrollExtent.toStringAsFixed(0) : "-"} '
            'max=${_scroll.hasClients ? _scroll.position.maxScrollExtent.toStringAsFixed(0) : "-"}',
      );
      // 补回顶部被新楼层顶下去的那一段，画面钉在原处。
      //
      // 锚点从「最早一层」变成了更早的新楼层，偏移 0 现在指向更上面，
      // 原来正看着的内容就被整体推下去了。用插入前正看着的那一层（
      // beforeTop）做基准重新落位：它现在该在哪个偏移，就跳到哪里。
      //
      // 漂移必须在这一帧重建落地之后量，否则量到的还是插入前的旧布局，
      // 恒等于 0，等于没修。
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && _scroll.hasClients) {
        final afterDelta = _deltaToShowFloor(beforeTop);
        if (afterDelta != null && beforeDelta != null) {
          // 基准层被新楼层往下顶了多远，就把偏移往回补多远，
          // 它在屏幕上的位置就回到原处。
          final shift = afterDelta - beforeDelta;
          if (shift.abs() > 1) {
            final pos = _scroll.position;
            final t = (pos.pixels + shift)
                .clamp(pos.minScrollExtent, pos.maxScrollExtent);
            pos.jumpTo(t);
            AppLogger.instance.debug(
              'scroll',
              '前文插入：补偿 ${shift.toStringAsFixed(0)}px',
            );
          } else {
            AppLogger.instance.debug('scroll', '前文插入：位置未动（符合预期）');
          }
        } else {
          AppLogger.instance.debug('scroll', '前文插入：基准层不可见，跳过补偿');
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

    // 滚动范围变化才记：内容高度被谁改了、改了多少，看这条就知道。
    final rmin = pos.minScrollExtent;
    final rmax = pos.maxScrollExtent;
    if ((rmin - _lastMinExtent).abs() > 0.5 ||
        (rmax - _lastMaxExtent).abs() > 0.5) {
      AppLogger.instance.i(
        'scroll',
        '滚动范围变化',
        detail: 'min ${_lastMinExtent.toStringAsFixed(0)} → '
            '${rmin.toStringAsFixed(0)} '
            'max ${_lastMaxExtent.toStringAsFixed(0)} → '
            '${rmax.toStringAsFixed(0)} '
            'pixels=${pixels.toStringAsFixed(0)} '
            'viewport=${pos.viewportDimension.toStringAsFixed(0)} '
            'posts=${_byNumber.length} loaded=$_minNumber-$_maxNumber '
            'bootstrapHiding=$_bootstrapHiding',
      );
      _lastMinExtent = rmin;
      _lastMaxExtent = rmax;
    }
    if (delta.abs() > 400) {
      AppLogger.instance.w(
        'scroll',
        '异常位移 ${delta.toStringAsFixed(0)}px',
        detail: 'pixels=${pixels.toStringAsFixed(0)} '
            'min=${pos.minScrollExtent.toStringAsFixed(0)} '
            'max=${pos.maxScrollExtent.toStringAsFixed(0)} '
            'viewport=${pos.viewportDimension.toStringAsFixed(0)} '
            'content=${(pos.viewportDimension + pos.maxScrollExtent - pos.minScrollExtent).toStringAsFixed(0)} '
            'anchor=$_anchor posts=${_byNumber.length} '
            'loaded=$_minNumber-$_maxNumber '
            'userScrolled=$_userScrolled '
            'activity=${pos.isScrollingNotifier.value ? "滚动中" : "静止"}',
      );
    }

    // 已到最后一层、后面没有更多，就没必要预取；否则贴底那一下必然命中
    // 「距离底部不足 300px」，白白多打一次网络请求并重建列表。
    final bool atEnd = !_hasMoreAfter && _maxNumber >= _totalFloors;

    // 300px 预取距离，对齐网页端的 loadAheadDistance。
    if (!atEnd &&
        pos.maxScrollExtent > 0 &&
        pixels >= pos.maxScrollExtent - 300) {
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

    // 网页端在滚动里 100ms 防抖后再算阅读位置；这里照做，避免每帧遍历
    // 所有已渲染楼层做全局坐标换算。
    _positionDebounce?.cancel();
    _positionDebounce =
        Timer(const Duration(milliseconds: 100), _calculatePosition);
  }

  /// 计算当前阅读位置。
  ///
  /// 记录口径以**视口中心线**为界：取顶边已经越过屏幕中线的最深一层，
  /// 也就是「用户实际看到一半以上」的那一层。以前用视口底边，只要某层
  /// 刚在屏幕最下面露出一角就会被算作已读，长帖里滑一下能记下好几层，
  /// 下次进来落点会跑得比实际读到的靠后。
  ///
  /// 例外是**已经滚到底**：此时中心线以界会把最后一段永远漏掉（短帖最后
  /// 一两层可能整片落在中心线以下），所以贴底时直接取最后一层，保证读完
  /// 就是新读完。
  void _calculatePosition() {
    if (!mounted || !_scroll.hasClients || _byNumber.isEmpty) return;
    final pos = _scroll.position;
    final viewport = pos.context.storageContext.findRenderObject();
    if (viewport is! RenderBox || !viewport.attached) return;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    final centerLine = viewportTop + viewport.size.height / 2;

    // 贴底判定：已经加载到全帖最后一层，且偏移到达（或非常接近）最大
    // 滚动量。留 24px 容差，惯性收尾和弹簧回弹都能落进来。
    //
    // maxScrollExtent == 0 表示内容不足一屏、根本滚不动，这时整帖都
    // 可见，等同于已经读到底，否则短帖永远记不上进度。
    final total = _totalFloors;
    final bool atContentEnd =
        total > 0 && _maxNumber >= total && !_hasMoreAfter;
    final bool atBottom = atContentEnd &&
        (pos.maxScrollExtent <= 0 ||
            pos.pixels >= pos.maxScrollExtent - 24);

    var topFloor = 0;
    var centerFloor = 0;
    for (final n in _sortedNumbers) {
      final box = _keys[n]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= viewportTop + 1) {
        topFloor = n;
      }
      if (top <= centerLine) {
        centerFloor = n;
      }
    }

    // 贴底时用全帖最后一层，普通滚动时用中线那一层。
    final bottomFloor = atBottom ? total : centerFloor;

    if (topFloor > 0 && topFloor != _currentFloor) {
      // 不 setState：楼层变化在滚动时极频繁，重建整页会让每个可见楼层
      // 重新解析一遍正文 HTML，正是长文滚动卡顿的来源。
      _currentFloor = topFloor;
    }
    // 没滚动过就不记进度。否则短帖一打开就把整帖标成已读，
    // 下次进来直接被送到末尾。
    if (!_userScrolled) return;
    if (bottomFloor > _maxReadFloor) {
      _maxReadFloor = bottomFloor;
      _persistProgress(bottomFloor);
      _syncServerProgress(bottomFloor);
    }
  }

  void _schedulePositionCalc() {
    _positionDebounce?.cancel();
    _positionDebounce =
        Timer(const Duration(milliseconds: 120), _calculatePosition);
  }

  /// 把进度写到服务端。只提交更大的楼层，游客不发，加载中不发。
  void _syncServerProgress(int floor, {bool force = false}) {
    if (!_canSyncProgress) return;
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
    if (floor <= 0) return;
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
    try {
      final list = await ForumService.instance.getReactions();
      if (mounted) setState(() => _reactions = list);
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_page', '_loadReactions', e, s);
    }
  }

  Future<void> _loadTags() async {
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

  void _openReply({Post? quote, String? selectedQuote}) {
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
        // 标题常驻，不跟着滚动淡入淡出。
        //
        // 以前是滚过 180px 才浮现，刚进页面时顶栏空着，用户得滑一下
        // 才知道自己在哪个帖子；深色顶栏上还会以为是没加载出来。
        // 正文里的大标题仍然在，两处不冲突：一个是「我在哪」，一个是
        // 「这帖讲什么」。
        title: Text(
          _title.isEmpty ? '帖子' : _title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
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

    // 列表结构：中心锚点放在「已加载的最早一层」，所有楼层都在正向一侧。
    //
    // 这是这个文件的核心。`CustomScrollView.center` 的规则是：锚点之后
    // 的 sliver 向一个方向铺，锚点之前的向另一头铺，而**可滚动的距离只算
    // 锚点之后那一段**。以前锚点放在「当前楼层」，于是任何「锚点之后没
    // 内容」的状态都退化成一条滚不动的列表：
    //
    //   短帖只有四层、锚点落在第 4 层 → 后面只剩两个装饰行，滚不动，
    //   末层顶在最上面、下面整片空白；
    //
    //   长帖读到末尾、锚点落在最后一层 → 同样只剩装饰行，同样顶在最上面。
    //
    // 两个毛病是同一个原因，不是两件事。中间几版分别去量 RenderBox、
    // 估 max-min、垫 leadPad、给短帖单开一条路，都是在这条被钳死的列表
    // 里找一个「滚到底」的位置——而那个位置在数学上不存在。
    //
    // 把锚点挪到最早一层之后，所有楼层都落在正向一侧：可滚动距离就是
    // 真实内容高度，短帖不够一屏就自然停在顶部，长帖能滚到底、末层贴着
    // 底部。向上补更早楼层时，新楼层进反向一侧，`pixels` 不动，画面钉在
    // 原处——这个好处原样保留。
    final floorKeys = _sortedNumbers;
    final forwardCount = floorKeys.length;

    // 首屏落位期间盖一层不透明遮罩：列表必须挂到 controller 上才能归零
    // 偏移，但挂上那一刻它还停在顶部，直接显示就是「闪一下再跳到底」。
    // 遮罩用 Stack 叠在上面而不是替换列表，列表才能正常完成测量与跳转。
    final list = CustomScrollView(
      controller: _scroll,
      // 锚点是最早一层：偏移 0 时它的顶部贴住视口顶部。
      center: _centerKey,
      cacheExtent: MediaQuery.of(context).size.height * 1.5,
      slivers: [
        // ---- 锚点之前：只有「加载更早」和页头，都在最顶端 ----
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, i) {
              if (i == 0) return _buildEarlierRow();
              // 反向 sliver 的最远端就是整条列表的最顶端。只有真正加载到
              // 第 1 楼之后，那里才是页头该在的位置；还没加载到就留零高度，
              // 免得页头浮在「加载更早」上方冒充顶部。
              return _minNumber <= 1
                  ? KeyedSubtree(
                      key: const ValueKey('header'),
                      child: _buildHeader(),
                    )
                  : const SizedBox.shrink(key: ValueKey('header-empty'));
            },
            childCount: 2,
          ),
        ),
        // ---- 锚点（最早一层）及之后：全部楼层顺排 ----
        SliverList(
          key: _centerKey,
          delegate: SliverChildBuilderDelegate(
            (context, i) {
              if (i == forwardCount) return _buildMoreRow();
              return _buildFloor(floorKeys[i]);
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
    // 遮罩永远放在 Stack 里，列表始终是第一个子节点。
    //
    // 这里以前写成「落位中返回 Stack、落位完成返回 list 本身」，两种形态的
    // 顶层类型不同。Flutter 比对到类型变了，只能把整棵子树拆掉重建，
    // Scrollable 跟着重建，滚动位置回到 0。
    //
    // 日志里的证据：
    //   21.161 落位先跳 from=0 to=496      —— 确实落到了底部
    //   22.158 异常位移 -493px pixels=3    —— 一秒后自己回到顶部
    // 中间没有任何操作，就是撤遮罩那一下干的。落位算得再准也会被抹掉，
    // 所以之前几版怎么改都「一直在页面顶部」。
    //
    // 现在顶层永远是 Stack、列表永远是同一个子节点，只增删第二层遮罩，
    // 第一个子节点原样复用，滚动位置不动。
    return Stack(
      children: [
        list,
        if (_bootstrapHiding)
          Positioned.fill(
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surface,
              child: const Center(child: CircularProgressIndicator()),
            ),
          ),
      ],
    );
  }

  /// 首帖下方那块「最佳回答」。
  ///
  /// 官网把被采纳的那层摘出来框在首帖底下，省得提问的人从十几层回复里
  /// 自己翻。这里照做：带边框的一块，显示作者、时间和正文摘要，点进去
  /// 跳到对应楼层。
  Widget _bestAnswerSlot() {
    final post = _discussion?.bestAnswerPost;
    if (post == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final author = post.author;
    // 楼层号可能为空（隐藏楼层）。提到局部非空变量，闭包里才能直接用，
    // 否则 int? 在闭包内会丢掉类型提升。
    final floor = post.number ?? 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 14),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: floor > 0 ? () => _jumpTo(floor) : null,
          child: Container(
            decoration: BoxDecoration(
              color: AppTokens.soft(AppTokens.solved, 0.07),
              borderRadius: BorderRadius.circular(12),
            ),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.check_rounded,
                      size: 15,
                      color: AppTokens.solved,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '最佳回答',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppTokens.solved,
                      ),
                    ),
                    const Spacer(),
                    if (floor > 0)
                      Text(
                        '$floor 楼',
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                if (author != null) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Text(
                        author.displayName,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        timeAgo(post.createdAt),
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 6),
                // 正文摘要：只看开头几行，整篇仍要进楼层读。
                HtmlContent(
                  html: post.contentHtml,
                  onUserLink: _openUser,
                  onFloorLink: _jumpToFloor,
                  onNeedLogin: _requireLogin,
                  onImageTap: (urls, index) => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          ImageViewerPage(urls: urls, initialIndex: index),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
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
            repliedBy: post.mentionedBy,
          ),
          // 首帖下方框一块最佳回答。官网就是在首帖底下放这么一块，
          // 点进去到被采纳的那层，不用自己翻。
          if (number == 1) _bestAnswerSlot(),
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
        // 官网在标题后打一枚小勾表示已解决（扩展里是 fas fa-check），
        // 不是文字角标。
        badges.add(const _BestAnswerTick());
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
                            builder: (_) => TagDiscussionsPage(tag: t),
                          ),
                        ),
                      ),
                  ],
                ),
              const SizedBox(height: 12),
              Text(
                _title,
                style: TextStyle(
                  // 详情页标题回原版 21/w700：22 比原版大半档，
                  // 长标题折行位置跟着变，和原版换行对不上。
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  height: 1.35,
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
