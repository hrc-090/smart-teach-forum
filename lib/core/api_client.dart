import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'config.dart';
import 'logger.dart';
import 'models.dart';
import 'test_data.dart';

/// API 异常，携带用户可读信息。
class ApiException implements Exception {
  ApiException(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  @override
  String toString() => message;
}

/// 认证结果。
class AuthResult {
  AuthResult({required this.token, required this.userId});

  final String token;
  final String userId;
}

/// Flarum JSON:API 客户端。
///
/// 统一处理认证头、JSON:API 解析、错误与分页。
class ApiClient {
  ApiClient._();

  static final ApiClient instance = ApiClient._();

  http.Client _client = http.Client();

  /// 测试数据模式开启前的真实客户端，关闭时恢复。
  http.Client? _savedClient;

  bool _testDataMode = false;

  /// 是否处于本地测试数据模式（不请求论坛）。
  bool get testDataMode => _testDataMode;

  /// 切换测试数据模式：开启后所有 API 请求交给本地测试数据响应。
  void setTestDataMode(bool enabled) {
    if (_testDataMode == enabled) return;
    _testDataMode = enabled;
    if (enabled) {
      _savedClient = _client;
      _client = MockClient((request) => TestData.instance.handle(request));
      AppLogger.instance.i('api', '测试数据模式已开启，API 请求改走本地数据');
    } else {
      final saved = _savedClient;
      _savedClient = null;
      if (saved != null) _client = saved;
      AppLogger.instance.i('api', '测试数据模式已关闭，恢复真实网络请求');
    }
  }

  /// 仅供测试替换底层 HTTP 客户端（不参与业务逻辑）。
  @visibleForTesting
  set httpClient(http.Client client) {
    if (_testDataMode) {
      _savedClient = client;
    } else {
      _client = client;
    }
  }

  String? _token;

  /// SSO 登录后的会话 Cookie（flarum_session=xxx）。
  String? _sessionCookie;

  /// 会话对应的 CSRF Token（写操作需要）。
  String? _csrfToken;

  /// 服务端轮换会话 Cookie / CSRF Token 时通知上层持久化。
  ///
  /// Flarum 的 CSRF Token 与 `flarum_session` 绑定，Cookie 失效后
  /// `GET /api` 会新建会话并通过 `Set-Cookie` 下发新的 session id；
  /// 若只更新 token 不更新 Cookie，重试仍然会 `csrf_token_mismatch`。
  void Function(String cookie, String? csrfToken)? onSessionRefreshed;

  String? get token => _token;
  String? get sessionCookie => _sessionCookie;
  bool get isLoggedIn =>
      (_token != null && _token!.isNotEmpty) ||
      (_sessionCookie != null && _sessionCookie!.isNotEmpty);

  void setToken(String? token) => _token = token;

  /// 设置 SSO 会话（Cookie + CSRF Token）。
  void setSession(String? cookie, String? csrfToken) {
    _sessionCookie = cookie;
    _csrfToken = csrfToken;
  }

  Map<String, String> get _headers {
    final h = authHeaders;
    h['Content-Type'] = 'application/json';
    return h;
  }

  /// 认证头（不含 Content-Type）。
  ///
  /// 同时携带 API Token（若存在）与会话 Cookie + CSRF Token，
  /// 供 multipart 上传等需要认证的请求使用。
  Map<String, String> get authHeaders {
    final h = <String, String>{
      'Accept': 'application/json',
    };
    if (_token != null && _token!.isNotEmpty) {
      h['Authorization'] = 'Token $_token';
    }
    if (_sessionCookie != null && _sessionCookie!.isNotEmpty) {
      h['Cookie'] = _sessionCookie!;
      if (_csrfToken != null && _csrfToken!.isNotEmpty) {
        h['X-CSRF-Token'] = _csrfToken!;
      }
    }
    return h;
  }

