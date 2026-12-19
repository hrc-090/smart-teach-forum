import 'models.dart';

/// 功能测试模式使用的本地示例数据。
///
/// 所有数据都由 JSON:API 结构解析成真实模型，确保页面走的是与线上相同的
/// 渲染链路，但不依赖论坛服务器或网络图片。
class TestFixtures {
  TestFixtures._();

  static const String discussionId = 'test-discussion-main';
  static const String userName = 'test_user';

  static const String _testUserId = 'test-user-1';
  static const String _authorId = 'test-author-1';
  static const String _author2Id = 'test-author-2';
  static const String _replyUserId = 'test-reply-1';
  static const String _groupId = 'test-group-1';
  static const String _tagParentId = 'test-tag-parent';
  static const String _tagChildId = 'test-tag-child';
  static const String _tagParent2Id = 'test-tag-parent-2';
  static const String _tagChild2Id = 'test-tag-child-2';
  static const String _tagParent3Id = 'test-tag-parent-3';
  static const String _tagAiId = 'test-tag-ai';

  static final Map<String, dynamic> _groupJson = {
    'type': 'groups',
    'id': _groupId,
    'attributes': {
      'nameSingular': '测试员',
      'namePlural': '测试员',
      'color': '#26A03D',
      'icon': 'fas fa-flask',
    },
  };

  static Map<String, dynamic> _userJson({
    required String id,
    required String username,
    required String displayName,
    bool primary = false,
    String? bio,
    String? statusText,
    String? statusEmoji,
    int discussionCount = 0,
    int commentCount = 0,
    int points = 0,
    int money = 0,
    int followerCount = 0,
    int followingCount = 0,
    String? joinTime,
    bool withGroup = false,
  }) {
    return {
      'type': 'users',
      'id': id,
      'attributes': {
        'username': username,
        'displayName': displayName,
        'avatarUrl': null,
        'bio': bio,
        'clarkwinkelmannStatusText': statusText,
        'clarkwinkelmannStatusEmoji': statusEmoji,
        'discussionCount': discussionCount,
        'commentCount': commentCount,
        'bestAnswerCount': primary ? 3 : 0,
        'joinTime': joinTime,
        'money': money,
        'points': points,
        'followerCount': followerCount,
        'followingCount': followingCount,
        'canBeFollowed': false,
        'canBeIgnored': false,
        'followed': null,
        'ignored': false,
        'staffBadge': false,
        'lastSeenAt': '2026-12-19T09:00:00Z',
      },
      'relationships': {
        if (withGroup)
          'groups': {
            'data': [
              {'type': 'groups', 'id': _groupId},
            ],
          },
      },
    };
  }

  static final Map<String, dynamic> _testUserJson = _userJson(
    id: _testUserId,
    username: userName,
    displayName: '测试用户',
    primary: true,
    bio: '这是功能测试用的示例个人主页，资料完全来自本地示例数据。',
    statusText: '正在检查离线页面排版',
    statusEmoji: '🧪',
    discussionCount: 6,
    commentCount: 28,
    points: 1280,
    money: 520,
    followerCount: 36,
    followingCount: 18,
    joinTime: '2024-03-18T08:00:00Z',
    withGroup: true,
  );

  static final Map<String, dynamic> _authorJson = _userJson(
    id: _authorId,
    username: 'demo_author',
    displayName: '示例作者',
    discussionCount: 4,
    commentCount: 12,
    points: 360,
    money: 80,
    joinTime: '2024-06-01T08:00:00Z',
  );

  static final Map<String, dynamic> _author2Json = _userJson(
    id: _author2Id,
    username: 'demo_author2',
    displayName: '另一位作者',
    discussionCount: 3,
    commentCount: 9,
    points: 280,
    money: 60,
    joinTime: '2025-01-12T08:00:00Z',
  );

  static final Map<String, dynamic> _replyUserJson = _userJson(
    id: _replyUserId,
    username: 'demo_replier',
    displayName: '回复用户',
    discussionCount: 1,
    commentCount: 6,
    points: 120,
    money: 20,
    joinTime: '2025-05-20T08:00:00Z',
  );

  static final Map<String, dynamic> _tagParentJson = {
    'type': 'tags',
    'id': _tagParentId,
    'attributes': {
      'name': '功能测试',
      'slug': 'test-guide',
      'description': '功能测试模式的示例主板块',
      'color': '#26A03D',
      'icon': 'fas fa-flask',
      'discussionCount': 5,
      'position': 0,
      'isChild': false,
      'isHidden': false,
    },
  };

