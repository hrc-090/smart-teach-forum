import 'dart:convert';
import 'dart:ui' show Color;

import 'follow_level.dart';
import 'text_format.dart';
import 'utils.dart';
import './logger.dart';

/// 安全地把动态值转为 int（缺失或非数字返回 0）。
int _int(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? 0;
  return 0;
}

/// 全局标签名称缓存（id -> 名称）。
///
/// 论坛的事件帖子（如「修改板块」）响应通常只包含标签 id、不含标签对象，
/// 因此在拉取标签列表时填充此缓存，供事件文案解析出真实中文名。
final Map<String, String> tagNameCache = {};

/// Flarum JSON:API 文档解析器。
///
/// Flarum 的响应结构为 `{ data, included }`，其中 `included` 存放被引用
/// 的资源（用户、标签、帖子等）。本类把它们按 `type:id` 建索引，方便
/// 通过 relationships 快速取到完整对象。
class ApiDocument {
  ApiDocument(this.raw);

  final Map<String, dynamic> raw;

  Map<String, dynamic>? get data => raw['data'] is Map<String, dynamic>
      ? raw['data'] as Map<String, dynamic>?
      : null;

  List<dynamic> get dataList =>
      raw['data'] is List ? (raw['data'] as List) : const [];

  Map<String, dynamic>? get links => raw['links'] is Map<String, dynamic>
      ? raw['links'] as Map<String, dynamic>?
      : null;

  /// 下一页地址（page[offset]），不存在表示没有更多。
  String? get nextUrl => links?['next'] as String?;

  /// 错误信息（Flarum 返回 { errors: [{ code, detail }] }）。
  String? get error {
    final errs = raw['errors'];
    if (errs is List && errs.isNotEmpty) {
      final first = errs.first;
      if (first is Map) {
        return first['detail']?.toString() ?? first['code']?.toString();
      }
    }
    return null;
  }

  final Map<String, Map<String, dynamic>> _included = {};

  /// 建立 included 索引。
  void indexIncluded() {
    final inc = raw['included'];
    if (inc is List) {
      for (final item in inc) {
        if (item is Map) {
          final type = item['type']?.toString();
          final id = item['id']?.toString();
          if (type != null && id != null) {
            _included['$type:$id'] = Map<String, dynamic>.from(item);
          }
        }
      }
    }
  }

  /// 根据 relationship 引用取 included 对象。
  ///
  /// 兼容两种入参：
  /// - 关系对象 `{"data": {"type":"tags","id":"1"}}`；
  /// - 裸资源标识 `{"type":"tags","id":"1"}`（如 tags 关系的 data 数组元素）。
  Map<String, dynamic>? ref(dynamic rel) {
    if (rel is! Map) return null;
    var data = rel['data'];
    if (data == null && rel['type'] != null && rel['id'] != null) {
      data = rel;
    }
    if (data is Map) {
      final type = data['type']?.toString();
      final id = data['id']?.toString();
      if (type == null || id == null) return null;
      final indexed = _included['$type:$id'];
      if (indexed != null) return indexed;
      return Map<String, dynamic>.from(data);
    }
    return null;
  }
}

/// 用户组（Flarum 原生 `groups` 关系）。
///
/// 站点用组来标记身份：管理员、站长、版主……每个组都带颜色和 FontAwesome
/// 图标，网页版拿它们画头像框、名字旁的小图标和名片上的身份标签。
class UserGroup {
  const UserGroup({
    required this.id,
    required this.name,
    required this.icon,
    this.colorValue,
  });

  factory UserGroup.fromJson(Map<String, dynamic> json, {String id = ''}) {
    final a = (json['attributes'] ?? const {}) as Map;
    return UserGroup(
      id: id.isNotEmpty ? id : (json['id']?.toString() ?? ''),
      name: (a['nameSingular'] ?? a['namePlural'] ?? a['name'] ?? '')
          .toString(),
      icon: (a['icon'] ?? '').toString(),
      colorValue: _hexColor(a['color']),
    );
  }

  final String id;
  final String name;

  /// 原始 FontAwesome class（如 `fas fa-wrench`）。
  final String icon;

  final int? colorValue;

  Color? get color => colorValue == null ? null : Color(colorValue!);

  bool get hasColor => colorValue != null;
}

/// `#B72A2A` / `#ABC` / `#AABBCCDD` → 0xAARRGGBB。
int? _hexColor(dynamic raw) {
  final v = (raw ?? '').toString().trim();
  if (!v.startsWith('#') || v.length < 4) return null;
  var hex = v.substring(1);
  if (hex.length == 3) {
    hex = hex.split('').map((c) => '$c$c').join();
  }
  if (hex.length == 6) hex = 'FF$hex';
  if (hex.length != 8) return null;
  return int.tryParse(hex, radix: 16);
}

/// 用户
class ForumUser {
  ForumUser.fromJson(Map<String, dynamic> json, [ApiDocument? doc])
      : id = json['id']?.toString() ?? '',
        attributes = (json['attributes'] ?? const {}) as Map,
        _json = json,
        _doc = doc;

  final String id;
  final Map attributes;

  /// 原始资源对象与文档，用来解析 `relationships.groups`（组信息只出现在
  /// `included` 里，不在 attributes 中）。
  final Map<String, dynamic> _json;
  final ApiDocument? _doc;

  List<UserGroup>? _groups;