  /// 拼接查询参数（Flarum 使用 page[offset] 这类带方括号的 key，需要保留）。
  static Uri _uri(String path, Map<String, String>? query) {
    final url = path.startsWith('http') ? path : '${AppConfig.apiUrl}$path';
    final uri = Uri.parse(url);
    if (!AppConfig.isForumOrigin(uri)) {
      throw ApiException('请求地址不属于当前论坛');
    }
    if (query == null || query.isEmpty) return uri;
    return uri.replace(queryParameters: {
      ...uri.queryParameters,
      ...query,
    });
  }

  /// 解析响应为 [ApiDocument]。
  ///
  /// [tolerantEmptyBody] 用于写操作：只要状态码是 2xx，就说明服务端已经
  /// 受理成功，此时响应体为空、为 `null`、被代理塞了段 HTML 都不该再抛
  /// 异常。否则「已经保存成功」会被界面误报成「保存失败」——这正是编辑
  /// 回复时反复出现的老问题（服务端 204 / 200 空体，旧代码却当成错误）。
  ApiDocument _parse(http.Response res, {bool tolerantEmptyBody = false}) {
    final ok = res.statusCode >= 200 && res.statusCode < 300;

    // 204 No Content 等「成功但无响应体」的请求直接视为成功，
    // 例如标记全部通知已读（POST /notifications/read）。
    if (res.bodyBytes.isEmpty && ok) {
      return ApiDocument({'data': <dynamic>[]});
    }

    Map<String, dynamic> json;
    try {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('not a JSON:API document');
      }
      json = decoded;
    } catch (e, s) {
      AppLogger.instance.swallow('api_client', '_parse', e, s);
      // 2xx 但响应体不是合法 JSON：写操作按「成功但无返回资源」处理，
      // 读操作仍然报错，避免静默吞掉真正的解析问题。
      if (ok && tolerantEmptyBody) {
        return ApiDocument({'data': <dynamic>[]});
      }
      throw ApiException('服务器返回了无法解析的内容（HTTP ${res.statusCode}）',
          statusCode: res.statusCode);
    }

    final doc = ApiDocument(json);
    doc.indexIncluded();

    // Flarum 用非 2xx + errors 数组表达业务错误。
    if (res.statusCode >= 400) {
      String? code;
      final errs = json['errors'];
      if (errs is List && errs.isNotEmpty) {
        final first = errs.first;
        if (first is Map) {
          code = first['code']?.toString();
        }
      }
      throw ApiException(
        code == 'csrf_token_mismatch'
            ? '登录状态已过期，请重新登录后再试'
            : (doc.error ?? '请求失败（HTTP ${res.statusCode}）'),
        statusCode: res.statusCode,
        code: code,
      );
    }
    return doc;
  }

  /// 所有请求的日志出口：只记方法与路径，不记 Cookie / Token 等凭据。
  Future<ApiDocument> _logged(
    String method,
    String path,
    Future<ApiDocument> Function() action,
  ) async {
    final sw = Stopwatch()..start();
    try {
      final doc = await action();
      final ms = sw.elapsedMilliseconds;
      // 慢请求单独标出来：滑动卡顿常常是某个接口拖了 2-3 秒造成的，
      // 混在普通日志里不容易发现。
      final line = '$method $path ${doc.error ?? "ok"} ${ms}ms';
      if (ms >= 1500) {
        AppLogger.instance.w('api', '慢请求 $line');
      } else {
        AppLogger.instance.i('api', line);
      }
      return doc;
    } catch (e, stack) {
      AppLogger.instance.e(
        'api',
        '$method $path 失败（${sw.elapsedMilliseconds}ms）',
        error: e,
        stack: stack,
      );
      rethrow;
    }
  }

  Future<ApiDocument> get(String path, {Map<String, String>? query}) {
    return _logged('GET', path, () async {
      final res = await _client
          .get(_uri(path, query), headers: _headers)
          .timeout(const Duration(seconds: 20));
      return _parse(res);
    });
  }

