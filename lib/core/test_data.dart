import 'dart:convert';

import 'package:http/http.dart' as http;

/// 本地测试数据源（开发者模式 -> 测试数据模式）。
///
/// 开启后 [ApiClient] 的网络层会切到 MockClient，由这里直接返回一套
/// 与 Flarum JSON:API 结构一致的本地数据，不请求论坛服务器。
/// 数据覆盖首页讨论、板块、帖子楼层、用户主页、通知与常见写操作，
/// 并且带有 IP 属地字段，便于离线验证界面。
class TestData {
  TestData._() {
    _seed();
  }

  static final TestData instance = TestData._();

  static const List<Map<String, dynamic>> _groups = [
    {
      'type': 'groups',
      'id': '1',
      'attributes': {
        'nameSingular': '管理员',
        'namePlural': '管理员',
        'color': '#B72A2A',
        'icon': 'fas fa-wrench',
        'isHidden': 0,
      },
    },
    {
      'type': 'groups',
      'id': '2',
      'attributes': {
        'nameSingular': '版主',
        'namePlural': '版主',
        'color': '#1068AF',
        'icon': 'fas fa-shield-halved',
        'isHidden': 0,
      },
    },
    {
      'type': 'groups',
      'id': '3',
      'attributes': {
        'nameSingular': '成员',
        'namePlural': '成员',
        'color': '#26A03D',
        'icon': 'fas fa-user',
        'isHidden': 0,
      },
    },
  ];

  final List<Map<String, dynamic>> _users = [];
  final List<Map<String, dynamic>> _tags = [];
  final List<Map<String, dynamic>> _discussions = [];
  final List<Map<String, dynamic>> _posts = [];
  final List<Map<String, dynamic>> _notifications = [];

  int _nextDiscussionId = 1000;
  int _nextPostId = 1001;

  String _iso(Duration ago) =>
      DateTime.now().toUtc().subtract(ago).toIso8601String();