  static final Map<String, dynamic> _tagChildJson = {
    'type': 'tags',
    'id': _tagChildId,
    'attributes': {
      'name': '示例子版',
      'slug': 'test-sub',
      'description': '功能测试模式的示例子板块',
      'color': '#1068AF',
      'icon': 'fas fa-cube',
      'discussionCount': 3,
      'position': 1,
      'isChild': true,
      'isHidden': false,
    },
    'relationships': {
      'parent': {
        'data': {'type': 'tags', 'id': _tagParentId},
      },
    },
  };

  static final Map<String, dynamic> _tagParent2Json = {
    'type': 'tags',
    'id': _tagParent2Id,
    'attributes': {
      'name': '经验交流',
      'slug': 'test-experience',
      'description': '功能测试模式的第二个主板块',
      'color': '#1068AF',
      'icon': 'fas fa-comments',
      'discussionCount': 2,
      'position': 1,
      'isChild': false,
      'isHidden': false,
    },
  };

  static final Map<String, dynamic> _tagChild2Json = {
    'type': 'tags',
    'id': _tagChild2Id,
    'attributes': {
      'name': '排版检查',
      'slug': 'test-layout',
      'description': '功能测试模式的第二个子板块',
      'color': '#7B4FC9',
      'icon': 'fas fa-ruler-combined',
      'discussionCount': 1,
      'position': 2,
      'isChild': true,
      'isHidden': false,
    },
    'relationships': {
      'parent': {
        'data': {'type': 'tags', 'id': _tagParent2Id},
      },
    },
  };

  static final Map<String, dynamic> _tagParent3Json = {
    'type': 'tags',
    'id': _tagParent3Id,
    'attributes': {
      'name': '站务公告',
      'slug': 'test-announcement',
      'description': '功能测试模式的公告板块',
      'color': '#C77700',
      'icon': 'fas fa-bullhorn',
      'discussionCount': 1,
      'position': 2,
      'isChild': false,
      'isHidden': false,
    },
  };

  static final Map<String, dynamic> _tagAiJson = {
    'type': 'tags',
    'id': _tagAiId,
    'attributes': {
      'name': 'AI生成',
      'slug': 'ai-generate',
      'description': '功能测试模式的页尾性质标签',
      'color': '#6C5CE7',
      'icon': 'fas fa-robot',
      'discussionCount': 0,
      'position': 10,
      'isChild': false,
      'isHidden': false,
    },
  };

  static Map<String, dynamic> _postJson({
    required String id,
    required int number,
    required String userId,
    required String discussionId,
    required String content,
    required String html,
    required String createdAt,
    String? editedAt,
  }) {
    return {
      'type': 'posts',
      'id': id,
      'attributes': {
        'number': number,
        'contentType': 'comment',
        'content': content,
        'contentHtml': html,
        'createdAt': createdAt,
        'editedAt': editedAt,
        'isApproved': true,
        'canEdit': false,
        'canDelete': false,
        'canFlag': false,
        'canVote': false,
        'canReact': false,
        'votes': 0,
        'revisionCount': 0,
      },
      'relationships': {
        'user': {
          'data': {'type': 'users', 'id': userId},
        },
        'discussion': {
          'data': {'type': 'discussions', 'id': discussionId},
        },
      },
    };
  }

  static Map<String, dynamic> _discussionJson({
    required String id,
    required String title,
    required String authorId,
    required List<String> tagIds,
    required String firstPostId,
    required int commentCount,
    required int lastPostNumber,
    required String createdAt,
    required String lastPostedAt,
    int views = 0,
    bool isSticky = false,
    bool isStickiest = false,
    bool isTagSticky = false,
  }) {
    return {
      'type': 'discussions',
      'id': id,
      'attributes': {
        'title': title,
        'slug': id,
        'commentCount': commentCount,
        'participantCount': 4,
        'createdAt': createdAt,
        'lastPostedAt': lastPostedAt,
        'lastPostNumber': lastPostNumber,
        'views': views,
        'isSticky': isSticky,
        'isStickiest': isStickiest,
        'isTagSticky': isTagSticky,
        'hasBestAnswer': false,
        'isLocked': false,
        'canReply': true,
        'subscription': null,
        'lastReadPostNumber': 0,
      },
      'relationships': {
        'user': {
          'data': {'type': 'users', 'id': authorId},
        },
        'lastPostedUser': {
          'data': {'type': 'users', 'id': _replyUserId},
        },
        'tags': {
          'data': [
            for (final id in tagIds) {'type': 'tags', 'id': id},
          ],
        },
        'firstPost': {
          'data': {'type': 'posts', 'id': firstPostId},
        },
      },
    };
  }

