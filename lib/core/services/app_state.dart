import 'package:flex_seed_scheme/flex_seed_scheme.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api_client.dart';
import '../card_prefs.dart';
import '../config.dart';
import '../haptics.dart';
import '../theme_presets.dart';
import 'forum_service.dart';

/// 登录状态。
class AuthState extends ChangeNotifier {
  String? _token;
  String? _userId;
  String? _username;
  String? _displayName;
  String? _avatarUrl;
  String? _sessionCookie;
  Set<String> _ignoredUserIds = {};

  String? get token => _token;
  String? get userId => _userId;
  String? get username => _username;
  String? get displayName => _displayName;
  String? get avatarUrl => _avatarUrl;
  String? get sessionCookie => _sessionCookie;
  bool get isLoggedIn =>
      (_token != null && _token!.isNotEmpty) ||
      (_sessionCookie != null && _sessionCookie!.isNotEmpty);

  /// 已屏蔽用户 id 集合（本地缓存，供列表隐藏被屏蔽内容）。
  Set<String> get ignoredUserIds => Set.unmodifiable(_ignoredUserIds);

  bool isIgnored(String userId) => _ignoredUserIds.contains(userId);

  Future<void> load() async {
    // 服务端轮换 Cookie / CSRF Token 时同步落盘，否则下次启动会用
    // 「旧 Cookie + 新 Token」的错配组合，所有写操作都会 csrf_token_mismatch。
    ApiClient.instance.onSessionRefreshed = _persistRefreshedSession;
    final prefs = await SharedPreferences.getInstance();
    _token = prefs.getString(AppConfig.kToken);
    _userId = prefs.getString(AppConfig.kUserId);
    _username = prefs.getString(AppConfig.kUsername);
    _displayName = prefs.getString(AppConfig.kDisplayName);
    _avatarUrl = prefs.getString(AppConfig.kAvatarUrl);
    _sessionCookie = prefs.getString(AppConfig.kSessionCookie);
    final csrf = prefs.getString(AppConfig.kCsrfToken);
    _ignoredUserIds = (prefs.getStringList(AppConfig.kIgnoredUserIds) ?? [])
        .toSet();
    ApiClient.instance.setToken(_token);
    ApiClient.instance.setSession(_sessionCookie, csrf);
    notifyListeners();
  }