  void _seed() {
    _users.addAll([
      {
        'type': 'users',
        'id': '1',
        'attributes': {
          'username': 'linxiaozhi',
          'displayName': '林小智',
          'avatarUrl': '',
          'slug': 'linxiaozhi',
          'bio': '测试数据里的管理员账号',
          'discussionCount': 1,
          'commentCount': 2,
          'bestAnswerCount': 1,
          'followerCount': 12,
          'followingCount': 3,
          'points': 268,
          'money': 128,
          'joinTime': _iso(const Duration(days: 420)),
          'lastSeenAt': _iso(const Duration(minutes: 8)),
          'staffBadge': 'true',
          'canCheckin': true,
          'canCheckinContinuous': true,
          'totalContinuousCheckIn': 3,
          'lastCheckinTime': _iso(const Duration(days: 1)),
          'unreadNotificationCount': 2,
          'canBeFollowed': true,
          'canBeIgnored': false,
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'JS',
          },
        },
        'relationships': {
          'groups': {
            'data': [
              {'type': 'groups', 'id': '1'},
              {'type': 'groups', 'id': '3'},
            ],
          },
        },
      },
      {
        'type': 'users',
        'id': '2',
        'attributes': {
          'username': 'teacherchen',
          'displayName': '陈老师',
          'avatarUrl': '',
          'slug': 'teacherchen',
          'bio': '信息技术老师，负责校园电教维护。',
          'discussionCount': 1,
          'commentCount': 3,
          'followerCount': 25,
          'followingCount': 6,
          'points': 512,
          'money': 260,
          'joinTime': _iso(const Duration(days: 380)),
          'lastSeenAt': _iso(const Duration(hours: 2)),
          'canBeFollowed': true,
          'canBeIgnored': false,
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'BJ',
          },
        },
        'relationships': {
          'groups': {
            'data': [
              {'type': 'groups', 'id': '2'},
              {'type': 'groups', 'id': '3'},
            ],
          },
        },
      },
      {
        'type': 'users',
        'id': '3',
        'attributes': {
          'username': 'testuser',
          'displayName': '测试同学',
          'avatarUrl': '',
          'slug': 'testuser',
          'bio': '正在折腾班级大屏。',
          'discussionCount': 1,
          'commentCount': 2,
          'followerCount': 5,
          'followingCount': 2,
          'points': 96,
          'money': 42,
          'joinTime': _iso(const Duration(days: 90)),
          'lastSeenAt': _iso(const Duration(minutes: 30)),
          'canBeFollowed': true,
          'canBeIgnored': false,
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'GD',
          },
        },
        'relationships': {
          'groups': {
            'data': [
              {'type': 'groups', 'id': '3'},
            ],
          },
        },
      },
      {
        'type': 'users',
        'id': '4',
        'attributes': {
          'username': 'overseas',
          'displayName': '海外测试用户',
          'avatarUrl': '',
          'slug': 'overseas',
          'bio': '来自韩国的测试账号。',
          'discussionCount': 1,
          'commentCount': 1,
          'followerCount': 2,
          'followingCount': 1,
          'points': 18,
          'money': 0,
          'joinTime': _iso(const Duration(days: 15)),
          'lastSeenAt': _iso(const Duration(hours: 5)),
          'canBeFollowed': true,
          'canBeIgnored': false,
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'KR',
          },
        },
        'relationships': {
          'groups': {
            'data': [
              {'type': 'groups', 'id': '3'},
            ],
          },
        },
      },
    ]);

    _tags.addAll([
      {
        'type': 'tags',
        'id': '1',
        'attributes': {
          'name': '公告',
          'slug': 'announcement',
          'description': '站点公告与使用说明',
          'color': '#1068AF',
          'icon': 'fas fa-bullhorn',
          'discussionCount': 1,
          'isChild': false,
          'isHidden': false,
          'position': 1,
        },
      },
      {
        'type': 'tags',
        'id': '2',
        'attributes': {
          'name': '技术分享',
          'slug': 'tech-stacks',
          'description': '技术经验与工具分享',
          'color': '#26A03D',
          'icon': 'fas fa-person-chalkboard',
          'discussionCount': 2,
          'isChild': false,
          'isHidden': false,
          'position': 2,
        },
      },
      {
        'type': 'tags',
        'id': '3',
        'attributes': {
          'name': '问题求助',
          'slug': 'faq-section',
          'description': '遇到问题来这里提问',
          'color': '#F59E0B',
          'icon': 'fas fa-question',
          'discussionCount': 1,
          'isChild': true,
          'isHidden': false,
          'position': 3,
        },
        'relationships': {
          'parent': {
            'data': {'type': 'tags', 'id': '2'},
          },
        },
      },
      {
        'type': 'tags',
        'id': '4',
        'attributes': {
          'name': '日常交流',
          'slug': 'chat',
          'description': '灌水与日常闲聊',
          'color': '#8B5CF6',
          'icon': 'fas fa-comments',
          'discussionCount': 1,
          'isChild': false,
          'isHidden': false,
          'position': 4,
        },
      },
    ]);

    _addDiscussion(
      id: '101',
      title: '欢迎使用智教联盟论坛客户端（本地测试数据）',
      authorId: '1',
      tagIds: ['1'],
      createdAt: _iso(const Duration(hours: 6)),
      lastPostedAt: _iso(const Duration(minutes: 20)),
      views: 128,
      sticky: true,
      subscription: 'follow',
      posts: [
        {
          'authorId': '1',
          'content':
              '<p>这是一条<strong>本地测试数据</strong>，不会请求论坛服务器。</p>'
              '<p>在「关于」页连续点击应用图标 7 次即可进入开发者模式，开启测试数据模式。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'JS',
          },
          'createdAt': _iso(const Duration(hours: 6)),
        },
        {
          'authorId': '2',
          'content': '<p>收到，界面上的 IP 属地也能正常显示。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'BJ',
          },
          'createdAt': _iso(const Duration(hours: 4)),
        },
        {
          'authorId': '3',
          'content': '<p>测试数据模式真好用，离线也能看帖。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'GD',
          },
          'createdAt': _iso(const Duration(hours: 1)),
        },
        {
          'authorId': '4',
          'content': '<p>I am testing from Korea. 这条回复的 IP 属地应显示为韩国。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'KR',
          },
          'createdAt': _iso(const Duration(minutes: 20)),
        },
      ],
    );

    _addDiscussion(
      id: '102',
      title: '如何在教室里稳定部署 ClassIsland？',
      authorId: '2',
      tagIds: ['2', '3'],
      createdAt: _iso(const Duration(days: 1, hours: 3)),
      lastPostedAt: _iso(const Duration(hours: 3)),
      views: 86,
      subscription: 'follow',
      posts: [
        {
          'authorId': '2',
          'content':
              '<p>最近准备在班级大屏上部署课表软件，想请教一下大家有哪些需要注意的地方？</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'BJ',
          },
          'createdAt': _iso(const Duration(days: 1, hours: 3)),
        },
        {
          'authorId': '1',
          'content': '<p>建议关闭自动更新，固定一个稳定版本，并做好开机自启。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'JS',
          },
          'createdAt': _iso(const Duration(hours: 20)),
        },
        {
          'authorId': '3',
          'content': '<p>可以用计划任务定时拉起，遇到异常自动重启。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'GD',
          },
          'createdAt': _iso(const Duration(hours: 3)),
        },
      ],
    );

    _addDiscussion(
      id: '103',
      title: '分享一个自动整理课表的脚本',
      authorId: '3',
      tagIds: ['2'],
      createdAt: _iso(const Duration(days: 2)),
      lastPostedAt: _iso(const Duration(days: 2)),
      views: 54,
      posts: [
        {
          'authorId': '3',
          'content':
              '<p>用 Python 把教务系统导出的 Excel 转成 ClassIsland 的配置，代码已开源。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'GD',
          },
          'createdAt': _iso(const Duration(days: 2)),
        },
        {
          'authorId': '2',
          'content': '<p>感谢分享，回头试试。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'BJ',
          },
          'createdAt': _iso(const Duration(days: 2)),
        },
      ],
    );

    _addDiscussion(
      id: '104',
      title: '大家平时用什么笔记软件？',
      authorId: '4',
      tagIds: ['4'],
      createdAt: _iso(const Duration(days: 3)),
      lastPostedAt: _iso(const Duration(days: 3)),
      views: 37,
      posts: [
        {
          'authorId': '4',
          'content': '<p>想找一个支持手写和 Markdown 的笔记软件，求推荐。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'KR',
          },
          'createdAt': _iso(const Duration(days: 3)),
        },
        {
          'authorId': '1',
          'content': '<p>我平时用 Obsidian，插件生态比较丰富。</p>',
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'JS',
          },
          'createdAt': _iso(const Duration(days: 3)),
        },
      ],
    );

    _notifications.addAll([
      {
        'type': 'notifications',
        'id': '1',
        'attributes': {
          'contentType': 'newPost',
          'content': '',
          'createdAt': _iso(const Duration(minutes: 25)),
          'isRead': false,
        },
        'relationships': {
          'fromUser': {
            'data': {'type': 'users', 'id': '2'},
          },
          'subject': {
            'data': {'type': 'posts', 'id': '1002'},
          },
        },
      },
      {
        'type': 'notifications',
        'id': '2',
        'attributes': {
          'contentType': 'postLiked',
          'content': '',
          'createdAt': _iso(const Duration(hours: 2)),
          'isRead': false,
        },
        'relationships': {
          'fromUser': {
            'data': {'type': 'users', 'id': '3'},
          },
          'subject': {
            'data': {'type': 'posts', 'id': '1001'},
          },
        },
      },
    ]);
  }

  void _addDiscussion({
    required String id,
    required String title,
    required String authorId,
    required List<String> tagIds,
    required String createdAt,
    required String lastPostedAt,
    required int views,
    required List<Map<String, dynamic>> posts,
    bool sticky = false,
    String? subscription,
  }) {
    String? firstPostId;
    String lastPostedUser = authorId;
    for (var i = 0; i < posts.length; i++) {
      final p = posts[i];
      final pid = '${_nextPostId++}';
      if (i == 0) firstPostId = pid;
      lastPostedUser = p['authorId'] as String;
      _posts.add({
        'type': 'posts',
        'id': pid,
        'attributes': {
          'number': i + 1,
          'contentType': 'comment',
          'contentHtml': p['content'],
          'createdAt': p['createdAt'],
          'canEdit': true,
          'canDelete': true,
          'canFlag': true,
          'canVote': true,
          'canReact': true,
          'isApproved': true,
          'votes': i == 0 ? 2 : 0,
          'hasUpvoted': false,
          'hasDownvoted': false,
          'reactionCounts': <String, int>{},
          'revisionCount': 0,
          'ipLocation': p['ipLocation'],
        },
        'relationships': {
          'user': {
            'data': {'type': 'users', 'id': p['authorId']},
          },
          'discussion': {
            'data': {'type': 'discussions', 'id': id},
          },
        },
      });
    }

    _discussions.add({
      'type': 'discussions',
      'id': id,
      'attributes': {
        'title': title,
        'slug': '$id-test-discussion',
        'commentCount': posts.isEmpty ? 0 : posts.length - 1,
        'participantCount': 2,
        'createdAt': createdAt,
        'lastPostedAt': lastPostedAt,
        'lastPostNumber': posts.length,
        'views': views,
        'isSticky': sticky,
        'isLocked': false,
        'canReply': true,
        'canVote': true,
        'subscription': subscription,
        'shareUrl': 'https://stcn.tjhzzc.cn/d/$id',
      },
      'relationships': {
        'user': {
          'data': {'type': 'users', 'id': authorId},
        },
        'lastPostedUser': {
          'data': {'type': 'users', 'id': lastPostedUser},
        },
        'tags': {'data': tagIds.map((t) => {'type': 'tags', 'id': t}).toList()},
        'firstPost': {
          'data': {'type': 'posts', 'id': firstPostId},
        },
      },
    });
  }

  // ---------------------------------------------------------------------
  // JSON:API 组装
  // ---------------------------------------------------------------------

  List<Map<String, dynamic>> _included() => [
        ..._users,
        ..._groups,
        ..._tags,
        ..._discussions,
        ..._posts,
      ];

  Map<String, dynamic> _document(dynamic data) => {
        'data': data,
        'included': _included(),
      };

  http.Response _json(dynamic body, {int status = 200}) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/vnd.api+json; charset=utf-8'},
      );

  http.Response _noContent() => http.Response('', 204);

  Map<String, dynamic>? _findById(
    List<Map<String, dynamic>> list,
    String id,
  ) {
    for (final item in list) {
      if (item['id'].toString() == id) return item;
    }
    return null;
  }

  Map<String, dynamic>? _findUserByUsername(String username) {
    final n = username.toLowerCase();
    for (final u in _users) {
      final a = u['attributes'] as Map;
      if ((a['username'] ?? '').toString().toLowerCase() == n) return u;
    }
    return null;
  }

  /// 通知已读状态变化后同步当前用户的未读计数。
  void _syncUnreadCount() {
    final u = _findById(_users, '1');
    if (u == null) return;
    final unread = _notifications
        .where((n) => (n['attributes'] as Map)['isRead'] != true)
        .length;
    (u['attributes'] as Map)['unreadNotificationCount'] = unread;
  }

  // ---------------------------------------------------------------------
  // 请求分发
  // ---------------------------------------------------------------------

  Future<http.Response> handle(http.Request request) async {
    final method = request.method.toUpperCase();
    var path = request.url.path;
    if (path.startsWith('/api')) {
      path = path.substring(4);
    }
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    final q = request.url.queryParameters;
    Map<String, dynamic> body = const {};
    if (request.body.isNotEmpty) {
      try {
        final decoded = jsonDecode(request.body);
        if (decoded is Map<String, dynamic>) body = decoded;
      } catch (_) {
        // 忽略非法 body。
      }
    }

    // ---- 会话 / 登录 ----
    if (path == '' || path == '/') {
      return _json({
        'data': {
          'type': 'forums',
          'id': '1',
          'attributes': {
            'title': '智教联盟论坛（测试数据）',
            'baseUrl': 'https://stcn.tjhzzc.cn',
            'apiUrl': 'https://stcn.tjhzzc.cn/api',
            'debug': true,
            'ffansIpLocationEnabled': true,
            'ffansIpLocationShowUnknown': true,
            'ffansIpLocationDisplayOnProfile': true,
            'ffansIpLocationDisplayPosition': 'footer',
            'actor': {'type': 'users', 'id': '1'},
          },
          'relationships': {
            'actor': {
              'data': {'type': 'users', 'id': '1'},
            },
          },
        },
        'included': _included(),
      });
    }

    if (method == 'POST' && path == '/token') {
      return _json({'token': 'test-data-token', 'userId': '1'});
    }

    // ---- 标签 ----
    if (method == 'GET' && path == '/tags') {
      return _json(_document(_tags));
    }
    if (method == 'POST' && path.startsWith('/tags/') &&
        path.endsWith('/subscription')) {
      final id = path.split('/')[2];
      final tag = _findById(_tags, id);
      if (tag == null) return _json({'errors': []}, status: 404);
      final data = body['data'];
      final sub = data is Map ? data['subscription'] : null;
      (tag['attributes'] as Map)['subscription'] = sub;
      return _json(_document(tag));
    }

    // ---- 讨论 ----
    if (method == 'GET' && path == '/discussions') {
      var list = List<Map<String, dynamic>>.from(_discussions);
      final tagSlug = q['filter[tag]'];
      if (tagSlug != null && tagSlug.isNotEmpty) {
        final tag = _tags.firstWhere(
          (t) => (t['attributes'] as Map)['slug'] == tagSlug,
          orElse: () => <String, dynamic>{},
        );
        if (tag.isNotEmpty) {
          list = list.where((d) {
            final rel = d['relationships']['tags']['data'] as List;
            return rel.any((r) => r['id'] == tag['id']);
          }).toList();
        }
      }
      final author = q['filter[author]'];
      if (author != null && author.isNotEmpty) {
        final user = _findUserByUsername(author);
        if (user != null) {
          list = list.where((d) {
            final rel = d['relationships']['user']['data'];
            return rel['id'] == user['id'];
          }).toList();
        }
      }
      final query = q['filter[q]'];
      if (query != null && query.trim().isNotEmpty) {
        final kw = query.trim().toLowerCase();
        if (kw == 'is:following') {
          list = list
              .where((d) =>
                  (d['attributes'] as Map)['subscription'] == 'follow')
              .toList();
        } else {
          list = list.where((d) {
            final a = d['attributes'] as Map;
            return (a['title'] ?? '').toString().toLowerCase().contains(kw);
          }).toList();
        }
      }
      final sort = q['sort'] ?? '-lastPostedAt';
      list.sort((a, b) {
        final aa = a['attributes'] as Map;
        final ba = b['attributes'] as Map;
        if (sort == '-commentCount') {
          return ((ba['commentCount'] ?? 0) as num)
              .compareTo((aa['commentCount'] ?? 0) as num);
        }
        final field = sort == '-createdAt' ? 'createdAt' : 'lastPostedAt';
        return (ba[field] ?? '').toString().compareTo((aa[field] ?? '').toString());
      });
      final paged = _slice(list, q);
      return _json(_document(paged));
    }

    if (method == 'GET' && path.startsWith('/discussions/')) {
      final id = path.substring('/discussions/'.length);
      final d = _findById(_discussions, id);
      if (d == null) return _json({'errors': []}, status: 404);
      return _json(_document(d));
    }

    if (method == 'PATCH' && path.startsWith('/discussions/')) {
      final id = path.substring('/discussions/'.length);
      final d = _findById(_discussions, id);
      if (d == null) return _json({'errors': []}, status: 404);
      final data = body['data'];
      final attrs = data is Map ? data['attributes'] : null;
      if (attrs is Map) {
        final target = d['attributes'] as Map;
        Map<String, dynamic>.from(attrs).forEach((k, v) {
          target[k] = v;
        });
      }
      return _json(_document(d));
    }

    if (method == 'POST' && path == '/discussions') {
      final data = body['data'] as Map? ?? const {};
      final attrs = data['attributes'] as Map? ?? const {};
      final rels = data['relationships'] as Map? ?? const {};
      final tagRel = rels['tags'];
      final tagIds = <String>[];
      if (tagRel is Map && tagRel['data'] is List) {
        for (final t in tagRel['data'] as List) {
          if (t is Map) tagIds.add(t['id'].toString());
        }
      }
      final id = '${_nextDiscussionId++}';
      final now = _iso(Duration.zero);
      _addDiscussion(
        id: id,
        title: (attrs['title'] ?? '未命名主题').toString(),
        authorId: '1',
        tagIds: tagIds.isEmpty ? const ['4'] : tagIds,
        createdAt: now,
        lastPostedAt: now,
        views: 1,
        posts: [
          {
            'authorId': '1',
            'content': '<p>${(attrs['content'] ?? '').toString()}</p>',
            'ipLocation': {
              'status': 'resolved',
              'countryCode': 'CN',
              'subdivisionCode': 'JS',
            },
            'createdAt': now,
          }
        ],
      );
      final d = _findById(_discussions, id);
      return _json(_document(d), status: 201);
    }

    // ---- 帖子 ----
    if (method == 'GET' && path == '/posts') {
      var list = List<Map<String, dynamic>>.from(_posts);
      final discussionId = q['filter[discussion]'];
      if (discussionId != null && discussionId.isNotEmpty) {
        list = list.where((p) {
          final rel = p['relationships']['discussion']['data'];
          return rel['id'] == discussionId;
        }).toList();
        list.sort((a, b) => ((a['attributes']['number'] ?? 0) as num)
            .compareTo((b['attributes']['number'] ?? 0) as num));
      } else {
        final author = q['filter[author]'];
        if (author != null && author.isNotEmpty) {
          final user = _findUserByUsername(author);
          if (user != null) {
            list = list.where((p) {
              final rel = p['relationships']['user']['data'];
              return rel['id'] == user['id'];
            }).toList();
          }
        }
        final commentsOnly = q['filter[type]'] == 'comment';
        if (commentsOnly) {
          list = list.where((p) {
            final a = p['attributes'] as Map;
            return (a['number'] ?? 1) != 1;
          }).toList();
        }
        final mentioned = q['filter[mentioned]'];
        if (mentioned != null && mentioned.isNotEmpty) {
          list = list.where((p) {
            final rel = p['relationships']['user']['data'];
            return rel['id'] == mentioned;
          }).toList();
        }
        final voted = q['filter[voted]'];
        if (voted != null && voted.isNotEmpty) {
          list = list.where((p) {
            final a = p['attributes'] as Map;
            return ((a['votes'] ?? 0) as num) > 0;
          }).toList();
        }
        list.sort((a, b) {
          final aa = (a['attributes']['createdAt'] ?? '').toString();
          final ba = (b['attributes']['createdAt'] ?? '').toString();
          return ba.compareTo(aa);
        });
      }
      final near = int.tryParse(q['page[near]'] ?? '');
      if (near != null) {
        final limit = int.tryParse(q['page[limit]'] ?? '') ?? 20;
        final start = (near - 1 - limit ~/ 2).clamp(0, list.length).toInt();
        final end = (start + limit).clamp(0, list.length).toInt();
        return _json(_document(list.sublist(start, end)));
      }
      final paged = _slice(list, q);
      return _json(_document(paged));
    }

    if (method == 'GET' && path.startsWith('/posts/')) {
      final id = path.substring('/posts/'.length);
      final p = _findById(_posts, id);
      if (p == null) return _json({'errors': []}, status: 404);
      return _json(_document(p));
    }

    if (method == 'PATCH' && path.startsWith('/posts/')) {
      final id = path.substring('/posts/'.length);
      final p = _findById(_posts, id);
      if (p == null) return _json({'errors': []}, status: 404);
      final data = body['data'];
      final attrs = data is Map ? data['attributes'] : null;
      final pa = p['attributes'] as Map;
      if (attrs is Map) {
        if (attrs.containsKey('content')) {
          final raw = attrs['content'].toString();
          final esc = raw
              .replaceAll('&', '&amp;')
              .replaceAll('<', '&lt;')
              .replaceAll('>', '&gt;');
          pa['contentHtml'] = '<p>${esc.replaceAll('\n', '<br>')}</p>';
        }
        if (attrs.containsKey('reaction')) {
          final rid = attrs['reaction'];
          if (rid == null) {
            pa['userReactionIdentifier'] = null;
          } else {
            pa['userReactionIdentifier'] = rid.toString();
            final counts =
                Map<String, int>.from(pa['reactionCounts'] as Map? ?? {});
            counts[rid.toString()] = (counts[rid.toString()] ?? 0) + 1;
            pa['reactionCounts'] = counts;
          }
        }
      } else if (attrs is List && attrs.length >= 2) {
        final up = attrs[0] == true;
        final down = attrs[1] == true;
        final prevUp = pa['hasUpvoted'] == true;
        final prevDown = pa['hasDownvoted'] == true;
        var votes = (pa['votes'] ?? 0) as num;
        if (up && !prevUp) votes += 1;
        if (!up && prevUp) votes -= 1;
        if (down && !prevDown) votes -= 1;
        if (!down && prevDown) votes += 1;
        pa['votes'] = votes;
        pa['hasUpvoted'] = up;
        pa['hasDownvoted'] = down;
      }
      return _json(_document(p));
    }

    if (method == 'POST' && path == '/posts') {
      final data = body['data'] as Map? ?? const {};
      final attrs = data['attributes'] as Map? ?? const {};
      final rels = data['relationships'] as Map? ?? const {};
      final discussionId =
          ((rels['discussion'] as Map?)?['data'] as Map?)?['id']?.toString();
      final d = discussionId == null
          ? null
          : _findById(_discussions, discussionId);
      if (d == null) return _json({'errors': []}, status: 404);
      final da = d['attributes'] as Map;
      final number = ((da['lastPostNumber'] ?? 0) as num).toInt() + 1;
      final now = _iso(Duration.zero);
      final id = '${_nextPostId++}';
      final post = {
        'type': 'posts',
        'id': id,
        'attributes': {
          'number': number,
          'contentType': 'comment',
          'contentHtml': '<p>${(attrs['content'] ?? '').toString()}</p>',
          'createdAt': now,
          'canEdit': true,
          'canDelete': true,
          'canFlag': true,
          'canVote': true,
          'canReact': true,
          'isApproved': true,
          'votes': 0,
          'hasUpvoted': false,
          'hasDownvoted': false,
          'reactionCounts': <String, int>{},
          'revisionCount': 0,
          'ipLocation': {
            'status': 'resolved',
            'countryCode': 'CN',
            'subdivisionCode': 'JS',
          },
        },
        'relationships': {
          'user': {
            'data': {'type': 'users', 'id': '1'},
          },
          'discussion': {
            'data': {'type': 'discussions', 'id': discussionId},
          },
        },
      };
      _posts.add(post);
      da['lastPostNumber'] = number;
      da['lastPostedAt'] = now;
      da['commentCount'] = ((da['commentCount'] ?? 0) as num).toInt() + 1;
      d['relationships']['lastPostedUser'] = {
        'data': {'type': 'users', 'id': '1'},
      };
      return _json(_document(post), status: 201);
    }

    if (method == 'DELETE' && path.startsWith('/posts/')) {
      return _noContent();
    }

    // ---- 用户 ----
    if (method == 'GET' && path == '/users') {
      final query = q['filter[q]'] ?? '';
      if (query == 'is:ignoring') {
        return _json(_document(<Map<String, dynamic>>[]));
      }
      if (query.trim().isEmpty) return _json(_document(_users));
      final kw = query.trim().toLowerCase();
      final list = _users.where((u) {
        final a = u['attributes'] as Map;
        return (a['username'] ?? '')
                .toString()
                .toLowerCase()
                .contains(kw) ||
            (a['displayName'] ?? '')
                .toString()
                .toLowerCase()
                .contains(kw);
      }).toList();
      return _json(_document(list));
    }

    if (method == 'GET' && path.startsWith('/users/')) {
      final id = path.substring('/users/'.length);
      final u = _findById(_users, id);
      if (u == null) return _json({'errors': []}, status: 404);
      return _json(_document(u));
    }

    if (method == 'PATCH' && path.startsWith('/users/')) {
      final id = path.substring('/users/'.length);
      final u = _findById(_users, id);
      if (u == null) return _json({'errors': []}, status: 404);
      final data = body['data'];
      final attrs = data is Map ? data['attributes'] : null;
      if (attrs is Map) {
        final target = u['attributes'] as Map;
        Map<String, dynamic>.from(attrs).forEach((k, v) {
          target[k] = v;
        });
      }
      return _json(_document(u));
    }

    if (method == 'POST' &&
        (path.endsWith('/avatar') || path.endsWith('/cover'))) {
      final id = path.split('/')[2];
      final u = _findById(_users, id);
      if (u == null) return _json({'errors': []}, status: 404);
      return _json(_document(u));
    }

    // ---- 通知 ----
    if (method == 'GET' && path == '/notifications') {
      final paged = _slice(_notifications, q);
      return _json(_document(paged));
    }

    if (method == 'POST' && path == '/notifications/read') {
      for (final n in _notifications) {
        (n['attributes'] as Map)['isRead'] = true;
      }
      _syncUnreadCount();
      return _noContent();
    }

    if (method == 'PATCH' && path.startsWith('/notifications/')) {
      final id = path.substring('/notifications/'.length);
      final n = _findById(_notifications, id);
      if (n != null) (n['attributes'] as Map)['isRead'] = true;
      _syncUnreadCount();
      return _json(_document(n ?? <String, dynamic>{}));
    }

    // ---- 表情回应 / 编辑历史 / 举报 ----
    if (method == 'GET' && path == '/reactions') {
      final list = [
        {'id': '1', 'identifier': 'thumbsup', 'type': 'emoji', 'enabled': true},
        {'id': '2', 'identifier': 'laughing', 'type': 'emoji', 'enabled': true},
        {'id': '3', 'identifier': 'heart', 'type': 'emoji', 'enabled': true},
        {'id': '4', 'identifier': 'tada', 'type': 'emoji', 'enabled': true},
      ]
          .map((e) => {
                'type': 'reactions',
                'id': e['id'],
                'attributes': e,
              })
          .toList();
      return _json(_document(list));
    }

    if (method == 'GET' && path == '/diff') {
      return _json(_document(<Map<String, dynamic>>[]));
    }

    if (method == 'POST' && path == '/flags') {
      return _noContent();
    }

    if (method == 'POST' && path == '/fof/upload') {
      return _json({
        'data': [
          {
            'type': 'files',
            'id': '1',
            'attributes': {
              'url': 'https://stcn.tjhzzc.cn/assets/files/test-data-image.png',
            },
          }
        ]
      });
    }

    if (method == 'DELETE') return _noContent();

    // 兜底：返回空列表，避免界面卡在加载态。
    return _json(_document(<Map<String, dynamic>>[]));
  }

  List<Map<String, dynamic>> _slice(
    List<Map<String, dynamic>> list,
    Map<String, String> q,
  ) {
    final offset = int.tryParse(q['page[offset]'] ?? '') ?? 0;
    final limit = int.tryParse(q['page[limit]'] ?? '') ?? 20;
    if (offset >= list.length) return <Map<String, dynamic>>[];
    final end = (offset + limit).clamp(0, list.length).toInt();
    return list.sublist(offset, end);
  }
}
