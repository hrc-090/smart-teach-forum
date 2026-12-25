import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../api_client.dart';
import '../config.dart';
import '../follow_level.dart';
import '../models.dart';
import '../tag_subscription.dart';
import '../logger.dart';

/// 分页结果。
class PageResult<T> {
  PageResult(this.items, {this.nextOffset});

  final List<T> items;
  final int? nextOffset;

  bool get hasMore => nextOffset != null;
}

/// 论坛数据服务，封装各类 Flarum API 调用。
class ForumService {
  ForumService._();

  static final ForumService instance = ForumService._();

  ApiClient get _api => ApiClient.instance;

  // ---------------------------------------------------------------------
  // 标签 / 板块
  // ---------------------------------------------------------------------

  /// 标签列表缓存。标签结构很少变化，首页、搜索、发帖和帖子页不应各自
  /// 重复请求；5 分钟内直接复用，减少弱网下的并发慢请求。
  List<Tag>? _tagsCache;
  DateTime? _tagsCacheAt;
  Future<List<Tag>>? _tagsInFlight;
  static const _tagsCacheTtl = Duration(minutes: 5);

  /// 全部标签（含父子结构）。
  ///
  /// 同一时刻的调用共享一个请求；网络失败时优先返回上次成功的数据，
  /// 只有从来没有成功加载过才把异常交给调用方。
  Future<List<Tag>> getTags({bool refresh = false}) async {
    final cached = _tagsCache;
    if (!refresh &&
        cached != null &&
        _tagsCacheAt != null &&
        DateTime.now().difference(_tagsCacheAt!) < _tagsCacheTtl) {
      return cached;
    }
    final pending = _tagsInFlight;
    if (pending != null) return pending;

    final future = _fetchTags();
    _tagsInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_tagsInFlight, future)) _tagsInFlight = null;
    }
  }

  Future<List<Tag>> _fetchTags() async {
    try {
      final doc = await _api.get('/tags');
      final list = doc.dataList
          .map((e) => Tag.fromJson(e as Map<String, dynamic>))
          .toList();
      // 填充全局标签名称缓存，供事件帖子（改板块等）解析真实中文名。
      for (final t in list) {
        if (t.name.isNotEmpty) tagNameCache[t.id] = t.name;
      }
      _tagsCache = List.unmodifiable(list);
      _tagsCacheAt = DateTime.now();
      return _tagsCache!;
    } catch (e, s) {
      AppLogger.instance.swallow('forum_service', 'unknown', e, s);
      final cached = _tagsCache;
      if (cached != null) return cached;
      rethrow;
    }
  }

  /// 测试之间清理标签缓存，避免 MockClient 的请求计数互相影响。
  @visibleForTesting
  void resetTagCacheForTest() {
    _tagsCache = null;
    _tagsCacheAt = null;
    _tagsInFlight = null;
  }

  /// 切换测试数据 / API 域名后清掉本地缓存，避免串用旧环境的数据。
  void resetCachesForEnvChange() {
    _tagsCache = null;
    _tagsCacheAt = null;
    _tagsInFlight = null;
  }

  /// 设置板块关注状态（fof/follow-tags）。
  ///
  /// 端点：`POST /api/tags/{id}/subscription`，请求体是
  /// `{"data":{"subscription":"follow"}}`（不是标准的 JSON:API attributes）。
  /// 服务端只认 follow / lurk / ignore / hide，选「不关注」时传 null，
  /// 记录会被删除。返回值带最新状态，拿不到时返回 null。
  Future<Tag?> setTagSubscription(
    String tagId,
    TagSubscription subscription,
  ) async {
    final doc = await _api.post(
      '/tags/$tagId/subscription',
      body: {
        'data': {'subscription': subscription.apiValue}
      },
    );
    final data = doc.data;
    if (data == null) return null;
    final tag = Tag.fromJson(data);
    final cached = _tagsCache;
    if (cached != null) {
      _tagsCache = List.unmodifiable(cached.map((t) => t.id == tag.id ? tag : t));
      _tagsCacheAt = DateTime.now();
    }
    return tag;
  }

  /// 将标签组织为「父标签 -> 子标签列表」。
  static Map<Tag, List<Tag>> groupTags(List<Tag> all) {
    final parents = <Tag, List<Tag>>{};
    final childrenByParent = <String, List<Tag>>{};
    for (final t in all) {
      if (t.isChild) {
        final pid = t.parentId ?? '';
        childrenByParent.putIfAbsent(pid, () => []).add(t);
      }
    }
    for (final t in all) {
      if (!t.isChild) {
        parents[t] = childrenByParent[t.id] ?? [];
      }
    }
    return parents;
  }

  // ---------------------------------------------------------------------
  // 讨论
  // ---------------------------------------------------------------------

  static const Map<String, String> _includeDiscussion = {
    'include': 'user,lastPostedUser,tags,firstPost'
  };

  /// 讨论列表。
  ///
  /// [sort] 取值：`-createdAt`（最新）、`-commentCount`（最热）、
  /// `-lastPostedAt`（最近回复）、`default`（综合）。
  /// [tagSlug] 按板块筛选（注意：Flarum 的 `filter[tag]` 使用标签 slug，而非数字 id）；
  /// [author] 按作者筛选（注意：Flarum 的 `filter[author]` 使用用户名 username，而非数字 id）；
  /// [query] 关键词搜索。
  Future<PageResult<Discussion>> getDiscussions({
    String sort = '-lastPostedAt',
    String? tagSlug,
    String? query,
    String? author,
    int offset = 0,
    int limit = AppConfig.pageSize,
  }) async {
    final q = <String, String>{
      ..._includeDiscussion,
      'sort': sort,
      'page[offset]': '$offset',
      'page[limit]': '$limit',
    };
    if (tagSlug != null) q['filter[tag]'] = tagSlug;
    if (author != null) q['filter[author]'] = author;
    if (query != null && query.trim().isNotEmpty) {
      q['filter[q]'] = query.trim();
    }
    final doc = await _api.get('/discussions', query: q);
    final items = doc.dataList
        .map((e) => Discussion.fromJson(e as Map<String, dynamic>, doc))
        .toList();
    return PageResult(items,
        nextOffset: items.length >= limit ? offset + limit : null);
  }

  /// 当前用户关注的讨论（flarum-subscriptions）。
  Future<PageResult<Discussion>> getFollowedDiscussions({
    int offset = 0,
    int limit = AppConfig.pageSize,
  }) async {
    final q = <String, String>{
      ..._includeDiscussion,
      'sort': '-lastPostedAt',
      'page[offset]': '$offset',
      'page[limit]': '$limit',
      'filter[q]': 'is:following',
    };
    final doc = await _api.get('/discussions', query: q);
    final items = doc.dataList
        .map((e) => Discussion.fromJson(e as Map<String, dynamic>, doc))
        .toList();
    return PageResult(items,
        nextOffset: items.length >= limit ? offset + limit : null);
  }

  /// 未读通知数。优先使用会话用户上的 `unreadNotificationCount`，
  /// 取不到时退化为拉一页通知自行统计未读。
  Future<int> getUnreadNotificationCount(ForumUser? user) async {
    final fromUser = user?.unreadNotificationCount;
    if (fromUser != null) return fromUser;
    final result = await getNotifications(offset: 0, limit: 50);
    return result.items.where((n) => !n.isRead).length;
  }

  /// 单个讨论详情（含首帖与标签）。
  Future<Discussion> getDiscussion(String id) async {
    final doc = await _api.get('/discussions/$id', query: {
      ..._includeDiscussion,
      'include': 'user,lastPostedUser,tags,firstPost',
    });
    return Discussion.fromJson(doc.data!, doc);
  }

  /// 把阅读进度同步到服务端，写法与论坛 Web 端完全一致。
  ///
  /// Web 端在讨论页滚动时执行 `discussion.save({lastReadPostNumber: n})`，
  /// 落到 API 上就是 `PATCH /api/discussions/{id}` 带
  /// `attributes.lastReadPostNumber`；服务端由 Flarum 的 `ReadDiscussion`
  /// 命令写进 `discussion_user.last_read_post_number`。
  ///
  /// 服务端 `UserState::read()` 只在传入值更大时才更新，所以重复提交、
  /// 乱序提交都不会把进度改小，客户端不需要做额外保护。
  Future<void> saveReadProgress(
    String discussionId,
    int lastReadPostNumber,
  ) async {
    if (lastReadPostNumber <= 0) return;
    await _api.patch('/discussions/$discussionId', body: {
      'data': {
        'type': 'discussions',
        'id': discussionId,
        'attributes': {'lastReadPostNumber': lastReadPostNumber},
      },
    });
  }

  /// 帖子列表统一 include：
  /// - `user`：作者；
  /// - `warnings.*`：askvortsov/flarum-moderator-warnings 的站务警告，
  ///   服务端只在登录且有权限时返回，未登录自然为空。
  static const String _postIncludes =
      'user,warnings,warnings.warnedUser,warnings.addedByUser';

  /// 讨论的楼层列表（按楼层号排序、分页）。
  Future<PageResult<Post>> getPosts(
    String discussionId, {
    int offset = 0,
    int limit = AppConfig.pageSize,
  }) async {
    final doc = await _api.get('/posts', query: {
      'include': _postIncludes,
      'filter[discussion]': discussionId,
      'sort': 'number',
      'page[offset]': '$offset',
      'page[limit]': '$limit',
    });
    final items = doc.dataList
        .map((e) => Post.fromJson(e as Map<String, dynamic>, doc))
        .toList();
    return PageResult(items,
        nextOffset: items.length >= limit ? offset + limit : null);
  }

  /// 以指定楼层为中心拉取一页帖子（Flarum `page[near]`）。
  ///
  /// 用于阅读进度恢复与通知定位：无需从第一页顺序翻到目标楼层。
  /// 注意 `page[near]` 不能与 sort 参数同时使用（服务端会报错）。
  Future<List<Post>> getPostsNear(
    String discussionId,
    int number, {
    int limit = 40,
  }) async {
    final doc = await _api.get('/posts', query: {
      'include': _postIncludes,
      'filter[discussion]': discussionId,
      'page[near]': '$number',
      'page[limit]': '$limit',
    });
    return doc.dataList
        .map((e) => Post.fromJson(e as Map<String, dynamic>, doc))
        .toList();
  }

  // ---------------------------------------------------------------------
  // 用户
  // ---------------------------------------------------------------------

  Future<ForumUser?> getUser(String id) async {
    try {
      // 组信息（头像框、身份标签）只在 included 里，必须显式 include。
      final doc = await _api.get(
        '/users/$id',
        query: {'include': 'groups,userBadges.badge'},
      );
      if (doc.data == null) return null;
      return ForumUser.fromJson(doc.data!, doc);
    } catch (e, s) {
      AppLogger.instance.swallow('forum_service', 'getUser', e, s);
      return null;
    }
  }

  /// 屏蔽 / 取消屏蔽某个用户（ianm/ignore-users 扩展）。
  ///
  /// 与网页端一致：`PATCH /users/{id}` 设置 `ignored` 属性。
  Future<ForumUser> setIgnoreUser(String userId, bool ignored) async {
    final doc = await _api.patch('/users/$userId', body: {
      'data': {
        'type': 'users',
        'id': userId,
        'attributes': {'ignored': ignored},
      },
    });
    return ForumUser.fromJson(doc.data!);
  }

  /// 关注 / 取消关注某个用户（fof/follow-users）。
  ///
  /// 与网页端一致：`PATCH /users/{id}` 设置 `followed` 属性。
  Future<ForumUser> setFollowUser(String userId, FollowLevel level) async {
    final doc = await _api.patch('/users/$userId', body: {
      'data': {
        'type': 'users',
        'id': userId,
        // 与网页端 `user.save({followUsers})` 一致：字段名是 followUsers，
        // 取消关注传 null 而不是 false。
        'attributes': {'followUsers': level.apiValue},
      },
    });
    return ForumUser.fromJson(doc.data ?? {'id': userId}, doc);
  }

  /// 获取当前登录用户的屏蔽用户 id 集合；未登录或请求失败返回 null。
  /// 我屏蔽的用户列表（fof/ignore-users 的 `is:ignoring` 搜索）。
  Future<PageResult<ForumUser>> getIgnoredUsers({
    int offset = 0,
    int limit = 50,
  }) async {
    final doc = await _api.get('/users', query: {
      'filter[q]': 'is:ignoring',
      'page[offset]': '$offset',
      'page[limit]': '$limit',
    });
    final items = doc.dataList
        .map((e) => ForumUser.fromJson(e as Map<String, dynamic>))
        .toList();
    return PageResult(items,
        nextOffset: items.length >= limit ? offset + limit : null);
  }

  Future<Set<String>?> getIgnoredUserIds() async {
    try {
      final sessionDoc = await _api.get('');
      final data = sessionDoc.data;
      final actor = data?['relationships']?['actor']?['data'];
      final uid = (actor is Map) ? actor['id']?.toString() : null;
      if (uid == null || uid.isEmpty) return null;

      final doc = await _api
          .get('/users/$uid', query: {'include': 'ignoredUsers'});
      final rels = doc.data?['relationships'];
      final ignoredRel = rels is Map ? rels['ignoredUsers'] : null;
      final ids = <String>{};
      if (ignoredRel is Map && ignoredRel['data'] is List) {
        for (final item in (ignoredRel['data'] as List)) {
          if (item is Map) ids.add(item['id'].toString());
        }
      }
      return ids;
    } catch (e, s) {
      AppLogger.instance.swallow('forum_service', 'setFollowUser', e, s);
      return null;
    }
  }

  // ---------------------------------------------------------------------
  // 签到（ziven-checkin 扩展）
  // ---------------------------------------------------------------------

  /// 获取当前登录用户（含签到状态等仅本人可见属性），未登录返回 null。
  Future<ForumUser?> getCurrentUser() => _api.fetchSessionUser();

  /// 执行签到。
  ///
  /// 与网页端行为一致：PATCH `/users/{id}`，将 `canCheckin` 置为 false，
  /// 并根据是否连续递推 `totalContinuousCheckIn`（连续则 +1，否则重置为 1）。
  Future<ForumUser> checkIn(
    String userId, {
    required bool continuous,
    required int currentContinuous,
  }) async {
    final next = continuous ? currentContinuous + 1 : 1;
    final doc = await _api.patch('/users/$userId', body: {
      'data': {
        'type': 'users',
        'id': userId,
        'attributes': {
          'canCheckin': false,
          'totalContinuousCheckIn': next,
        },
      },
    });
    return ForumUser.fromJson(doc.data!);
  }

  /// 更新个人资料（显示名 / 简介），返回更新后的用户。
  Future<ForumUser> updateProfile(
    String userId, {
    String? displayName,
    String? bio,
  }) async {
    final attrs = <String, dynamic>{};
    if (displayName != null) attrs['displayName'] = displayName;
    if (bio != null) attrs['bio'] = bio;
    final doc = await _api.patch('/users/$userId', body: {
      'data': {
        'type': 'users',
        'id': userId,
        'attributes': attrs,
      },
    });
    return ForumUser.fromJson(doc.data!);
  }

  /// 修改自己的密码（无需原密码，改邮箱才需要原密码）。
  Future<void> changePassword(String userId, String newPassword) async {
    await _api.patch('/users/$userId', body: {
      'data': {
        'type': 'users',
        'id': userId,
        'attributes': {'password': newPassword},
      },
    });
  }

  /// 设置状态（clarkwinkelmann/status 扩展）。
  ///
  /// 通过 `PATCH /users/{id}` 更新 `clarkwinkelmannStatusEmoji` 与
  /// `clarkwinkelmannStatusText`。传 null 或空字符串表示清除该字段。
  Future<ForumUser> updateStatus(
    String userId, {
    String? emoji,
    String? text,
  }) async {
    final doc = await _api.patch('/users/$userId', body: {
      'data': {
        'type': 'users',
        'id': userId,
        'attributes': {
          'clarkwinkelmannStatusEmoji':
              (emoji == null || emoji.isEmpty) ? null : emoji,
          'clarkwinkelmannStatusText':
              (text == null || text.isEmpty) ? null : text,
        },
      },
    });
    return ForumUser.fromJson(doc.data!);
  }

  /// 上传头像（Flarum 核心端点 `POST /users/{id}/avatar`，字段 `avatar`）。
  Future<ForumUser> uploadAvatar(
    String userId,
    String filename,
    List<int> bytes,
  ) {
    return _uploadUserMedia('/users/$userId/avatar', 'avatar', filename, bytes);
  }

  /// 上传背景图（sycho/profile-cover 端点 `POST /users/{id}/cover`，字段 `cover`）。
  Future<ForumUser> uploadCover(
    String userId,
    String filename,
    List<int> bytes,
  ) {
    return _uploadUserMedia('/users/$userId/cover', 'cover', filename, bytes);
  }

  /// 删除背景图（`DELETE /users/{id}/cover`）。
  Future<void> deleteCover(String userId) async {
    await _api.delete('/users/$userId/cover');
  }

  /// 删除头像（`DELETE /users/{id}/avatar`）。
  Future<void> deleteAvatar(String userId) async {
    await _api.delete('/users/$userId/avatar');
  }

  /// 通用用户媒体上传（头像 / 背景图），返回更新后的用户对象。
  Future<ForumUser> _uploadUserMedia(
    String path,
    String field,
    String filename,
    List<int> bytes,
  ) async {
    if (_api.testDataMode) {
      final id = path.split('/').length > 2 ? path.split('/')[2] : '';
      return ForumUser.fromJson(<String, dynamic>{
        'id': id,
        'attributes': <String, dynamic>{},
      });
    }
    final req = http.MultipartRequest(
      'POST',
      Uri.parse('${AppConfig.apiUrl}$path'),
    );
    _api.authHeaders.forEach((k, v) => req.headers[k] = v);
    req.files.add(http.MultipartFile.fromBytes(
      field,
      bytes,
      filename: filename,
      contentType: _mediaTypeFor(filename),
    ));

    final streamed = await req.send().timeout(const Duration(seconds: 60));
    final res = await http.Response.fromStream(streamed);

    if (res.statusCode >= 400) {
      String msg = '上传失败（HTTP ${res.statusCode}）';
      try {
        final json =
            jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final errs = json['errors'];
        if (errs is List && errs.isNotEmpty && errs.first is Map) {
          final detail = (errs.first as Map)['detail']?.toString();
          if (detail != null && detail.isNotEmpty) msg = detail;
        }
      } catch (e, s) {
        AppLogger.instance.swallow('forum_service', '_uploadUserMedia', e, s);
      }
      throw ApiException(msg, statusCode: res.statusCode);
    }

    try {
      final json =
          jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final doc = ApiDocument(json);
      doc.indexIncluded();
      if (doc.data != null) return ForumUser.fromJson(doc.data!);
    } catch (e, s) {
      AppLogger.instance.swallow('forum_service', '_uploadUserMedia', e, s);
      }
    throw ApiException('上传成功但返回数据异常');
  }

  /// 按用户名（slug）查找用户，用于 @提及 跳转。
  ///
  /// 论坛对游客关闭了用户搜索，登录后也可能无权限，因此失败返回 null，
  /// 由调用方决定是否降级为浏览器打开。
  Future<ForumUser?> getUserByUsername(String username) async {
    try {
      final doc = await _api.get('/users', query: {'filter[q]': username});
      for (final item in doc.dataList) {
        if (item is! Map) continue;
        final u = ForumUser.fromJson(item as Map<String, dynamic>);
        final n = username.toLowerCase();
        if (u.username.toLowerCase() == n || u.slug.toLowerCase() == n) {
          return u;
        }
      }
      if (doc.dataList.isNotEmpty) {
        return ForumUser.fromJson(doc.dataList.first as Map<String, dynamic>);
      }
    } catch (e, s) {
      AppLogger.instance.swallow('forum_service', 'getUserByUsername', e, s);
      // ignore
    }
    return null;
  }

  /// 用户主页的分类帖子列表。
  ///
  /// - [author]：按作者（用户名）筛选，用于「主题 / 回复」；
  /// - [mentionedUserId]：按被提及用户 id 筛选，用于「被提及」；
  /// - [votedUserId]：按投票用户 id 筛选，用于「投票」；
  /// - [commentsOnly]：只返回楼层回复（排除首帖）。
  Future<PageResult<Post>> getUserPosts({
    String? author,
    String? mentionedUserId,
    String? votedUserId,
    bool commentsOnly = false,
    int offset = 0,
    int limit = AppConfig.pageSize,
  }) async {
    final q = <String, String>{
      'include': 'discussion,user',
      'sort': '-createdAt',
      'page[offset]': '$offset',
      'page[limit]': '$limit',
    };
    if (author != null && author.isNotEmpty) q['filter[author]'] = author;
    if (mentionedUserId != null && mentionedUserId.isNotEmpty) {
      q['filter[mentioned]'] = mentionedUserId;
    }
    if (votedUserId != null && votedUserId.isNotEmpty) {
      q['filter[voted]'] = votedUserId;
    }
    if (commentsOnly) q['filter[type]'] = 'comment';

    final doc = await _api.get('/posts', query: q);
    final items = doc.dataList
        .map((e) => Post.fromJson(e as Map<String, dynamic>, doc))
        .toList();
    return PageResult(items,
        nextOffset: items.length >= limit ? offset + limit : null);
  }

  /// 单个帖子（用于渲染楼层引用时获取被引用内容）。
  Future<Post?> getPost(String id) async {
    try {
      final doc =
          await _api.get('/posts/$id', query: {'include': 'user,discussion'});
      if (doc.data == null) return null;
      return Post.fromJson(doc.data!, doc);
    } catch (e, s) {
      AppLogger.instance.swallow('forum_service', 'getPost', e, s);
      return null;
    }
  }

  // ---------------------------------------------------------------------
  // 帖子：编辑记录 / 删除
  // ---------------------------------------------------------------------

  /// 某个楼层的编辑记录（the-turk/flarum-diff）。
  ///
  /// 端点：`GET /api/diff?id={postId}`，服务端要求 `viewEditHistory`
  /// 权限（帖子上的 `canViewEditHistory`），默认按 revision 倒序。
  /// 返回按版本号从新到旧排列。
  ///
  /// 不同版本的扩展对分页参数支持略有差异，这里按「带分页 → 不带」
  /// 逐级降级，避免某一版扩展返回 400 就完全看不到记录。
  Future<List<PostRevision>> getEditHistory(
    String postId, {
    int offset = 0,
    int limit = 20,
  }) async {
    final base = <String, String>{'id': postId};
    final attempts = <Map<String, String>>[
      {...base, 'page[offset]': '$offset', 'page[limit]': '$limit'},
      base,
    ];

    ApiDocument? doc;
    Object? lastError;
    for (final q in attempts) {
      try {
        doc = await _api.get('/diff', query: q);
        break;
      } catch (e) {
        lastError = e;
        // 只有参数类错误（400）才降级；403/401 等直接抛出，
        // 让页面显示「没有权限」而不是重复请求。
        final code = e is ApiException ? e.statusCode : null;
        if (code != 400) rethrow;
      }
    }
    if (doc == null) throw lastError!;
    final result = doc;
    return result.dataList
        .map((e) => PostRevision.fromJson(e as Map<String, dynamic>, result))
        .toList();
  }

  /// 删除帖子（软删除，服务端按 `canDelete` 校验）。
  Future<void> deletePost(String postId) async {
    await _api.delete('/posts/$postId');
  }

  /// 用户的徽章列表（含徽章定义与佩戴信息）。
  Future<List<UserBadge>> getUserBadges(String userId) async {
    try {
      final doc = await _api
          .get('/users/$userId', query: {'include': 'userBadges.badge'});
      final rels = doc.data?['relationships'];
      final userBadgesRel = rels is Map ? rels['userBadges'] : null;
      final ids = <String>[];
      if (userBadgesRel is Map && userBadgesRel['data'] is List) {
        for (final item in (userBadgesRel['data'] as List)) {
          if (item is Map) ids.add(item['id'].toString());
        }
      }

      final included = doc.raw['included'];
      final badgesById = <String, Map<String, dynamic>>{};
      final userBadgesById = <String, Map<String, dynamic>>{};
      if (included is List) {
        for (final item in included) {
          if (item is! Map) continue;
          final type = item['type'].toString();
          final id = item['id'].toString();
          if (type == 'badges') {
            badgesById[id] = Map<String, dynamic>.from(item);
          } else if (type == 'userBadges') {
            userBadgesById[id] = Map<String, dynamic>.from(item);
          }
        }
      }

      final result = <UserBadge>[];
      for (final ubId in ids) {
        final ub = userBadgesById[ubId];
        if (ub == null) continue;
        final ubRels = ub['relationships'];
        String? badgeId;
        if (ubRels is Map) {
          final badgeRel = ubRels['badge'];
          if (badgeRel is Map) {
            final badgeData = badgeRel['data'];
            if (badgeData is Map) {
              badgeId = badgeData['id']?.toString();
            }
          }
        }
        final badge = badgeId == null ? null : badgesById[badgeId];
        if (badge != null) {
          result.add(UserBadge(badge: badge, assignment: ub));
        }
      }
      return result;
    } catch (e, s) {
      AppLogger.instance.swallow('forum_service', 'deletePost', e, s);
      return const [];
    }
  }

  // ---------------------------------------------------------------------
  // 赞/踩（fof/gamification）与表情回应（fof/reactions）
  // ---------------------------------------------------------------------

  /// 表情回应列表。
  Future<List<Reaction>> getReactions() async {
    final doc = await _api.get('/reactions');
    return doc.dataList
        .map((e) => Reaction.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 赞 / 踩投票。
  ///
  /// fof/gamification 的投票 API：`PATCH /posts/{id}`，attributes 为
  /// `[upvote, downvote, "vote"]` 数组；取消时两者都为 false。
  Future<Post> vote(
    String postId, {
    required bool upvote,
    required bool downvote,
  }) async {
    final doc = await _api.patch('/posts/$postId', body: {
      'data': {
        'type': 'posts',
        'id': postId,
        'attributes': [upvote, downvote, 'vote'],
      },
    });
    return Post.fromJson(doc.data!, doc);
  }

  /// 发表情回应；[reactionId] 为 null 表示取消当前回应。
  Future<Post> react(String postId, String? reactionId) async {
    final doc = await _api.patch('/posts/$postId', body: {
      'data': {
        'type': 'posts',
        'id': postId,
        'attributes': {'reaction': reactionId},
      },
    });
    return Post.fromJson(doc.data!, doc);
  }

  // ---------------------------------------------------------------------
  // 通知
  // ---------------------------------------------------------------------

  Future<PageResult<NotificationItem>> getNotifications({
    int offset = 0,
    int limit = AppConfig.pageSize,
  }) async {
    final doc = await _api.get('/notifications', query: {
      'page[offset]': '$offset',
      'page[limit]': '$limit',
      'include': 'fromUser,subject,subject.discussion',
    });
    final items = doc.dataList
        .map((e) => NotificationItem.fromJson(e as Map<String, dynamic>, doc))
        .toList();
    return PageResult(items,
        nextOffset: items.length >= limit ? offset + limit : null);
  }

  /// 标记全部通知已读（Flarum 端点为 `POST /notifications/read`）。
  Future<void> markAllNotificationsRead() async {
    await _api.post('/notifications/read');
  }

  /// 标记单条通知已读（Flarum 通过 `PATCH /notifications/{id}` 设置 isRead）。
  Future<void> markNotificationRead(String id) async {
    await _api.patch('/notifications/$id', body: {
      'data': {
        'type': 'notifications',
        'id': id,
        'attributes': {'isRead': true},
      },
    });
  }

  // ---------------------------------------------------------------------
  // 发帖 / 回帖
  // ---------------------------------------------------------------------

  /// 发布新讨论。
  Future<Discussion> createDiscussion({
    required String title,
    required String content,
    required List<String> tagIds,
  }) async {
    final doc = await _api.post('/discussions', body: {
      'data': {
        'type': 'discussions',
        'attributes': {'title': title, 'content': content},
        'relationships': {
          'tags': {
            'data': [
              for (final id in tagIds) {'type': 'tags', 'id': id},
            ],
          },
        },
      },
    });
    return Discussion.fromJson(doc.data!, doc);
  }

  /// 回帖。
  Future<Post> createPost({
    required String discussionId,
    required String content,
  }) async {
    final doc = await _api.post('/posts', body: {
      'data': {
        'type': 'posts',
        'attributes': {'content': content},
        'relationships': {
          'discussion': {
            'data': {'type': 'discussions', 'id': discussionId},
          },
        },
      },
    });
    return Post.fromJson(doc.data!, doc);
  }

  /// 编辑已有回复（Flarum 核心的 `PATCH /api/posts/{id}`）。
  ///
  /// `content` 是原始 Markdown/BBCode，不是 HTML——服务端会用编辑器规则
  /// 重新解析。只有作者本人或有编辑权限的人能调通。
  Future<Post?> updatePost(String postId, String content) async {
    try {
      final doc = await _api.patch(
        '/posts/$postId',
        query: {'include': 'user'},
        body: {
          'data': {
            'type': 'posts',
            'id': postId,
            'attributes': {'content': content},
          },
        },
      );
      // 部分扩展/审核流程会返回 204（成功但无响应体）。此时 doc.data 为
      // null，直接 `doc.data!` 会抛异常，界面就把「已保存」误报成失败。
      // 返回 null 交给调用方用本地内容兜底。
      final data = doc.data;
      if (data == null) return null;
      return Post.fromJson(data, doc);
    } catch (e) {
      // PATCH 抛错不代表没保存：服务端可能已经落库，只是响应超时、连接
      // 被代理掐断，或返回体不完整。回查一次，只要线上内容已经是新值，
      // 就按成功返回，避免「提示保存失败、重新进帖子却发现改好了」。
      final latest = await getPost(postId);
      if (latest != null && latest.content.trim() == content.trim()) {
        return latest;
      }
      rethrow;
    }
  }

  /// 设置对某个主题的关注方式（flarum-subscriptions）。
  ///
  /// 与 Web 端一致：`discussion.save({subscription})` →
  /// `PATCH /api/discussions/{id}`。取值 `null`（不关注）/ `follow` / `ignore`。
  Future<Discussion> setDiscussionSubscription(
    String discussionId,
    String? subscription,
  ) async {
    final doc = await _api.patch('/discussions/$discussionId', body: {
      'data': {
        'type': 'discussions',
        'id': discussionId,
        'attributes': {'subscription': subscription},
      },
    });
    return Discussion.fromJson(doc.data!, doc);
  }

  /// 举报一条回复（flarum-flags）。
  ///
  /// Web 端是 `store.createRecord('flags').save({reason, reasonDetail,
  /// relationships: {post}})`，落到接口就是 `POST /api/flags`。
  Future<void> flagPost(
    String postId, {
    String? reason,
    String? reasonDetail,
  }) async {
    await _api.post('/flags', body: {
      'data': {
        'type': 'flags',
        'attributes': {
          if (reason != null) 'reason': reason,
          if (reasonDetail != null && reasonDetail.isNotEmpty)
            'reasonDetail': reasonDetail,
        },
        'relationships': {
          'post': {
            'data': {'type': 'posts', 'id': postId},
          },
        },
      },
    });
  }

  // ---------------------------------------------------------------------
  // 图片上传（foF Upload 扩展）
  // ---------------------------------------------------------------------

  /// 上传图片，返回可直接插入 markdown 的 URL。
  Future<String> uploadImage(
    String filename,
    List<int> bytes,
  ) async {
    if (_api.testDataMode) {
      return 'https://stcn.tjhzzc.cn/assets/files/test-data-image.png';
    }
    final req = http.MultipartRequest(
      'POST',
      Uri.parse('${AppConfig.apiUrl}/fof/upload'),
    );
    // 携带会话 Cookie + CSRF Token（fof/upload 必须校验 CSRF，否则返回 400）。
    _api.authHeaders.forEach((k, v) => req.headers[k] = v);

    // 注意：fof/upload 的字段名是 `files[]`（带数组括号），服务端通过
    // `files` 键读取上传文件。用 `file` 会导致服务端收不到文件，
    // 返回「no_files_made_it_to_upload / 请上传小于 xx kb 的文件」。
    req.files.add(http.MultipartFile.fromBytes(
      'files[]',
      bytes,
      filename: filename,
      contentType: _mediaTypeFor(filename),
    ));

    final streamed = await req.send().timeout(const Duration(seconds: 60));
    final res = await http.Response.fromStream(streamed);

    if (res.statusCode >= 400) {
      String msg = '图片上传失败（HTTP ${res.statusCode}）';
      try {
        final json =
            jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final errs = json['errors'];
        if (errs is List && errs.isNotEmpty && errs.first is Map) {
          final first = errs.first as Map;
          final code = first['code']?.toString();
          final detail = first['detail']?.toString();
          if (detail != null && detail.isNotEmpty) {
            msg = '图片上传失败：$detail';
            // 提示文件过大时给出明确的体积说明。
            final source = first['source']?.toString();
            final params = first['parameters'];
            if (source == 'fof-upload' && params is Map) {
              final max = params['max']?.toString();
              if (max != null && max.isNotEmpty) {
                msg = '图片过大：请上传小于 $max KB 的图片';
              }
            }
          } else if (code != null && code.isNotEmpty) {
            msg = '图片上传失败：$code';
          }
        }
      } catch (e, s) {
        AppLogger.instance.swallow('forum_service', 'uploadImage', e, s);
      }
      throw ApiException(msg, statusCode: res.statusCode);
    }

    // fof/upload 返回 JSON:API 列表风格：
    // {"data":[{"type":"files","id":"...","attributes":{"url":"..."}}]}
    // 兼容旧版单对象 {"data":{"attributes":{"url":"..."}}} 与 {"link":"..."}。
    String? url;
    try {
      final json =
          jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final data = json['data'];
      if (data is List && data.isNotEmpty) {
        final first = data.first;
        if (first is Map) {
          final attrs = first['attributes'];
          if (attrs is Map) {
            url = attrs['url']?.toString();
            url ??= attrs['path']?.toString();
          }
        }
      } else if (data is Map) {
        final attrs = data['attributes'];
        if (attrs is Map) {
          url = attrs['url']?.toString();
          url ??= attrs['path']?.toString();
        }
      }
      url ??= json['link']?.toString();
    } catch (e, s) {
      AppLogger.instance.swallow('forum_service', 'uploadImage', e, s);
      }
    if (url == null || url.isEmpty) {
      throw ApiException('图片上传成功但未返回地址');
    }
    return url;
  }

  /// 根据文件名推断 MIME 类型，供上传 multipart 使用。
  static MediaType _mediaTypeFor(String filename) {
    final lower = filename.toLowerCase();
    if (lower.endsWith('.png')) return MediaType('image', 'png');
    if (lower.endsWith('.gif')) return MediaType('image', 'gif');
    if (lower.endsWith('.webp')) return MediaType('image', 'webp');
    if (lower.endsWith('.bmp')) return MediaType('image', 'bmp');
    return MediaType('image', 'jpeg');
  }

}