  /// 当前用户所属的组。没有 include 到组时返回空列表。
  List<UserGroup> get groups {
    final cached = _groups;
    if (cached != null) return cached;
    final out = <UserGroup>[];
    final rels = _json['relationships'];
    if (rels is Map) {
      final g = rels['groups'];
      if (g is Map && g['data'] is List) {
        for (final ref in g['data'] as List) {
          if (ref is! Map) continue;
          final obj = _doc?.ref(ref);
          if (obj == null) continue;
          final attrs = obj['attributes'];
          // 隐藏组（isHidden）不对外展示。
          if (attrs is Map && attrs['isHidden'] == 1) continue;
          final group = UserGroup.fromJson(
            obj,
            id: ref['id']?.toString() ?? '',
          );
          if (group.name.isNotEmpty) out.add(group);
        }
      }
    }
    return _groups = out;
  }

  /// 主组：头像框与名片上排在最前面的那个身份。
  UserGroup? get primaryGroup => groups.isEmpty ? null : groups.first;

  String get username => (attributes['username'] ?? '').toString();
  String get displayName =>
      (attributes['displayName'] ?? attributes['username'] ?? '').toString();

  /// 头像地址，Flarum 返回的可能是相对路径。
  String? get avatarUrl => attributes['avatarUrl'] as String?;

  /// 个人主页背景图（sycho/profile-cover 扩展）。
  String? get cover => attributes['cover'] as String?;

  /// 背景图缩略图。
  String? get coverThumbnail => attributes['cover_thumbnail'] as String?;

  /// 用户名 slug（通常与 username 一致）。
  String get slug =>
      (attributes['slug'] ?? attributes['username'] ?? '').toString();

  String? get bio => attributes['bio'] as String?;
  int get discussionCount => _int(attributes['discussionCount']);
  int get commentCount => _int(attributes['commentCount']);
  int get bestAnswerCount => _int(attributes['bestAnswerCount']);
  String? get joinTime => attributes['joinTime'] as String?;
  String? get lastSeenAt => attributes['lastSeenAt'] as String?;

  /// 金钱（matteocglossario/flarum-money）。
  int get money => _int(attributes['money']);

  /// 状态签名（clarkwinkelmann/status）。
  String? get statusText => attributes['clarkwinkelmannStatusText'] as String?;
  String? get statusEmoji =>
      attributes['clarkwinkelmannStatusEmoji'] as String?;

  int get followerCount => _int(attributes['followerCount']);
  int get followingCount => _int(attributes['followingCount']);
  int? get points {
    final v = attributes['points'] ?? attributes['moneoPoints'];
    return v is num ? v.toInt() : null;
  }

  /// 站点给「站长」打的身份标记（fof/badges 的 staff badge）。
  bool get staffBadge =>
      attributes['staffBadge'] == true || attributes['staffBadge'] == 'true';

  /// 是否管理员/版主：有管理类身份组，或被站点标为 staff。
  bool get isAdmin =>
      staffBadge ||
      (attributes['isAdmin'] ?? false) == true ||
      groups.any((g) =>
          g.name.contains('管理') || g.name.contains('版主') || g.name.contains('站长'));

  /// 当前登录用户对此人的关注级别（ianm/follow-users）。
  ///
  /// 接口 `followed` 在关注后是字符串 `follow` / `lurk`，未关注为 null；
  /// 旧版布尔实现（true）按「关注」处理。
  FollowLevel get followLevel => FollowLevel.fromApi(attributes['followed']);

  /// 是否已关注（含默默关注）。
  bool get followed => followLevel != FollowLevel.unfollow;

  /// 是否可以关注此人（需登录、非本人、站点允许）。
  bool get canBeFollowed => attributes['canBeFollowed'] == true;

  /// 当前登录用户是否已屏蔽此人（ianm/ignore-users 扩展）。
  bool get ignored => (attributes['ignored'] ?? false) == true;

  /// 当前登录用户是否可以屏蔽此人（需登录且非本人）。
  bool get canBeIgnored => (attributes['canBeIgnored'] ?? false) == true;

  /// 今日是否可签到（ziven-checkin 扩展）。
  bool get canCheckin => (attributes['canCheckin'] ?? false) == true;

  /// 连续签到是否延续（昨天已签到则为 true，否则重新从 1 计数）。
  bool get canCheckinContinuous =>
      (attributes['canCheckinContinuous'] ?? false) == true;

  /// 连续签到天数。
  int get totalContinuousCheckIn => _int(attributes['totalContinuousCheckIn']);

  /// 上次签到时间。
  String? get lastCheckinTime => attributes['lastCheckinTime'] as String?;
}

/// 标签（板块）
class Tag {
  Tag.fromJson(Map<String, dynamic> json)
      : id = json['id']?.toString() ?? '',
        attributes = (json['attributes'] ?? const {}) as Map,
        parentId = _parentId(json);

  final String id;
  final Map attributes;
  final String? parentId;

  static String? _parentId(Map<String, dynamic> json) {
    final rel = json['relationships'];
    if (rel is Map) {
      final parent = rel['parent'];
      if (parent is Map) {
        final data = parent['data'];
        if (data is Map) return data['id']?.toString();
      }
    }
    return null;
  }

  String get name => (attributes['name'] ?? '').toString();
  String get slug => (attributes['slug'] ?? '').toString();
  String get description => (attributes['description'] ?? '').toString();

  /// AI 生成板块：调用方据此渲染成机器人图标，而不是文字胶囊。
  bool get isAiTag =>
      slug == 'ai-generate' || name == 'AI生成' || name == 'AI 生成';

  /// 颜色（十六进制，如 #00bfff）。
  String? get color => attributes['color'] as String?;
  String get icon => (attributes['icon'] ?? '').toString();
  int get discussionCount => _int(attributes['discussionCount']);
  bool get isChild => (attributes['isChild'] ?? false) == true;
  bool get isHidden => (attributes['isHidden'] ?? false) == true;
  String? get lastPostedAt => attributes['lastPostedAt'] as String?;

