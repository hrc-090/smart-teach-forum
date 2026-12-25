import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';

/// 一条本地浏览记录（打开过的帖子）。
class BrowseHistoryEntry {
  const BrowseHistoryEntry({
    required this.discussionId,
    required this.title,
    required this.viewedAt,
  });

  final String discussionId;
  final String title;
  final DateTime viewedAt;

  Map<String, dynamic> toJson() => {
        'id': discussionId,
        'title': title,
        'viewedAt': viewedAt.toIso8601String(),
      };

  static BrowseHistoryEntry? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = (raw['id'] ?? '').toString();
    if (id.isEmpty) return null;
    final title = (raw['title'] ?? '').toString();
    final at = DateTime.tryParse((raw['viewedAt'] ?? '').toString());
    return BrowseHistoryEntry(
      discussionId: id,
      title: title.isEmpty ? '未命名主题' : title,
      viewedAt: at ?? DateTime.now(),
    );
  }
}

/// 浏览历史：在本地记录打开过的帖子，供「我的 → 历史记录」展示。
///
/// 只存帖子 id、标题与浏览时间，不上传服务器；最多保留 50 条。
class BrowseHistoryStore extends ChangeNotifier {
  BrowseHistoryStore._();

  static final BrowseHistoryStore instance = BrowseHistoryStore._();

  static const int _maxEntries = 50;

  final List<BrowseHistoryEntry> _entries = [];
  bool _loaded = false;
  bool _loading = false;

  List<BrowseHistoryEntry> get entries => List.unmodifiable(_entries);
  bool get loaded => _loaded;

  Future<void> ensureLoaded() async {
    if (_loaded || _loading) return;
    _loading = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AppConfig.kBrowseHistory);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _entries
            ..clear()
            ..addAll(decoded
                .map(BrowseHistoryEntry.fromJson)
                .whereType<BrowseHistoryEntry>());
        }
      }
      _loaded = true;
      notifyListeners();
    } catch (_) {
      // 本地数据损坏时当作空历史，不影响使用。
      _loaded = true;
      notifyListeners();
    } finally {
      _loading = false;
    }
  }

  /// 记录一次帖子浏览：重复浏览会把该条提到最前并刷新时间。
  Future<void> record(String discussionId, String title) async {
    if (discussionId.isEmpty) return;
    await ensureLoaded();
    _entries.removeWhere((e) => e.discussionId == discussionId);
    _entries.insert(
      0,
      BrowseHistoryEntry(
        discussionId: discussionId,
        title: title.trim().isEmpty ? '未命名主题' : title.trim(),
        viewedAt: DateTime.now(),
      ),
    );
    if (_entries.length > _maxEntries) {
      _entries.removeRange(_maxEntries, _entries.length);
    }
    notifyListeners();
    await _persist();
  }

  Future<void> remove(String discussionId) async {
    await ensureLoaded();
    final before = _entries.length;
    _entries.removeWhere((e) => e.discussionId == discussionId);
    if (_entries.length == before) return;
    notifyListeners();
    await _persist();
  }

  Future<void> clear() async {
    await ensureLoaded();
    _entries.clear();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(AppConfig.kBrowseHistory);
    } catch (_) {
      // 忽略。
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        AppConfig.kBrowseHistory,
        jsonEncode(_entries.map((e) => e.toJson()).toList()),
      );
    } catch (_) {
      // 忽略。
    }
  }
}