  Future<void> login(String identification, String password) async {
    final result = await ApiClient.instance.login(identification, password);
    // 账号密码登录走 API Token，不需要 CSRF；清掉可能残留的 SSO 会话，
    // 避免同时携带过期 Cookie 导致写操作被判 csrf_token_mismatch。
    ApiClient.instance.setSession(null, null);
    _sessionCookie = null;
    _token = result.token;
    _userId = result.userId;
    _username = identification;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConfig.kToken, result.token);
    await prefs.setString(AppConfig.kUserId, result.userId);
    await prefs.setString(AppConfig.kUsername, identification);
    await prefs.remove(AppConfig.kSessionCookie);
    await prefs.remove(AppConfig.kCsrfToken);
    notifyListeners();
  }

  /// SSO 登录成功后的会话落地。
  Future<void> loginWithSession({
    required String cookie,
    required String? csrfToken,
    required String? userId,
    required String? username,
    required String? displayName,
    required String? avatarUrl,
  }) async {
    // SSO 会话与 API Token 不能并存：同时带上「Token + 过期 Cookie」时，
    // Flarum 会按 Cookie 会话认证并校验 CSRF，写操作就会一直
    // csrf_token_mismatch（回复/点赞全失败）。这里以 SSO 会话为准。
    _token = null;
    ApiClient.instance.setToken(null);
    _sessionCookie = cookie;
    _userId = userId;
    _username = username;
    _displayName = displayName;
    _avatarUrl = avatarUrl;
    ApiClient.instance.setSession(cookie, csrfToken);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConfig.kToken);
    await prefs.setString(AppConfig.kSessionCookie, cookie);
    if (csrfToken != null)
      await prefs.setString(AppConfig.kCsrfToken, csrfToken);
    if (userId != null) await prefs.setString(AppConfig.kUserId, userId);
    if (username != null) await prefs.setString(AppConfig.kUsername, username);
    if (displayName != null) {
      await prefs.setString(AppConfig.kDisplayName, displayName);
    }
    if (avatarUrl != null)
      await prefs.setString(AppConfig.kAvatarUrl, avatarUrl);

    // 对齐一次会话：SSO 回调页的 payload 可能属于上一个会话，
    // 立刻用 Cookie 换取当前会话的 CSRF Token，避免首次点赞/回复失败。
    await ApiClient.instance.refreshSession();
    notifyListeners();
  }

  /// 服务端轮换会话时落盘，保证重启后 Cookie 与 CSRF Token 仍然配对。
  ///
  /// `cookie` 为空表示这段会话已经彻底失效（上层已改用 API Token 认证），
  /// 需要把本地残留的 Cookie / CSRF Token 清掉。
  Future<void> _persistRefreshedSession(
    String cookie,
    String? csrfToken,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    if (cookie.isEmpty) {
      _sessionCookie = null;
      await prefs.remove(AppConfig.kSessionCookie);
      await prefs.remove(AppConfig.kCsrfToken);
      return;
    }
    _sessionCookie = cookie;
    await prefs.setString(AppConfig.kSessionCookie, cookie);
    if (csrfToken != null && csrfToken.isNotEmpty) {
      await prefs.setString(AppConfig.kCsrfToken, csrfToken);
    }
  }

  Future<void> logout() async {
    ApiClient.instance.logout();
    _token = null;
    _userId = null;
    _username = null;
    _displayName = null;
    _avatarUrl = null;
    _sessionCookie = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConfig.kToken);
    await prefs.remove(AppConfig.kUserId);
    await prefs.remove(AppConfig.kUsername);
    await prefs.remove(AppConfig.kDisplayName);
    await prefs.remove(AppConfig.kAvatarUrl);
    await prefs.remove(AppConfig.kSessionCookie);
    await prefs.remove(AppConfig.kCsrfToken);
    await prefs.remove(AppConfig.kIgnoredUserIds);
    _ignoredUserIds = {};
    notifyListeners();
  }

  /// 屏蔽 / 取消屏蔽某个用户，并持久化本地屏蔽列表。
  Future<void> setUserIgnored(String userId, bool ignored) async {
    await ForumService.instance.setIgnoreUser(userId, ignored);
    if (ignored) {
      _ignoredUserIds.add(userId);
    } else {
      _ignoredUserIds.remove(userId);
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      AppConfig.kIgnoredUserIds,
      _ignoredUserIds.toList(),
    );
  }

  /// 登录后从服务端拉取当前用户的屏蔽列表并同步本地缓存。
  Future<void> loadIgnoredUsers() async {
    if (!isLoggedIn) return;
    final ids = await ForumService.instance.getIgnoredUserIds();
    if (ids == null) return;
    _ignoredUserIds = ids.toSet();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      AppConfig.kIgnoredUserIds,
      _ignoredUserIds.toList(),
    );
  }
}

/// 外观与偏好设置。
class SettingsState extends ChangeNotifier {
  ThemeMode _themeMode = ThemeMode.system;
  int _themePresetIndex = 0;
  FlexSchemeVariant _themeVariant = FlexSchemeVariant.material3Legacy;
  bool _dynamicColor = true;
  bool _toolbarLabels = true;
  PageTransitionType _pageTransition = PageTransitionType.fadeUpwards;
  bool _haptics = true;
  HapticsLevel _hapticsLevel = HapticsLevel.medium;
  bool _autoCheckUpdate = true;
  bool _showDiscussionTags = true;
  CardTagPosition _cardTagPosition = CardTagPosition.bottomRight;
  bool _showCardExcerpt = true;
  bool _showCheckinBanner = true;
  bool _rememberReadFloor = true;
  bool _testHome = false;
  bool _testUserProfile = false;
  bool _testPostDetail = false;
  bool _testNotifications = false;
  bool _testTags = false;
  List<String> _recentSearches = [];