  /// 当前用户对该板块的关注状态（fof/follow-tags）。
  ///
  /// 取值 `follow` / `lurk` / `ignore` / `hide`，未关注时为 null
  /// （服务端只对登录用户返回，游客拿到的始终是 null）。
  String? get subscription => attributes['subscription'] as String?;

  /// 是否在「全部讨论」里隐藏了这个板块。
  bool get isHiding => subscription == 'hide';

  /// 复制一份并替换关注状态，用于本地更新（避免为了一个字段整页重拉）。
  ///
  /// 父标签关系必须保留：板块页是按 `parentId` 分组的，丢了它子版会消失。
  Tag copyWithSubscription(String? value) => Tag.fromJson({
        'id': id,
        'attributes': {...attributes, 'subscription': value},
        if (parentId != null)
          'relationships': {
            'parent': {
              'data': {'type': 'tags', 'id': parentId}
            }
          },
      });

  /// 将 #rrggbb 转为 Color。
  static int? parseColor(String? hex) {
    if (hex == null || hex.isEmpty) return null;
    var h = hex.replaceAll('#', '');
    if (h.length == 3) {
      h = h.split('').map((c) => '$c$c').join();
    }
    if (h.length != 6) return null;
    return int.tryParse('FF$h', radix: 16);
  }
}

/// 表情回应（fof/reactions）。
class Reaction {
  Reaction.fromJson(Map<String, dynamic> json)
      : id = json['id']?.toString() ?? '',
        attributes = (json['attributes'] ?? const {}) as Map;

  final String id;
  final Map attributes;

  /// 英文标识，如 thumbsup / laughing / heart。
  String get identifier => (attributes['identifier'] ?? '').toString();

  /// 类型（emoji 等）。
  String get type => (attributes['type'] ?? '').toString();

  bool get enabled => (attributes['enabled'] ?? false) == true;

  /// 将 identifier 映射为可显示的 Emoji。
  String get emoji {
    switch (identifier) {
      case 'thumbsup':
        return '👍';
      case 'thumbsdown':
        return '👎';
      case 'laughing':
        return '😄';
      case 'confused':
        return '😕';
      case 'heart':
        return '❤️';
      case 'tada':
        return '🎉';
      case 'cold_sweat':
        return '😅';
      case 'joy':
        return '😂';
      case 'angry':
        return '😡';
      case 'cry':
        return '😢';
      default:
        return '😀';
    }
  }
}

/// 讨论（帖子主题）
class Discussion {
  Discussion.fromJson(Map<String, dynamic> json, ApiDocument doc)
      : id = json['id']?.toString() ?? '',
        attributes = (json['attributes'] ?? const {}) as Map,
        _doc = doc,
        _json = json;

  final String id;
  final Map attributes;
  final ApiDocument _doc;
  final Map<String, dynamic> _json;

  // ---- 派生对象缓存 ----
  // Flarum 的 relationships 每次解引用都要新建对象；列表滚动时每张卡片都会
  // 反复读取 author/tags/firstPost，不缓存会造成大量瞬时对象与 GC 抖动。
  ForumUser? _author;
  bool _authorResolved = false;
  ForumUser? _lastPostedUser;
  bool _lastPostedUserResolved = false;
  Post? _firstPost;
  bool _firstPostResolved = false;
  List<Tag>? _tags;
  String? _summary;

  /// 列表摘要（去 HTML + 折叠空白），只计算一次。
  String get summary =>
      _summary ??= summarizeForCard(firstPost?.contentHtml ?? '');

  String get title => (attributes['title'] ?? '').toString();
  String get slug => (attributes['slug'] ?? '').toString();
  int get commentCount => _int(attributes['commentCount']);
  int get participantCount => _int(attributes['participantCount']);
  String? get createdAt => attributes['createdAt'] as String?;
  String? get lastPostedAt => attributes['lastPostedAt'] as String?;
  int get lastPostNumber {
    final v = attributes['lastPostNumber'];
    return v is num ? v.toInt() : 0;
  }

  /// 服务端记录的「已读到第几楼」（Flarum 的 `discussion_user.last_read_post_number`）。
  ///
  /// 只有登录用户才会下发；游客拿到的恒为 0，进度只能存在本地。
  int get lastReadPostNumber {
    final v = attributes['lastReadPostNumber'];
    return v is num ? v.toInt() : 0;
  }

  /// 服务端记录的最近阅读时刻，游客为空。
  String? get lastReadAt => attributes['lastReadAt'] as String?;

  int get views => _int(attributes['views']);
  bool get isSticky => (attributes['isSticky'] ?? false) == true;
  bool get isStickiest => (attributes['isStickiest'] ?? false) == true;
  bool get isTagSticky => (attributes['isTagSticky'] ?? false) == true;
  /// 是否有已采纳的最佳回答。
  ///
  /// 这个字段的名字有欺骗性：服务端返回的不是布尔，而是被采纳那楼的
  /// 帖子 ID（已解决时是 `"48072"` 这样的数字，未解决时是 `false`）。
  /// 旧实现直接和 `true` 比较，数字永远不等于 true，于是所有已解决的
  /// 帖子都不显示小勾，详情页也拿不到最佳回答。
  bool get hasBestAnswer {
    final v = attributes['hasBestAnswer'];
    if (v == true) return true;
    if (v is num) return v > 0;
    if (v is String) {
      final n = int.tryParse(v);
      if (n != null) return n > 0;
      return v.isNotEmpty && v != 'false';
    }
    return false;
  }