  static final Map<String, dynamic> _primaryDiscussionJson =
      _discussionJson(
    id: discussionId,
    title: '测试帖子详情：功能测试与富文本示例',
    authorId: _testUserId,
    tagIds: [_tagParentId, _tagChildId],
    firstPostId: 'test-post-1',
    commentCount: 7,
    lastPostNumber: 8,
    createdAt: '2026-12-19T10:00:00Z',
    lastPostedAt: '2026-12-19T10:30:00Z',
    views: 128,
    isStickiest: true,
  );

  static final Map<String, dynamic> _latestDiscussionJson =
      _discussionJson(
    id: 'test-discussion-latest',
    title: '测试首页 · 最新发布：短帖与标签显示检查',
    authorId: _authorId,
    tagIds: [_tagParentId],
    firstPostId: 'test-post-latest-1',
    commentCount: 4,
    lastPostNumber: 5,
    createdAt: '2026-12-18T11:00:00Z',
    lastPostedAt: '2026-12-18T11:05:00Z',
    views: 54,
    isTagSticky: true,
  );

  static final Map<String, dynamic> _hotDiscussionJson = _discussionJson(
    id: 'test-discussion-hot',
    title: '测试首页 · 热门讨论：长文排版与摘要检查',
    authorId: _author2Id,
    tagIds: [_tagParent2Id, _tagChild2Id],
    firstPostId: 'test-post-hot-1',
    commentCount: 42,
    lastPostNumber: 43,
    createdAt: '2026-12-15T08:00:00Z',
    lastPostedAt: '2026-12-18T20:00:00Z',
    views: 996,
    isSticky: true,
  );

  static final Map<String, dynamic> _recentDiscussionJson =
      _discussionJson(
    id: 'test-discussion-recent',
    title: '测试首页 · 最近回复：多楼层与滚动检查',
    authorId: _authorId,
    tagIds: [_tagParent2Id],
    firstPostId: 'test-post-recent-1',
    commentCount: 12,
    lastPostNumber: 13,
    createdAt: '2026-12-10T08:00:00Z',
    lastPostedAt: '2026-12-17T08:00:00Z',
    views: 321,
  );

  static final Map<String, dynamic> _profileDiscussionJson =
      _discussionJson(
    id: 'test-discussion-profile',
    title: '测试个人主页 · 主题列表示例',
    authorId: _testUserId,
    tagIds: [_tagParentId],
    firstPostId: 'test-post-profile-1',
    commentCount: 3,
    lastPostNumber: 4,
    createdAt: '2026-12-12T08:00:00Z',
    lastPostedAt: '2026-12-16T08:00:00Z',
    views: 88,
  );

  static final List<Map<String, dynamic>> _discussionJsons = [
    _primaryDiscussionJson,
    _latestDiscussionJson,
    _hotDiscussionJson,
    _recentDiscussionJson,
    _profileDiscussionJson,
  ];