  Future<ApiDocument> post(
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) {
    return _logged('POST', path, () => _writeWithCsrfRetry(() => _client
        .post(
          _uri(path, query),
          headers: _headers,
          body: body == null ? null : jsonEncode(body),
        )
        .timeout(const Duration(seconds: 30))));
  }

  Future<ApiDocument> delete(String path) {
    return _logged('DELETE', path, () => _writeWithCsrfRetry(() => _client
        .delete(_uri(path, null), headers: _headers)
        .timeout(const Duration(seconds: 20))));
  }

  Future<ApiDocument> patch(
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) {
    return _logged('PATCH', path, () => _writeWithCsrfRetry(() => _client
        .patch(
          _uri(path, query),
          headers: _headers,
          body: body == null ? null : jsonEncode(body),
        )
        .timeout(const Duration(seconds: 30))));
  }

  /// 写操作统一入口：会话 CSRF Token 过期（`csrf_token_mismatch`）时，
  /// 重新拉取 Token（同时同步服务端轮换后的 Cookie）并自动重试一次。
  Future<ApiDocument> _writeWithCsrfRetry(
    Future<http.Response> Function() perform,
  ) async {
    var res = await perform();
    if (_isCsrfMismatch(res)) {
      // 1) 用当前 Cookie 换一张新票，并同步服务端轮换后的 Cookie。
      if (await refreshSession()) {
        res = await perform();
      }
      // 2) 会话已经彻底失效（换票失败或换完仍不匹配）但还留着 API Token：
      //    Token 认证本身不校验 CSRF，去掉失效的 Cookie / CSRF 头再试一次。
      //    否则「密码登录 + 残留 SSO 会话」会一直 csrf_token_mismatch，
      //    用户只能被迫重新登录。
      if (_isCsrfMismatch(res) && (_token?.isNotEmpty ?? false)) {
        final cookie = _sessionCookie;
        final csrf = _csrfToken;
        var tokenOnlyOk = false;
        _sessionCookie = null;
        _csrfToken = null;
        try {
          res = await perform();
          tokenOnlyOk = res.statusCode < 400;
        } finally {
          if (!tokenOnlyOk) {
            _sessionCookie = cookie;
            _csrfToken = csrf;
          }
        }
        if (tokenOnlyOk) {
          // 坏会话已经确定没用，通知上层从本地清掉，避免后续每个写操作
          // 都要先失败两轮才知道要放弃它。
          onSessionRefreshed?.call('', null);
        }
      }
    }
    // 重试后仍然不匹配，说明会话本身已失效，继续抛原文只会让人以为是
    // 偶发 bug，这里给一个能指导操作的提示。
    if (_isCsrfMismatch(res)) {
      throw ApiException(
        '登录状态已过期，请重新登录后再试',
        statusCode: res.statusCode,
        code: 'csrf_token_mismatch',
      );
    }
    return _parse(res, tolerantEmptyBody: true);
  }

  bool _isCsrfMismatch(http.Response res) {
    if (res.statusCode < 400) return false;
    try {
      final json =
          jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final errs = json['errors'];
      if (errs is List && errs.isNotEmpty && errs.first is Map) {
        final code = (errs.first as Map)['code']?.toString();
        return code == 'csrf_token_mismatch';
      }
    } catch (e, s) {
      AppLogger.instance.swallow('api_client', '_isCsrfMismatch', e, s);
      }
    return false;
  }

  /// 用当前会话 Cookie 重新获取 CSRF Token，并同步服务端轮换后的
  /// `flarum_session`。返回 false 表示拿不到 Token。
  ///
  /// 登录成功后也调用一次：SSO 回调页的 payload 可能来自上一个会话，
  /// 先对齐一次可以避免「刚登录就点赞报 csrf_token_mismatch」。
  Future<bool> refreshSession() async {
    final cookie = _sessionCookie;
    if (cookie == null || cookie.isEmpty) return false;
    final token = await fetchCsrfToken(cookie);
    return token != null && token.isNotEmpty;
  }