  /// 被采纳的最佳回答楼层。
  ///
  /// 需要请求时带 `include=bestAnswerPost` 才会进 `included`，否则这里
  /// 只能拿到一条没有 attributes 的引用壳，读不到内容。
  Post? get bestAnswerPost {
    final rels = _json['relationships'];
    if (rels is! Map) return null;
    final raw = _doc?.ref(rels['bestAnswerPost']);
    if (raw == null) return null;
    // 引用壳里没有 attributes，说明没 include，别当成帖子用。
    if (raw['attributes'] is! Map) return null;
    return Post.fromJson(raw, _doc!);
  }
  bool get isLocked => (attributes['isLocked'] ?? false) == true;
  bool get canReply => (attributes['canReply'] ?? false) == true;

  /// 当前用户对这个主题的关注方式（flarum-subscriptions）。
  ///
  /// `null` = 不关注，`follow` = 关注，`ignore` = 忽略。游客恒为 null，
  /// 服务端不会给游客下发该字段。
  String? get subscription {
    final v = attributes['subscription'];
    if (v == null) return null;
    final s = v.toString();
    if (s.isEmpty || s == 'not_follow') return null;
    return s;
  }

  String get shareUrl =>
      (attributes['shareUrl'] ?? '${_docUrl()}/d/$id').toString();

  String _docUrl() {
    // 从 links 或 baseUrl 推导，这里直接用站点配置。
    return 'https://forum.smart-teach.cn';
  }

  ForumUser? get author {
    if (!_authorResolved) {
      final rel = _json['relationships'];
      if (rel is Map) {
        final u = _doc.ref(rel['user']);
        if (u != null) _author = ForumUser.fromJson(u, _doc);
      }
      _authorResolved = true;
    }
    return _author;
  }

  ForumUser? get lastPostedUser {
    if (!_lastPostedUserResolved) {
      final rel = _json['relationships'];
      if (rel is Map) {
        final u = _doc.ref(rel['lastPostedUser']);
        if (u != null) _lastPostedUser = ForumUser.fromJson(u, _doc);
      }
      _lastPostedUserResolved = true;
    }
    return _lastPostedUser;
  }

  /// 首帖（用于列表页摘要）。
  Post? get firstPost {
    if (!_firstPostResolved) {
      final rel = _json['relationships'];
      if (rel is Map) {
        final p = _doc.ref(rel['firstPost']);
        if (p != null) _firstPost = Post.fromJson(p, _doc);
      }
      _firstPostResolved = true;
    }
    return _firstPost;
  }

  List<Tag> get tags {
    final cached = _tags;
    if (cached != null) return cached;
    final rel = _json['relationships'];
    final list = <Tag>[];
    if (rel is Map) {
      final tagsRel = rel['tags'];
      if (tagsRel is Map && tagsRel['data'] is List) {
        for (final t in (tagsRel['data'] as List)) {
          final full = _doc.ref(t);
          if (full == null) continue;
          final tag = Tag.fromJson(full);
          if (tag.name.isNotEmpty) {
            list.add(tag);
            continue;
          }
          // `included` 里没有这个标签对象时，ref() 只能拿到 `{type,id}`，
          // 造出来的标签没有名字——卡片上会画出一枚空白胶囊，看着就像
          // 「首页不显示板块」。这里用全局名称缓存补个名字，补不到就丢掉，
          // 免得留下看不见的占位。
          final name = tagNameCache[tag.id] ?? '';
          if (name.isEmpty) continue;
          list.add(Tag.fromJson(<String, dynamic>{
            ...full,
            'attributes': <String, dynamic>{
              ...(full['attributes'] as Map? ?? const <String, dynamic>{}),
              'name': name,
            },
          }));
        }
      }
    }
    _tags = list;
    return list;
  }
}

/// 帖子（楼层回复）
class Post {
  Post.fromJson(Map<String, dynamic> json, ApiDocument doc)
      : id = json['id']?.toString() ?? '',
        attributes = (json['attributes'] ?? const {}) as Map,
        _doc = doc,
        _json = json;

  final String id;
  final Map attributes;
  final ApiDocument _doc;
  final Map<String, dynamic> _json;

  /// `eventDescription` 的缓存。
  ///
  /// 这个 getter 在每次构建时都会被调用，而事件帖子的 `content` 常常不是
  /// 合法 JSON。原先每解析失败一次就打一整条堆栈，长列表里能刷出上百行。
  /// 缓存后只算一次，失败也只记一行摘要。
  String? _eventDescCache;
  bool _eventDescFailed = false;

  int? get number {
    final v = attributes['number'];
    return v is num ? v.toInt() : null;
  }

  String get contentHtml => (attributes['contentHtml'] ?? '').toString();

  /// 用编辑后的原文本地生成一份 Post。
  ///
  /// 仅在 `PATCH /posts/{id}` 返回 204（无响应体）时兜底：界面需要立刻把
  /// 楼层替换成新内容，不能因为服务端没回传资源就当作保存失败。
  Post copyWithContent(String raw) {
    final attrs = Map<String, dynamic>.from(attributes);
    attrs['content'] = raw;
    attrs['contentHtml'] = _plainToHtml(raw);
    attrs['editedAt'] = DateTime.now().toUtc().toIso8601String();
    final json = Map<String, dynamic>.from(_json);
    json['attributes'] = attrs;
    return Post.fromJson(json, _doc);
  }