  static final List<Map<String, dynamic>> _primaryPostJsons = [
    _postJson(
      id: 'test-post-1',
      number: 1,
      userId: _testUserId,
      discussionId: discussionId,
      content: '功能测试帖子正文',
      html: '''
<h2>功能测试帖子</h2>
<p>这是内置示例数据，当前页面<strong>不请求论坛服务器</strong>，可用于检查排版、滚动与基础交互。</p>
<ul>
  <li>标题、作者与板块信息</li>
  <li>富文本正文与引用样式</li>
  <li>多条回复与楼层操作栏</li>
</ul>
<blockquote><div><cite>示例作者 发表于 2026-12-19</cite><p><strong>BBCode 引用：</strong>这是一段 [quote] 示例，包含 <em>斜体</em>、<u>下划线</u> 与 <del>删除线</del>。</p></div></blockquote>
<p>BBCode 常用语法：<strong>[b] 粗体</strong>、<em>[i] 斜体</em>、<u>[u] 下划线</u>、<del>[s] 删除线</del>、<code>[code] 行内代码</code> 与 <a href="https://example.com" rel="ugc noopener" target="_blank">[url] 链接</a>。</p>
<p>提及示例：用户 <a href="/u/demo_author" class="UserMention">@示例作者</a>，楼层 <a href="/d/0/2" class="PostMention" data-id="test-post-2">@回复用户 #2</a>。</p>
<ul><li>[list] 无序列表第一项</li><li>无序列表第二项</li></ul>
<ol><li>[list=1] 有序列表第一项</li><li>有序列表第二项</li></ol>
<div id="aaalertbody"><div class="bbalert-box bbsuccess" style="color:green;background-color:white;border-color:green"><span>【CSUCCESS 警告框】BBCode 提示: </span>这是 [CSUCCESS] 语法渲染出的成功提示。</div></div>
<details class="spoiler"><summary>BBCode 黑幕 / 折叠块</summary><p>这是 [details] 或黑幕语法渲染出的折叠内容，默认收起，点击标题展开。</p></details>
<p>行内黑幕：<span class="spoiler">这是 [spoiler] 行内黑幕文本</span>，点击后可见。</p>
<p>哔哩哔哩视频嵌入：<br>
<span data-s9e-mediaembed="bilibili" style="display:inline-block;width:100%;max-width:640px"><span style="display:block;overflow:hidden;position:relative;padding-bottom:56.25%"><iframe allowfullscreen="" loading="lazy" scrolling="no" src="//player.bilibili.com/player.html?aid=&amp;bvid=BV1xx411c7mD&amp;page=&amp;autoPlay=0" style="border:0;height:100%;left:0;position:absolute;width:100%"></iframe></span></span></p>
<p>网易云音乐嵌入：<br>
<span data-s9e-mediaembed="music163" style="display:inline-block;width:100%;max-width:640px"><span style="display:block;overflow:hidden;position:relative"><iframe allowfullscreen="" loading="lazy" scrolling="no" src="//music.163.com/outchain/player?type=2&amp;id=2134556742&amp;auto=0&amp;height=66" style="border:0;width:100%"></iframe></span></span></p>
<h3>代码块</h3>
<pre><code>final mode = 'offline-test';</code></pre>
<p>普通段落包含 <strong>加粗</strong>、<em>斜体</em> 与 <a href="https://example.com">示例链接</a>。</p>
''',
      createdAt: '2026-12-19T10:00:00Z',
    ),
    _postJson(
      id: 'test-post-2',
      number: 2,
      userId: _testUserId,
      discussionId: discussionId,
      content: '二楼示例回复',
      html: '<p>这是第 2 楼的示例回复，用于检查回复正文、作者头像与楼层操作栏。</p>',
      createdAt: '2026-12-19T10:05:00Z',
    ),
    _postJson(
      id: 'test-post-3',
      number: 3,
      userId: _replyUserId,
      discussionId: discussionId,
      content: '三楼较长回复',
      html: '<p>这是第 3 楼，包含一段较长的文字，方便测试滚动时的排版表现。'
          '功能测试数据全部保存在应用本地，不依赖论坛接口，也不会写入服务器。</p>',
      createdAt: '2026-12-19T10:10:00Z',
    ),
    _postJson(
      id: 'test-post-4',
      number: 4,
      userId: _testUserId,
      discussionId: discussionId,
      content: '四楼列表回复',
      html: '<p>第 4 楼包含一个列表：</p><ul><li>第一项</li><li>第二项</li></ul>',
      createdAt: '2026-12-19T10:15:00Z',
    ),
    _postJson(
      id: 'test-post-5',
      number: 5,
      userId: _replyUserId,
      discussionId: discussionId,
      content: '五楼引用回复',
      html: '<blockquote><p>这是一段引用示例。</p></blockquote>'
          '<p>引用下方的普通回复文本。</p>',
      createdAt: '2026-12-19T10:20:00Z',
    ),
    _postJson(
      id: 'test-post-6',
      number: 6,
      userId: _testUserId,
      discussionId: discussionId,
      content: '六楼回复',
      html: '<p>第 6 楼：继续检查滚动与楼层编号。</p>',
      createdAt: '2026-12-19T10:22:00Z',
    ),
    _postJson(
      id: 'test-post-7',
      number: 7,
      userId: _replyUserId,
      discussionId: discussionId,
      content: '七楼回复',
      html: '<p>第 7 楼：接近列表底部，用于检查底部留白与悬浮回复按钮。</p>',
      createdAt: '2026-12-19T10:25:00Z',
    ),
    _postJson(
      id: 'test-post-8',
      number: 8,
      userId: _authorId,
      discussionId: discussionId,
      content: '八楼回复',
      html: '<p>第 8 楼：最后一条示例回复。</p>',
      createdAt: '2026-12-19T10:30:00Z',
    ),
  ];

