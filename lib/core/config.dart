/// 站点配置
class AppConfig {
  AppConfig._();

  /// 论坛基础地址
  static const String baseUrl = 'https://forum.smart-teach.cn';

  /// Flarum JSON:API 地址
  static const String apiUrl = 'https://forum.smart-teach.cn/api';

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
  static const String kToken = 'auth_token';
  static const String kUserId = 'auth_user_id';
  static const String kUsername = 'auth_username';
  static const String kDisplayName = 'auth_display_name';
  static const String kAvatarUrl = 'auth_avatar_url';
  static const String kSessionCookie = 'auth_session_cookie';
  static const String kCsrfToken = 'auth_csrf_token';
  static const String kThemeMode = 'theme_mode';
  static const String kAccentColor = 'accent_color';
  /// 旧版配色预设下标，仅在首次读取时用于迁移到新的种子色下标。
  static const String kThemePreset = 'theme_preset';
  /// 主题种子色下标（kThemePresets 中的位置）。
  static const String kThemeSeed = 'theme_seed';
  /// 调色板风格（FlexSchemeVariant.name）。
  static const String kThemeVariant = 'theme_variant';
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
  /// 是否记录并恢复阅读楼层。
  static const String kRememberReadFloor = 'remember_read_floor';
  static const String kTestHome = 'test_mode_home';
  static const String kTestUserProfile = 'test_mode_user_profile';
  static const String kTestPostDetail = 'test_mode_post_detail';
  static const String kTestNotifications = 'test_mode_notifications';
  static const String kTestTags = 'test_mode_tags';

  /// 开发者模式：签到横幅强制常驻展开态，便于观察版式。
  ///
  /// 只影响自家调试，不改变正常用户看到的形态；关掉即恢复原行为。

  static const String kCheckinDates = 'checkin_dates';

  /// 签到横幅被手动关掉的日期（yyyy-MM-dd），当天不再出现，次日自动恢复。
  static const String kCheckinBannerHiddenDate = 'checkin_banner_hidden_date';
  static const String kIgnoredUserIds = 'ignored_user_ids';

  /// 发帖草稿（未发布退出后保留，下次进入恢复）。
  static const String kDraftComposeTitle = 'draft_compose_title';
  static const String kDraftComposeContent = 'draft_compose_content';
  static const String kDraftComposeTagIds = 'draft_compose_tag_ids';

  /// 发帖草稿里已勾选的子版 id 列表。
  static const String kDraftComposeSecondaryIds =
      'draft_compose_secondary_ids';

  /// 发帖草稿里 AI 子版是否勾选。空/缺省 = 没勾。
  static const String kDraftComposeAiSelected = 'draft_compose_ai_selected';

  /// 回复草稿前缀（按讨论 id 区分）：draft_reply_{discussionId}
  static const String kDraftReplyPrefix = 'draft_reply_';

  /// 阅读进度前缀（按讨论 id 记录最后阅读楼层）：read_progress_{discussionId}
  static const String kReadProgressPrefix = 'read_progress_';

  /// 登录相关路径
  static const String loginPath = '$baseUrl/auth/passport';
}