  static String _plainToHtml(String raw) {
    String esc(String v) => v
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    final blocks = raw.split(RegExp(r'\n\s*\n'));
    return blocks
        .where((b) => b.trim().isNotEmpty)
        .map((b) => '<p>${esc(b).replaceAll('\n', '<br>')}</p>')
        .join();
  }
  String get content {
    final raw = attributes['content'];
    // 系统事件帖的 content 是对象或数组（如 {"sticky": true}），
    // 直接 toString() 会得到 `{sticky: true}` 这种缺引号的伪 JSON，
    // 下游 jsonDecode 必然失败，导致所有事件都退化成默认文案。
    // 这里统一序列化成合法 JSON。
    if (raw is Map || raw is List) return jsonEncode(raw);
    final text = raw?.toString();
    if (text != null && text.isNotEmpty) return text;
    return (attributes['contentHtml'] ?? '').toString();
  }

  /// 帖子类型：`comment` 为普通回复，其余为系统事件帖子
  /// （如 discussionTagged / discussionStickied / discussionRenamed …）。
  String get contentType => (attributes['contentType'] ?? 'comment').toString();

  /// 是否为系统事件帖子（无正文 HTML，只有结构化的 content）。
  bool get isEvent => contentType.isNotEmpty && contentType != 'comment';

  /// 是否已通过审核（flarum-approval 扩展）。被隐藏/未批准的帖子为 false，
  /// 普通用户不应看到。
  bool get isApproved => (attributes['isApproved'] ?? true) == true;

  /// 是否为空白评论（内容被清空 / 已删除后的残留）。
  ///
  /// 仅针对普通评论：正文去掉标签后为空，且不含图片/视频/iframe 等
  /// 媒体元素时判定为空白（避免误伤只发图片的楼层）。
  bool get isBlankComment {
    if (contentType != 'comment') return false;
    final h = contentHtml.trim();
    if (h.isEmpty) {
      // contentHtml 缺失时看纯 content 是否有文本。
      return content.trim().isEmpty;
    }
    final lower = h.toLowerCase();
    if (lower.contains('<img') ||
        lower.contains('<video') ||
        lower.contains('<iframe') ||
        lower.contains('<audio')) {
      return false;
    }
    final text = h
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&nbsp;', ' ')
        .trim();
    return text.isEmpty;
  }

  /// 是否应被列表隐藏（未批准或空白残留）。
  bool get isHiddenPost => !isApproved || isBlankComment;

  /// 作者用户 id（用于判断「是否为自己的帖子」）。
  String? get authorId => author?.id;

  /// 系统事件帖子引用的标签（discussionTagged 等），建立 id -> 名称映射。
  ///
  /// 优先使用全局标签缓存（事件帖子的响应通常不含标签对象），
  /// 再合并帖子自带关系（eventPostMentionsTags，若存在）。
  Map<String, String> get _eventTagNames {
    final map = <String, String>{...tagNameCache};
    final rel = _json['relationships'];
    if (rel is Map) {
      final tagsRel = rel['eventPostMentionsTags'];
      if (tagsRel is Map && tagsRel['data'] is List) {
        for (final t in (tagsRel['data'] as List)) {
          final full = _doc.ref(t);
          if (full != null) {
            final id = full['id']?.toString() ?? '';
            final attrs = full['attributes'];
            final name = attrs is Map ? (attrs['name']?.toString() ?? '') : '';
            if (id.isNotEmpty && name.isNotEmpty) map[id] = name;
          }
        }
      }
    }
    return map;
  }

  /// 系统事件帖子的可读描述（用于「系统信息」展示）。
  ///
  /// 不同 contentType 的 content 结构：
  /// - discussionTagged：`[[新增标签id], [移除标签id]]`
  /// - discussionStickied：`{"sticky": bool}`
  /// - discussionSuperStickied：`{"stickiest": bool}`
  /// - discussionRenamed：`[旧标题, 新标题]`
  /// - discussionLocked：`{"locked": bool}`
  String get eventDescription {
    final cached = _eventDescCache;
    if (cached != null) return cached;
    dynamic decoded;
    try {
      decoded = jsonDecode(content);
    } catch (e) {
      // 事件帖子的 content 不是 JSON 属于正常情况，不值得打堆栈。
      if (!_eventDescFailed) {
        _eventDescFailed = true;
        AppLogger.instance.debug(
          'models',
          '事件帖子 content 不是 JSON，按默认文案显示',
          detail: 'contentType=$contentType id=$id',
        );
      }
      decoded = null;
    }
    final text = _describeEvent(decoded);
    _eventDescCache = text;
    return text;
  }

  String _describeEvent(dynamic decoded) {

    switch (contentType) {
      case 'discussionTagged':
        final names = _eventTagNames;
        String nameFor(dynamic id) =>
            names[id?.toString() ?? ''] ?? '板块 ${id ?? ''}';
        // 站点 Flarum 的约定（flarum-tags 的 initAttrs）：
        // content[0] 是事件发生前的标签集合，content[1] 是之后的。
        // 因此「新增」= 后 - 前，「移除」= 前 - 后，不能按顺序直接对应。
        final added = <String>[];
        final removed = <String>[];
        if (decoded is List && decoded.length >= 2) {
          final before = decoded[0];
          final after = decoded[1];
          final beforeIds = <String>{
            if (before is List)
              for (final id in before) id?.toString() ?? '',
          };
          final afterIds = <String>{
            if (after is List)
              for (final id in after) id?.toString() ?? '',
          };
          for (final id in afterIds) {
            if (id.isEmpty || beforeIds.contains(id)) continue;
            final n = nameFor(id);
            if (n.isNotEmpty) added.add(n);
          }
          for (final id in beforeIds) {
            if (id.isEmpty || afterIds.contains(id)) continue;
            final n = nameFor(id);
            if (n.isNotEmpty) removed.add(n);
          }
        }
        if (added.isNotEmpty && removed.isNotEmpty) {
          return '添加了板块「${added.join('」「')}」，'
              '移除了板块「${removed.join('」「')}」';
        }
        if (added.isNotEmpty) {
          return '添加了板块「${added.join('」「')}」';
        }
        if (removed.isNotEmpty) {
          return '移除了板块「${removed.join('」「')}」';
        }
        return '调整了主题板块';
      case 'discussionStickied':
        final sticky = decoded is Map && (decoded['sticky'] == true);
        return sticky ? '置顶了该主题' : '取消了该主题的置顶';
      case 'discussionSuperStickied':
        final stickiest = decoded is Map && (decoded['stickiest'] == true);
        return stickiest ? '将该主题设为全站置顶' : '取消了该主题的全站置顶';
      case 'discussionRenamed':
        if (decoded is List && decoded.length >= 2) {
          final newTitle = decoded[1]?.toString().trim();
          if (newTitle != null && newTitle.isNotEmpty) {
            return '将标题修改为「$newTitle」';
          }
        }
        return '修改了主题标题';
      case 'discussionLocked':
        final locked = decoded is Map && (decoded['locked'] == true);
        return locked ? '锁定了该主题' : '解锁了该主题';
      default:
        return '更新了主题状态';
    }
  }