  static final List<Map<String, dynamic>> _otherPostJsons = [
    _postJson(
      id: 'test-post-latest-1',
      number: 1,
      userId: _authorId,
      discussionId: 'test-discussion-latest',
      content: '最新发布示例',
      html: '<p>这是一条最新发布的示例主题，用于检查首页排序与卡片摘要。</p>',
      createdAt: '2026-12-18T11:00:00Z',
    ),
    _postJson(
      id: 'test-post-hot-1',
      number: 1,
      userId: _author2Id,
      discussionId: 'test-discussion-hot',
      content: '热门讨论示例',
      html: '<p>这是一条热门讨论，用于检查长标题、摘要与评论数展示。</p>',
      createdAt: '2026-12-15T08:00:00Z',
    ),
    _postJson(
      id: 'test-post-recent-1',
      number: 1,
      userId: _authorId,
      discussionId: 'test-discussion-recent',
      content: '最近回复示例',
      html: '<p>这是一条最近回复的示例主题，用于检查首页三个页签的排序变化。</p>',
      createdAt: '2026-12-10T08:00:00Z',
    ),
    _postJson(
      id: 'test-post-profile-1',
      number: 1,
      userId: _testUserId,
      discussionId: 'test-discussion-profile',
      content: '个人主页主题示例',
      html: '<p>这是测试用户的示例主题，用于检查个人主页的「主题」页签。</p>',
      createdAt: '2026-12-12T08:00:00Z',
    ),
  ];

  static ApiDocument _buildDoc() {
    final included = <Map<String, dynamic>>[
      _groupJson,
      _testUserJson,
      _authorJson,
      _author2Json,
      _replyUserJson,
      _tagParentJson,
      _tagChildJson,
      _tagParent2Json,
      _tagChild2Json,
      _tagParent3Json,
      _tagAiJson,
      ..._discussionJsons,
      ..._primaryPostJsons,
      ..._otherPostJsons,
    ];
    return ApiDocument({
      'data': _discussionJsons,
      'included': included,
    })..indexIncluded();
  }

  static final ApiDocument _doc = _buildDoc();

  static final List<Post> _detailPosts = [
    for (final json in _primaryPostJsons) Post.fromJson(json, _doc),
  ];

  static final List<Post> _allPosts = [
    ..._detailPosts,
    for (final json in _otherPostJsons) Post.fromJson(json, _doc),
  ];

  static final List<Discussion> _allDiscussions = [
    for (final json in _discussionJsons) Discussion.fromJson(json, _doc),
  ];

  static ForumUser get user => ForumUser.fromJson(_testUserJson, _doc);

  static Discussion get discussion =>
      Discussion.fromJson(_primaryDiscussionJson, _doc);

  static List<Post> get posts => List.unmodifiable(_detailPosts);

  static List<Post> userPosts({
    String? author,
    bool commentsOnly = false,
    String? mentionedUserId,
    String? votedUserId,
  }) {
    Iterable<Post> list = _allPosts;
    if (commentsOnly) {
      list = list.where((p) => (p.number ?? 0) > 1);
    }
    if (author != null && author.isNotEmpty) {
      list = list.where((p) => p.author?.username == author);
    }
    if (mentionedUserId != null || votedUserId != null) {
      list = _allPosts.where((p) => (p.number ?? 0) > 1);
    }
    return List.unmodifiable(list);
  }

  static List<Discussion> discussions({
    String? author,
    String sort = '-lastPostedAt',
  }) {
    final list = _allDiscussions.where((d) {
      if (author == null || author.isEmpty) return true;
      return d.author?.username == author;
    }).toList();

    DateTime when(String? value) =>
        DateTime.tryParse(value ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0);

    switch (sort) {
      case '-createdAt':
        list.sort((a, b) => when(b.createdAt).compareTo(when(a.createdAt)));
        break;
      case '-commentCount':
        list.sort((a, b) => b.commentCount.compareTo(a.commentCount));
        break;
      default:
        list.sort((a, b) => when(b.lastPostedAt).compareTo(when(a.lastPostedAt)));
    }
    return List.unmodifiable(list);
  }