  /// 账号密码登录（Flarum /api/token）。
  Future<AuthResult> login(String identification, String password) async {
    final res = await _client
        .post(
          Uri.parse('${AppConfig.apiUrl}/token'),
          headers: {
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'identification': identification,
            'password': password,
          }),
        )
        .timeout(const Duration(seconds: 30));

    Map<String, dynamic> json;
    try {
      json = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (e, s) {
      AppLogger.instance.swallow('api_client', 'login', e, s);
      throw ApiException('登录响应解析失败（HTTP ${res.statusCode}）',
          statusCode: res.statusCode);
    }

    if (res.statusCode >= 400 || json['token'] == null) {
      final errs = json['errors'];
      String msg = '账号或密码错误';
      if (errs is List && errs.isNotEmpty && errs.first is Map) {
        msg = (errs.first as Map)['detail']?.toString() ?? msg;
      }
      throw ApiException(msg, statusCode: res.statusCode);
    }

    final token = json['token'].toString();
    final userId = (json['userId'] ?? '').toString();
    _token = token;
    return AuthResult(token: token, userId: userId);
  }

  void logout() {
    _token = null;
    _sessionCookie = null;
    _csrfToken = null;
  }

  /// 通过已登录的会话 Cookie 请求 `/api`，获取本次会话的 CSRF Token，
  /// 并同步服务端轮换后的 `flarum_session`。返回 null 表示获取失败。
  Future<String?> fetchCsrfToken(String cookie) async {
    if (_sessionCookie == null || _sessionCookie!.isEmpty) {
      _sessionCookie = cookie;
    }
    try {
      final res = await _client.get(
        Uri.parse(AppConfig.apiUrl),
        headers: {
          'Accept': 'application/json',
          'Cookie': cookie,
        },
      ).timeout(const Duration(seconds: 20));
      _syncSessionFromResponse(res);
      return res.headers['x-csrf-token'];
    } catch (e, s) {
      AppLogger.instance.swallow('api_client', 'fetchCsrfToken', e, s);
      return null;
    }
  }

  /// 从 `/api` 响应头同步会话：`Set-Cookie` 里的新 `flarum_session`
  /// 与 `X-CSRF-Token` 必须成对更新，否则下次写操作仍会被判为
  /// `csrf_token_mismatch`。
  void _syncSessionFromResponse(http.Response res) {
    var changed = false;

    final setCookie = res.headers['set-cookie'] ?? '';
    final match = RegExp(r'flarum_session=([^;,\s]+)').firstMatch(setCookie);
    if (match != null) {
      final value = match.group(1)!;
      final current = _sessionCookie ?? '';
      if (!current.contains('flarum_session=$value')) {
        if (current.contains('flarum_session=')) {
          _sessionCookie = current.replaceAll(
            RegExp(r'flarum_session=[^;]*'),
            'flarum_session=$value',
          );
        } else {
          _sessionCookie = current.isEmpty
              ? 'flarum_session=$value'
              : '$current; flarum_session=$value';
        }
        changed = true;
      }
    }

    final token = res.headers['x-csrf-token'];
    if (token != null && token.isNotEmpty && token != _csrfToken) {
      _csrfToken = token;
      changed = true;
    }

    final cookie = _sessionCookie;
    if (changed && cookie != null && cookie.isNotEmpty) {
      onSessionRefreshed?.call(cookie, _csrfToken);
    }
  }

  /// 当前登录用户对象（`/api` 里的 `data.attributes.actor`）。
  ///
  /// Flarum 把当前用户放在 **attributes** 里的内嵌 users 资源里，不是
  /// `relationships.actor`。以前只读 relationships，未登录时那次抓包看着
  /// 一切正常（actor 本来就是 null），登录后却永远拿不到用户——首页的
  /// 签到横幅因此从不出现。
  static Map<String, dynamic>? _actorOf(Map<String, dynamic> raw) {
    final data = raw['data'];
    if (data is! Map) return null;
    final attrs = data['attributes'];
    if (attrs is! Map) return null;
    final actor = attrs['actor'];
    return actor is Map ? Map<String, dynamic>.from(actor) : null;
  }