  String? get createdAt => attributes['createdAt'] as String?;
  String? get editedAt => attributes['editedAt'] as String?;
  bool? get canEdit => (attributes['canEdit'] ?? false) == true;
  bool? get canDelete => (attributes['canDelete'] ?? false) == true;

  /// 原始内容（Markdown/BBCode），不是渲染后的 HTML。
  ///
  /// Flarum 只在当前用户「有编辑权限」时下发该字段，所以它在别人的楼层上
  /// 恒为 null——正好可以用来判断编辑页能否拿到原文。
  String? get rawContent => attributes['content'] as String?;

  /// 当前用户能否举报这条回复（flarum-flags）。
  bool get canFlag => (attributes['canFlag'] ?? false) == true;

  // --- the-turk/flarum-diff：编辑历史 ---

  /// 该楼层的编辑次数（0 表示从未编辑，1 表示只有初始版本）。
  int get revisionCount => _int(attributes['revisionCount']);

  /// 当前用户是否有权查看编辑历史（未登录或权限不足时为 false）。
  bool get canViewEditHistory =>
      (attributes['canViewEditHistory'] ?? false) == true;

  /// 当前用户是否有权删除某条编辑记录（管理员）。
  bool get canDeleteEditHistory =>
      (attributes['canDeleteEditHistory'] ?? false) == true;

  // --- askvortsov/flarum-moderator-warnings：站务警告 ---

  /// 该楼层关联的站务警告。
  ///
  /// 服务端只对「作者本人」或具备 `user.viewWarnings` 权限的登录用户
  /// 输出 `warnings` 关系，因此未登录时这里恒为空 —— 天然满足
  /// 「站务警告仅登录可见」。
  List<WarningItem> get warnings {
    final rel = _json['relationships'];
    final out = <WarningItem>[];
    if (rel is Map) {
      final w = rel['warnings'];
      if (w is Map && w['data'] is List) {
        for (final ref in (w['data'] as List)) {
          final full = _doc.ref(ref);
          if (full == null) continue;
          final item = WarningItem.fromJson(full, _doc);
          if (!item.isHidden) out.add(item);
        }
      }
    }
    return out;
  }

  /// 点赞数（若站点启用 likes 扩展）。
  int? get likesCount {
    final rel = _json['relationships'];
    if (rel is Map) {
      final likes = rel['likes'];
      if (likes is Map && likes['data'] is List) {
        return (likes['data'] as List).length;
      }
    }
    return null;
  }

  /// 净赞数（fof/gamification 的 votes 字段，登录态返回字符串数字）。
  int get votes => _int(attributes['votes']);

  /// 当前用户是否已点赞。
  bool get hasUpvoted => (attributes['hasUpvoted'] ?? false) == true;

  /// 当前用户是否已踩。
  bool get hasDownvoted => (attributes['hasDownvoted'] ?? false) == true;

  /// 当前用户是否可以投票（赞/踩）。
  bool get canVote => (attributes['canVote'] ?? false) == true;

  /// 当前用户是否可以查看投票者。
  bool get canSeeVotes => (attributes['canSeeVotes'] ?? false) == true;

  /// 当前用户是否可以发表情回应（fof/reactions）。
  bool get canReact => (attributes['canReact'] ?? false) == true;

  /// 各表情的计数，如 {"1": 15, "6": 9}。
  Map<String, int> get reactionCounts {
    final v = attributes['reactionCounts'];
    if (v is! Map) return const {};
    final out = <String, int>{};
    v.forEach((k, val) => out[k.toString()] = _int(val));
    return out;
  }

  /// 当前用户所选表情的 reaction id（无则为 null）。
  String? get userReactionIdentifier =>
      attributes['userReactionIdentifier']?.toString();

  ForumUser? get author {
    final rel = _json['relationships'];
    if (rel is Map) {
      final u = _doc.ref(rel['user']);
      if (u != null) return ForumUser.fromJson(u, _doc);
    }
    return null;
  }

  /// 所属讨论（用于回复列表展示与跳转）。
  Discussion? get discussion {
    final rel = _json['relationships'];
    if (rel is Map) {
      final d = _doc.ref(rel['discussion']);
      if (d != null) return Discussion.fromJson(d, _doc);
    }
    return null;
  }

  List<Post> get mentionedBy {
    final rel = _json['relationships'];
    final list = <Post>[];
    if (rel is Map) {
      final m = rel['mentionedBy'];
      if (m is Map && m['data'] is List) {
        for (final p in (m['data'] as List)) {
          final full = _doc.ref(p);
          if (full != null) list.add(Post.fromJson(full, _doc));
        }
      }
    }
    return list;
  }
}

