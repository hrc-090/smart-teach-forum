/// 站点配置
class AppConfig {
  AppConfig._();

  /// 论坛基础地址
  static const String forumHost = 'stcn.tjhzzc.cn';
  static const String baseUrl = 'https://$forumHost';
  static const String legacyHost = 'forum.smart-teach.cn';

  /// 新旧站点的公开链接都可在客户端内打开。
  static bool _isForumUri(Uri uri) =>
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      (uri.host == forumHost || uri.host == legacyHost) &&
      uri.userInfo.isEmpty &&
      !uri.hasPort;

  static bool isForumLink(String url) {
    final uri = Uri.tryParse(url);
    return uri != null && _isForumUri(uri);
  }

  /// 登录回调与携带凭据的请求仅接受当前 HTTPS 站点。
  static bool isForumOrigin(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host == forumHost &&
      uri.port == 443 &&
      uri.userInfo.isEmpty;

  /// 迁移帖子、头像和附件地址，保留路径、查询和锚点。
  static String migrateForumUrl(String url) {
    if (url.startsWith('/') && !url.startsWith('//')) return '$baseUrl$url';
    final absolute = url.startsWith('//') ? 'https:$url' : url;
    final uri = Uri.tryParse(absolute);
    if (uri == null || !_isForumUri(uri) || isForumOrigin(uri)) return absolute;
    return uri.replace(scheme: 'https', host: forumHost).toString();
  }

  /// Flarum JSON:API 地址
  static const String apiUrl = '$baseUrl/api';

  /// 论坛名称
  static const String siteName = '智教联盟论坛';

  /// 应用版本号（关于页展示）。
  static const String appVersion = 'v1.8';

  /// 用于检查更新的版本号（与 GitHub Release 的 tag 比较，不含 v 前缀）。
  static const String versionName = '1.8';

  /// 开源仓库（关于页「源代码」入口 + 检查更新）。
  static const String githubRepo = 'Zenoblue-moon/smart-teach-forum';

  /// 站点主色（绿色）
  static const int primaryColorValue = 0xFF26A03D;

  /// 站点副色（蓝）
  static const int secondaryColorValue = 0xFF1068AF;

  /// 每页加载数量
  static const int pageSize = 20;

  /// 本地存储键
  static const String kAuthOrigin = 'auth_origin';
  static const String kToken = 'auth_token';
  static const String kUserId = 'auth_user_id';
  static const String kUsername = 'auth_username';
  static const String kDisplayName = 'auth_display_name';
  static const String kAvatarUrl = 'auth_avatar_url';
  static const String kSessionCookie = 'auth_session_cookie';
  static const String kCsrfToken = 'auth_csrf_token';
  static const String kThemeMode = 'theme_mode';
  static const String kAccentColor = 'accent_color';
  static const String kThemePreset = 'theme_preset';
  static const String kDynamicColor = 'dynamic_color';
  static const String kPageTransition = 'page_transition';
  static const String kHaptics = 'haptics_enabled';
  static const String kHapticsLevel = 'haptics_level';
  static const String kRecentSearches = 'recent_searches';
  static const String kAutoCheckUpdate = 'auto_check_update';
  static const String kShowDiscussionTags = 'show_discussion_tags';
  static const String kCardTagPosition = 'card_tag_position';
  static const String kShowCardExcerpt = 'show_card_excerpt';
  static const String kToolbarLabels = 'toolbar_labels';
  static const String kShowCheckinBanner = 'show_checkin_banner';

  /// 开发者模式 / 测试数据模式。
  static const String kDevMode = 'dev_mode';
  static const String kTestDataMode = 'test_data_mode';

  /// AI 总结相关配置。
  static const String kAiApiKey = 'ai_api_key';
  static const String kAiBaseUrl = 'ai_base_url';
  static const String kAiModel = 'ai_model';
  static const String kAiStream = 'ai_stream_enabled';
  static const String defaultAiBaseUrl = 'https://api.openai.com/v1';
  static const String defaultAiModel = 'gpt-4o-mini';

  /// 开发者模式：签到横幅强制常驻展开态，便于观察版式。
  ///
  /// 只影响自家调试，不改变正常用户看到的形态；关掉即恢复原行为。

  static const String kCheckinDates = 'checkin_dates';

  /// 本地浏览历史（打开过的帖子，JSON 数组）。
  static const String kBrowseHistory = 'browse_history';

  /// 每日一言缓存（按日期只请求一次）。
  static const String kDailyQuoteDate = 'daily_quote_date';
  static const String kDailyQuoteText = 'daily_quote_text';
  static const String kDailyQuoteSource = 'daily_quote_source';

  /// 签到横幅被手动关掉的日期（yyyy-MM-dd），当天不再出现，次日自动恢复。
  static const String kCheckinBannerHiddenDate = 'checkin_banner_hidden_date';
  static const String kIgnoredUserIds = 'ignored_user_ids';

  /// 发帖草稿（未发布退出后保留，下次进入恢复）。
  static const String kDraftComposeTitle = 'draft_compose_title';
  static const String kDraftComposeContent = 'draft_compose_content';
  static const String kDraftComposeTagIds = 'draft_compose_tag_ids';

  /// 发帖草稿里已勾选的子版 id 列表。
  static const String kDraftComposeSecondaryIds = 'draft_compose_secondary_ids';

  /// 发帖草稿里 AI 子版是否勾选。空/缺省 = 没勾。
  static const String kDraftComposeAiSelected = 'draft_compose_ai_selected';

  /// 回复草稿前缀（按讨论 id 区分）：draft_reply_{discussionId}
  static const String kDraftReplyPrefix = 'draft_reply_';

  /// 阅读进度前缀（按讨论 id 记录最后阅读楼层）：read_progress_{discussionId}
  static const String kReadProgressPrefix = 'read_progress_';

  /// 登录相关路径（内置浏览器 SSO 入口）。
  static String get loginPath => '$baseUrl/auth/passport';

  /// FoF Passport 的 OAuth 授权站点。
  static const String passportAuthOrigin = 'https://auth.smart-teach.cn';
}