  /// 当前登录用户的 id：优先 attributes.actor，兼容 relationships.actor。
  static String? _actorIdOf(Map<String, dynamic> raw) {
    final actor = _actorOf(raw);
    final fromAttr = actor?['id']?.toString();
    if (fromAttr != null && fromAttr.isNotEmpty) return fromAttr;

    final data = raw['data'];
    if (data is! Map) return null;
    final rel = data['relationships'];
    if (rel is! Map) return null;
    final actorRel = rel['actor'];
    if (actorRel is! Map) return null;
    final ident = actorRel['data'];
    if (ident is! Map) return null;
    final id = ident['id']?.toString();
    return (id == null || id.isEmpty) ? null : id;
  }

  /// 通过当前会话获取登录用户（含签到等仅本人可见属性）。
  ///
  /// 优先用 `included` 里那份（字段最全，含 groups），拿不到再用
  /// `attributes.actor` 自身；未登录或请求失败返回 null。
  Future<ForumUser?> fetchSessionUser() async {
    try {
      final doc = await get('');
      final userId = _actorIdOf(doc.raw);
      if (userId == null) return null;

      final included = doc.raw['included'];
      if (included is List) {
        for (final inc in included) {
          if (inc is Map &&
              inc['type'] == 'users' &&
              inc['id']?.toString() == userId) {
            return ForumUser.fromJson(Map<String, dynamic>.from(inc));
          }
        }
      }
      final actor = _actorOf(doc.raw);
      if (actor != null) return ForumUser.fromJson(actor);
    } catch (e, s) {
      AppLogger.instance.swallow('api_client', 'fetchSessionUser', e, s);
      // ignore
    }
    return null;
  }

  /// 用已登录的会话 Cookie 请求 `/api`，解析当前登录用户。
  ///
  /// FoF Passport 的 SSO 回调页是「关闭弹窗」脚本（白屏），
  /// 不含 `flarum-json-payload`，因此这里直接读 `/api` 的
  /// `data.attributes.actor`（兼容 relationships.actor）与 `included`
  /// 来兜底获取用户信息。返回 null 表示会话无效或请求失败。
  Future<Map<String, String>?> fetchSessionInfo(String cookie) async {
    try {
      final res = await _client.get(
        Uri.parse(AppConfig.apiUrl),
        headers: {
          'Accept': 'application/json',
          'Cookie': cookie,
        },
      ).timeout(const Duration(seconds: 20));

      final csrf = res.headers['x-csrf-token'] ?? '';
      final json =
          jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final userId = _actorIdOf(json);
      if (userId == null) return null;

      var username = '';
      var displayName = '';
      var avatarUrl = '';
      final included = json['included'];
      if (included is List) {
        for (final inc in included) {
          if (inc is Map &&
              inc['type'] == 'users' &&
              inc['id']?.toString() == userId) {
            final a = inc['attributes'] as Map<String, dynamic>?;
            username = a?['username']?.toString() ?? '';
            displayName = a?['displayName']?.toString() ?? '';
            avatarUrl = a?['avatarUrl']?.toString() ?? '';
            break;
          }
        }
      }
      if (username.isEmpty) {
        final actorAttrs = _actorOf(json)?['attributes'];
        if (actorAttrs is Map) {
          username = actorAttrs['username']?.toString() ?? '';
          displayName = actorAttrs['displayName']?.toString() ?? '';
          avatarUrl = actorAttrs['avatarUrl']?.toString() ?? '';
        }
      }

      return {
        'userId': userId,
        'csrfToken': csrf,
        'username': username,
        'displayName': displayName,
        'avatarUrl': avatarUrl,
      };
    } catch (e, s) {
      AppLogger.instance.swallow('api_client', 'fetchSessionUser', e, s);
      return null;
    }
  }
}