/// 站务警告（askvortsov/flarum-moderator-warnings）。
///
/// `public_comment` 为 HTML 片段，`private_comment` 仅管理组可见。
class WarningItem {
  WarningItem.fromJson(Map<String, dynamic> json, ApiDocument doc)
      : id = json['id']?.toString() ?? '',
        attributes = (json['attributes'] ?? const {}) as Map,
        _doc = doc,
        _json = json;

  final String id;
  final Map attributes;
  final ApiDocument _doc;
  final Map<String, dynamic> _json;

  int get strikes => _int(attributes['strikes']);

  /// 公开说明（HTML）。
  String get publicComment =>
      (attributes['public_comment'] ?? '').toString();

  /// 仅管理组可见的内部说明（普通用户为 null）。
  String? get privateComment => attributes['private_comment'] as String?;

  String? get createdAt => attributes['createdAt'] as String?;

  /// 是否已被撤销（撤销后不展示）。
  bool get isHidden => attributes['hiddenAt'] != null;

  ForumUser? get addedByUser => _refUser('addedByUser');

  ForumUser? get warnedUser => _refUser('warnedUser');

  ForumUser? _refUser(String name) {
    final rel = _json['relationships'];
    if (rel is! Map) return null;
    final full = _doc.ref(rel[name]);
    return full == null ? null : ForumUser.fromJson(full, _doc);
  }
}

/// 单条编辑记录（the-turk/flarum-diff）。
class PostRevision {
  PostRevision.fromJson(Map<String, dynamic> json, ApiDocument doc)
      : id = json['id']?.toString() ?? '',
        attributes = (json['attributes'] ?? const {}) as Map,
        _doc = doc,
        _json = json;

  final String id;
  final Map attributes;
  final ApiDocument _doc;
  final Map<String, dynamic> _json;

  /// 版本号：0 为初始内容，1..N 为第几次编辑。
  int get revision => _int(attributes['revision']);

  String? get createdAt => attributes['createdAt'] as String?;
  String? get deletedAt => attributes['deletedAt'] as String?;
  String? get rollbackedAt => attributes['rollbackedAt'] as String?;

  /// 该版本所在楼层号（部分版本会返回）。
  int? get postNumber {
    final v = attributes['postNumber'];
    return v is num ? v.toInt() : null;
  }

  /// 该版本的内容（HTML），用于预览「这一版长什么样」。
  String get previewHtml => (attributes['previewHtml'] ?? '').toString();

  /// 合并视图 diff（HTML，含增删标记）。
  String get combinedHtml => (attributes['combinedHtml'] ?? '').toString();

  /// 并排视图 diff（HTML）。
  String get sideBySideHtml =>
      (attributes['sideBySideHtml'] ?? '').toString();

  bool get isDeleted => deletedAt != null;
  bool get isRollbacked => rollbackedAt != null;

  ForumUser? get actor => _refUser('actor');
  ForumUser? get deletedUser => _refUser('deletedUser');
  ForumUser? get rollbackedUser => _refUser('rollbackedUser');

  ForumUser? _refUser(String name) {
    final rel = _json['relationships'];
    if (rel is! Map) return null;
    final full = _doc.ref(rel[name]);
    return full == null ? null : ForumUser.fromJson(full, _doc);
  }
}

/// 通知
class NotificationItem {
  NotificationItem.fromJson(Map<String, dynamic> json, ApiDocument doc)
      : id = json['id']?.toString() ?? '',
        attributes = (json['attributes'] ?? const {}) as Map,
        _doc = doc,
        _json = json;

  final String id;
  final Map attributes;
  final ApiDocument _doc;
  final Map<String, dynamic> _json;

  String get contentType => (attributes['contentType'] ?? '').toString();

  /// 通知分类，用于通知页的「回复 / 提及 / 点赞 / 回应」筛选。
  ///
  /// 不能简单用 `contains('post')` 判断回复：`postLiked`、`postMentioned`、
  /// `postReacted` 都含 `post`，会把点赞和提及混进「回复」分类里。
  ///
  /// 表情回应（`postReacted`）和点赞（`postLiked` / `vote`）是两类通知，
  /// 以前把 react 并进 like，导致「回应」全跑到「点赞」下面；这里拆开，
  /// 同时让 `vote`（赞/踩）也回到点赞分类，否则点赞标签会漏通知。
  String get kind {
    final t = contentType.toLowerCase();
    if (t.contains('mention')) return 'mention';
    if (t.contains('react')) return 'react';
    if (t.contains('like') || t.contains('vote')) return 'like';
    if (t == 'newpost' || t.contains('reply')) return 'reply';
    return 'other';
  }

  /// Flarum 通知的正文在 `content` 字段（不是 contentHtml），
  /// 且不同 contentType 下格式不同（HTML / JSON / 数字）。
  String get rawContent {
    final v = attributes['content'];
    return v == null ? '' : v.toString();
  }

  String? get createdAt => attributes['createdAt'] as String?;
  bool get isRead => (attributes['isRead'] ?? false) == true;

  Map<String, dynamic>? get _rel =>
      _json['relationships'] is Map<String, dynamic>
          ? _json['relationships'] as Map<String, dynamic>?
          : null;

  /// 触发通知的用户。
  ForumUser? get fromUser {
    final rel = _rel;
    if (rel == null) return null;
    final u = _doc.ref(rel['fromUser']);
    if (u != null) return ForumUser.fromJson(u, _doc);
    return null;
  }