  ThemeMode get themeMode => _themeMode;
  ThemePreset get themePreset =>
      kThemePresets[_themePresetIndex.clamp(0, kThemePresets.length - 1)];
  int get themePresetIndex =>
      _themePresetIndex.clamp(0, kThemePresets.length - 1);
  FlexSchemeVariant get themeVariant => _themeVariant;
  Color get accentColor => themePreset.primary;
  bool get dynamicColor => _dynamicColor;

  /// 工具栏图标下方是否显示功能名（标题、粗体…）。
  bool get toolbarLabels => _toolbarLabels;
  PageTransitionType get pageTransition => _pageTransition;
  bool get hapticsEnabled => _haptics;
  HapticsLevel get hapticsLevel => _hapticsLevel;
  bool get autoCheckUpdate => _autoCheckUpdate;
  bool get showDiscussionTags => _showDiscussionTags;
  CardTagPosition get cardTagPosition => _cardTagPosition;
  bool get showCardExcerpt => _showCardExcerpt;
  bool get showCheckinBanner => _showCheckinBanner;
  bool get rememberReadFloor => _rememberReadFloor;
  bool get testHome => _testHome;
  bool get testUserProfile => _testUserProfile;
  bool get testPostDetail => _testPostDetail;
  bool get testNotifications => _testNotifications;
  bool get testTags => _testTags;
  List<String> get recentSearches => List.unmodifiable(_recentSearches);

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final mode = prefs.getString(AppConfig.kThemeMode);
    if (mode == 'light') {
      _themeMode = ThemeMode.light;
    } else if (mode == 'dark') {
      _themeMode = ThemeMode.dark;
    } else {
      _themeMode = ThemeMode.system;
    }
    final seedIndex = prefs.getInt(AppConfig.kThemeSeed);
    if (seedIndex != null) {
      _themePresetIndex = seedIndex;
    } else {
      // 旧版只保存了 6 个配色预设的下标，迁移到最接近的新种子色。
      final legacyIndex = prefs.getInt(AppConfig.kThemePreset);
      _themePresetIndex = legacyIndex != null &&
              legacyIndex >= 0 &&
              legacyIndex < kLegacyThemePresetToSeed.length
          ? kLegacyThemePresetToSeed[legacyIndex]
          : 0;
    }
    final variantName = prefs.getString(AppConfig.kThemeVariant);
    _themeVariant = FlexSchemeVariant.values.firstWhere(
      (v) => v.name == variantName,
      orElse: () => FlexSchemeVariant.material3Legacy,
    );
    _dynamicColor = prefs.getBool(AppConfig.kDynamicColor) ?? true;
    _toolbarLabels = prefs.getBool(AppConfig.kToolbarLabels) ?? true;
    final pt = prefs.getString(AppConfig.kPageTransition);
    _pageTransition = PageTransitionType.values.firstWhere(
      (e) => e.name == pt,
      orElse: () => PageTransitionType.slide,
    );
    _haptics = prefs.getBool(AppConfig.kHaptics) ?? true;
    final hapticsLevel = prefs.getString(AppConfig.kHapticsLevel);
    _hapticsLevel = HapticsLevel.values.firstWhere(
      (e) => e.name == hapticsLevel,
      orElse: () => HapticsLevel.medium,
    );
    _autoCheckUpdate = prefs.getBool(AppConfig.kAutoCheckUpdate) ?? true;
    _showDiscussionTags = prefs.getBool(AppConfig.kShowDiscussionTags) ?? true;
    final tagPos = prefs.getString(AppConfig.kCardTagPosition);
    _cardTagPosition = CardTagPosition.values.firstWhere(
      (e) => e.name == tagPos,
      orElse: () => CardTagPosition.bottomRight,
    );
    _showCardExcerpt = prefs.getBool(AppConfig.kShowCardExcerpt) ?? true;
    _showCheckinBanner =
        prefs.getBool(AppConfig.kShowCheckinBanner) ?? true;
    _rememberReadFloor =
        prefs.getBool(AppConfig.kRememberReadFloor) ?? true;
    _testHome = prefs.getBool(AppConfig.kTestHome) ?? false;
    _testUserProfile =
        prefs.getBool(AppConfig.kTestUserProfile) ?? false;
    _testPostDetail = prefs.getBool(AppConfig.kTestPostDetail) ?? false;
    _testNotifications =
        prefs.getBool(AppConfig.kTestNotifications) ?? false;
    _testTags = prefs.getBool(AppConfig.kTestTags) ?? false;
    _recentSearches = prefs.getStringList(AppConfig.kRecentSearches) ?? [];
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppConfig.kThemeMode,
      mode == ThemeMode.light
          ? 'light'
          : mode == ThemeMode.dark
              ? 'dark'
              : 'system',
    );
  }

  Future<void> setThemePreset(int index) async {
    if (index < 0 || index >= kThemePresets.length) return;
    _themePresetIndex = index;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(AppConfig.kThemeSeed, index);
  }

  Future<void> setThemeVariant(FlexSchemeVariant variant) async {
    _themeVariant = variant;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConfig.kThemeVariant, variant.name);
  }

  Future<void> setDynamicColor(bool value) async {
    _dynamicColor = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kDynamicColor, value);
  }

  Future<void> setToolbarLabels(bool value) async {
    _toolbarLabels = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kToolbarLabels, value);
  }

  Future<void> setPageTransition(PageTransitionType type) async {
    _pageTransition = type;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConfig.kPageTransition, type.name);
  }

  Future<void> setHaptics(bool value) async {
    _haptics = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kHaptics, value);
  }

  Future<void> setHapticsLevel(HapticsLevel level) async {
    _hapticsLevel = level;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConfig.kHapticsLevel, level.name);
  }

  Future<void> setAutoCheckUpdate(bool value) async {
    _autoCheckUpdate = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kAutoCheckUpdate, value);
  }

  Future<void> setShowDiscussionTags(bool value) async {
    _showDiscussionTags = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kShowDiscussionTags, value);
  }

  Future<void> setCardTagPosition(CardTagPosition position) async {
    _cardTagPosition = position;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConfig.kCardTagPosition, position.name);
  }

  Future<void> setShowCardExcerpt(bool value) async {
    _showCardExcerpt = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kShowCardExcerpt, value);
  }

  Future<void> setShowCheckinBanner(bool value) async {
    _showCheckinBanner = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kShowCheckinBanner, value);
  }

  Future<void> setRememberReadFloor(bool value) async {
    _rememberReadFloor = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kRememberReadFloor, value);
  }

  Future<void> setTestHome(bool value) async {
    _testHome = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kTestHome, value);
  }

  Future<void> setTestUserProfile(bool value) async {
    _testUserProfile = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kTestUserProfile, value);
  }

  Future<void> setTestPostDetail(bool value) async {
    _testPostDetail = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kTestPostDetail, value);
  }

  Future<void> setTestNotifications(bool value) async {
    _testNotifications = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kTestNotifications, value);
  }

  Future<void> setTestTags(bool value) async {
    _testTags = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConfig.kTestTags, value);
  }

  Future<void> addRecentSearch(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    _recentSearches.remove(q);
    _recentSearches.insert(0, q);
    if (_recentSearches.length > 10) {
      _recentSearches = _recentSearches.sublist(0, 10);
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(AppConfig.kRecentSearches, _recentSearches);
  }

  Future<void> clearRecentSearches() async {
    _recentSearches = [];
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConfig.kRecentSearches);
  }
}