  static final List<Tag> _allTags = [
    for (final json in [
      _tagParentJson,
      _tagChildJson,
      _tagParent2Json,
      _tagChild2Json,
      _tagParent3Json,
      _tagAiJson,
    ])
      Tag.fromJson(json),
  ];

  static List<Tag> get tags => List.unmodifiable(_allTags);

  static Map<String, dynamic> _notificationJson({
    required String id,
    required String contentType,
    required String fromUserId,
    required String subjectId,
    required String subjectType,
    String content = '',
    required String createdAt,
    bool isRead = false,
    int? postNumber,
  }) {
    return {
      'type': 'notifications',
      'id': id,
      'attributes': {
        'contentType': contentType,
        'content': content,
        'createdAt': createdAt,
        'isRead': isRead,
      },
      'relationships': {
        'fromUser': {
          'data': {'type': 'users', 'id': fromUserId},
        },
        'subject': {
          'data': {
            'type': subjectType,
            'id': subjectId,
            if (subjectType == 'posts')
              'attributes': {'number': postNumber ?? 1},
          },
        },
      },
    };
  }

  static final List<Map<String, dynamic>> _notificationJsons = [
    _notificationJson(
      id: 'test-notification-reply',
      contentType: 'newPost',
      fromUserId: _replyUserId,
      subjectId: 'test-post-2',
      subjectType: 'posts',
      createdAt: '2026-12-19T10:35:00Z',
      postNumber: 2,
    ),
    _notificationJson(
      id: 'test-notification-mention',
      contentType: 'postMentioned',
      fromUserId: _authorId,
      subjectId: 'test-post-3',
      subjectType: 'posts',
      createdAt: '2026-12-19T10:20:00Z',
      postNumber: 3,
    ),
    _notificationJson(
      id: 'test-notification-like',
      contentType: 'postLiked',
      fromUserId: _author2Id,
      subjectId: 'test-post-1',
      subjectType: 'posts',
      createdAt: '2026-12-19T09:50:00Z',
      postNumber: 1,
      isRead: true,
    ),
    _notificationJson(
      id: 'test-notification-react',
      contentType: 'postReacted',
      content: '{"identifier":"tada"}',
      fromUserId: _replyUserId,
      subjectId: 'test-post-4',
      subjectType: 'posts',
      createdAt: '2026-12-19T09:30:00Z',
      postNumber: 4,
    ),
    _notificationJson(
      id: 'test-notification-vote',
      contentType: 'vote',
      content: '1',
      fromUserId: _authorId,
      subjectId: 'test-post-1',
      subjectType: 'posts',
      createdAt: '2026-12-18T20:00:00Z',
      postNumber: 1,
      isRead: true,
    ),
  ];

  static final List<NotificationItem> notifications = [
    for (final json in _notificationJsons) NotificationItem.fromJson(json, _doc),
  ];

  static final List<Reaction> reactions = [
    Reaction.fromJson({
      'id': '1',
      'attributes': {
        'identifier': 'thumbsup',
        'type': 'emoji',
        'enabled': true,
      },
    }),
    Reaction.fromJson({
      'id': '2',
      'attributes': {
        'identifier': 'heart',
        'type': 'emoji',
        'enabled': true,
      },
    }),
    Reaction.fromJson({
      'id': '3',
      'attributes': {
        'identifier': 'tada',
        'type': 'emoji',
        'enabled': true,
      },
    }),
  ];

  static final List<UserBadge> badges = [
    UserBadge(
      badge: {
        'id': 'test-badge-1',
        'attributes': {
          'name': '测试先锋',
          'description': '完成功能测试与页面检查',
          'icon': 'fas fa-flask',
          'backgroundColor': '#26A03D',
          'iconColor': '#26A03D',
        },
      },
      assignment: {
        'id': 'test-assignment-1',
        'attributes': {
          'description': '离线示例徽章',
          'isPrimary': true,
          'assignedAt': '2026-12-19T08:00:00Z',
        },
      },
    ),
    UserBadge(
      badge: {
        'id': 'test-badge-2',
        'attributes': {
          'name': '排版检查员',
          'description': '检查长文、列表与引用样式',
          'icon': 'fas fa-check',
          'backgroundColor': '#1068AF',
          'iconColor': '#1068AF',
        },
      },
      assignment: {
        'id': 'test-assignment-2',
        'attributes': {
          'description': '离线示例徽章',
          'isPrimary': false,
          'assignedAt': '2026-12-18T08:00:00Z',
        },
      },
    ),
  ];
}