  String get fromUsername => fromUser?.displayName ?? '';

  /// 被操作对象（post 或 discussion）。
  Map<String, dynamic>? get _subject {
    final rel = _rel;
    if (rel == null) return null;
    return _doc.ref(rel['subject']);
  }

  /// 通知主体的资源类型（posts / discussions / users …）。
  String? get subjectType => _subject?['type']?.toString();

  /// 通知主体的资源 id。
  String? get subjectId => _subject?['id']?.toString();

  /// 关联的讨论 id（用于点击跳转）。
  ///
  /// Flarum 的 `subject` 若是帖子，只有显式 include `subject.discussion`
  /// 时才会带上 discussion 关系；否则 relationships 里只有 links，
  /// 这也是此前「部分通知点不进去」的原因。
  String? get discussionId {
    final subj = _subject;
    if (subj == null) return null;
    if (subj['type'] == 'discussions') return subj['id']?.toString();
    if (subj['type'] == 'posts') {
      final rel = subj['relationships'];
      if (rel is Map) {
        final d = rel['discussion'];
        if (d is Map) {
          final data = d['data'];
          if (data is Map) return data['id']?.toString();
          final full = _doc.ref(d);
          if (full != null) return full['id']?.toString();
        }
      }
    }
    return null;
  }

  /// 关联的帖子楼层号（用于定位，无则 null）。
  int? get postNumber {
    final subj = _subject;
    if (subj == null || subj['type'] != 'posts') return null;
    final a = subj['attributes'];
    if (a is Map) {
      final n = a['number'];
      return n is num ? n.toInt() : null;
    }
    return null;
  }

  /// 被操作对象的内容摘要（讨论标题或帖子正文，可能是 HTML）。
  String get subjectText {
    final subj = _subject;
    if (subj == null) return '';
    final a = subj['attributes'];
    if (a is Map) {
      if (subj['type'] == 'discussions') {
        return (a['title'] ?? '').toString();
      }
      if (subj['type'] == 'posts') {
        return (a['contentHtml'] ?? a['content'] ?? '').toString();
      }
    }
    return '';
  }

  /// 表情回应时的 emoji（如 🎉），非表情类通知返回 null。
  String? get reactionEmoji {
    if (contentType != 'postReacted') return null;
    try {
      final m = jsonDecode(rawContent);
      if (m is Map) {
        final identifier = m['identifier']?.toString() ?? '';
        switch (identifier) {
          case 'thumbsup':
            return '👍';
          case 'thumbsdown':
            return '👎';
          case 'smile':
          case 'laughing':
            return '😄';
          case 'heart':
            return '❤️';
          case 'tada':
            return '🎉';
          case 'cry':
            return '😅';
        }
      }
    } catch (e, s) {
      AppLogger.instance.swallow('models', 'nameFor', e, s);
    }
    return null;
  }

  /// 动作描述（不含主语），用于拼接「昵称 + 动作」。
  String get actionText {
    switch (contentType) {
      case 'postReacted':
        return '回应了你的帖子';
      case 'vote':
        final v = int.tryParse(rawContent) ?? 0;
        if (v > 0) return '赞了你的帖子';
        if (v < 0) return '踩了你的帖子';
        return '对你的帖子投了票';
      case 'postLiked':
        return '赞了你的帖子';
      case 'postMentioned':
      case 'userMentioned':
        return '提及了你';
      case 'newPost':
        return '回复了你的讨论';
      case 'discussionRenamed':
        return '修改了讨论标题';
      case 'discussionLocked':
        return '锁定了讨论';
      case 'discussionStickied':
        return '置顶了讨论';
      default:
        return '有新动态';
    }
  }

  /// 通知类型的中文友好名（用于徽章展示）。
  String get typeLabel {
    switch (contentType) {
      case 'discussionRenamed':
        return '标题修改';
      case 'postMentioned':
      case 'userMentioned':
        return '提及';
      case 'postLiked':
      case 'vote':
        return '赞/踩';
      case 'postReacted':
        return '回应';
      case 'newPost':
        return '回复';
      case 'discussionLocked':
        return '锁定';
      case 'discussionStickied':
        return '置顶';
      default:
        return contentType;
    }
  }
}

/// 用户佩戴的徽章（v17development/flarum-badges）。
///
/// [badge] 为徽章定义，[assignment] 为 userBadges 佩戴关系。
class UserBadge {
  UserBadge({required this.badge, required this.assignment});

  final Map<String, dynamic> badge;
  final Map<String, dynamic> assignment;

  Map<String, dynamic> get _badgeAttrs =>
      (badge['attributes'] ?? const {}) as Map<String, dynamic>;

  Map<String, dynamic> get _assignmentAttrs =>
      (assignment['attributes'] ?? const {}) as Map<String, dynamic>;

  String get id => badge['id']?.toString() ?? '';
  String get name => (_badgeAttrs['name'] ?? '').toString();

  /// Font Awesome 图标类名（如 fas fa-couch）。
  String get icon => (_badgeAttrs['icon'] ?? '').toString();

  /// 徽章图片地址（可为空）。
  String? get image => _badgeAttrs['image'] as String?;

  String get description =>
      (_assignmentAttrs['description'] ?? _badgeAttrs['description'] ?? '')
          .toString();

  String? get backgroundColor => _badgeAttrs['backgroundColor'] as String?;
  String? get iconColor => _badgeAttrs['iconColor'] as String?;
  String? get labelColor => _badgeAttrs['labelColor'] as String?;
  String? get assignedAt => _assignmentAttrs['assignedAt'] as String?;
  bool get isPrimary => (_assignmentAttrs['isPrimary'] ?? false) == true;
}
