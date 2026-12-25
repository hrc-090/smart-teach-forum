import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../logger.dart';

/// AI 请求异常，携带用户可读信息。
class AiException implements Exception {
  AiException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// AI 总结服务：直接请求用户配置的 OpenAI 兼容接口。
///
/// 不走论坛 [ApiClient]，避免携带论坛登录态与 Cookie；也不写入日志里的
/// API Key 等敏感信息。
class AiService {
  AiService._();

  static final AiService instance = AiService._();

  static const String _systemPrompt = '你是一个论坛帖子总结助手。'
      '请用简体中文总结用户提供的帖子内容（包含楼主与回复），严格使用 Markdown 输出：\n'
      '## 核心主题\n用 1-2 句话概括。\n\n'
      '## 关键要点\n- 要点一\n- 要点二（3-6 条）\n\n'
      '## 结论或后续\n如有明确结论、待解决问题或后续行动，简要说明；没有可省略。\n\n'
      '格式要求：每个部分之间必须保留一个空行；部分标题必须使用 `## 标题` 的 Markdown '
      '标题语法，不要用加粗文字代替标题；只依据给定内容，不要编造；不要输出与总结无关的寒暄。';

  /// 规范化 Base URL：去掉末尾斜杠；只填了域名时补上 `/v1`。
  static String normalizeBaseUrl(String raw) {
    var base = raw.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    final uri = Uri.tryParse(base);
    if (uri == null || uri.host.isEmpty) {
      throw AiException('Base URL 格式不正确');
    }
    if (uri.path.isEmpty || uri.path == '/') {
      base = '$base/v1';
    }
    return base;
  }

  Uri _endpoint(String baseUrl, String path) {
    return Uri.parse('${normalizeBaseUrl(baseUrl)}$path');
  }

  Future<String> summarize({
    required String title,
    required String content,
    required String baseUrl,
    required String apiKey,
    required String model,
  }) async {
    _validateSummaryArgs(baseUrl: baseUrl, apiKey: apiKey, model: model);

    final body = jsonEncode(<String, dynamic>{
      'model': model.trim(),
      'messages': _summaryMessages(title, content),
      'temperature': 0.3,
      'stream': false,
    });

    final sw = Stopwatch()..start();
    http.Response res;
    try {
      res = await http
          .post(
            _endpoint(baseUrl, '/chat/completions'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': 'Bearer ${apiKey.trim()}',
            },
            body: body,
          )
          .timeout(const Duration(seconds: 120));
    } on TimeoutException {
      throw AiException('请求超时，请检查网络或稍后重试');
    } catch (e, s) {
      AppLogger.instance.swallow('ai_service', 'summarize', e, s);
      throw AiException('请求失败：$e');
    }

    AppLogger.instance.i(
      'ai',
      'POST /chat/completions ${res.statusCode} ${sw.elapsedMilliseconds}ms',
    );

    final text = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AiException(_errorMessage(res.statusCode, text));
    }

    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (e, s) {
      AppLogger.instance.swallow('ai_service', 'summarize.parse', e, s);
      throw AiException('返回内容无法解析（HTTP ${res.statusCode}）');
    }
    if (decoded is! Map) throw AiException('返回内容格式不正确');

    final choices = decoded['choices'];
    if (choices is List && choices.isNotEmpty) {
      final first = choices.first;
      if (first is Map) {
        final msg = first['message'];
        if (msg is Map) {
          final content = msg['content'];
          if (content is String && content.trim().isNotEmpty) {
            return content.trim();
          }
          // 部分兼容接口把 content 拆成数组片段。
          if (content is List) {
            final joined = content
                .whereType<Map>()
                .map((e) => (e['text'] ?? '').toString())
                .join()
                .trim();
            if (joined.isNotEmpty) return joined;
          }
        }
      }
    }
    throw AiException('模型没有返回总结内容，请更换模型后重试');
  }

  /// 流式生成总结：逐段抛出模型返回的增量文本（SSE `delta.content`）。
  ///
  /// [client] 仅供测试注入，正式调用走默认 HTTP 客户端。
  Stream<String> summarizeStream({
    required String title,
    required String content,
    required String baseUrl,
    required String apiKey,
    required String model,
    http.Client? client,
  }) async* {
    _validateSummaryArgs(baseUrl: baseUrl, apiKey: apiKey, model: model);

    final body = jsonEncode(<String, dynamic>{
      'model': model.trim(),
      'messages': _summaryMessages(title, content),
      'temperature': 0.3,
      'stream': true,
    });

    final sw = Stopwatch()..start();
    final httpClient = client ?? http.Client();
    try {
      final request = http.Request(
        'POST',
        _endpoint(baseUrl, '/chat/completions'),
      )
        ..headers.addAll({
          'Content-Type': 'application/json',
          'Accept': 'text/event-stream',
          'Authorization': 'Bearer ${apiKey.trim()}',
        })
        ..body = body;

      http.StreamedResponse response;
      try {
        response = await httpClient
            .send(request)
            .timeout(const Duration(seconds: 120));
      } on TimeoutException {
        throw AiException('请求超时，请检查网络或稍后重试');
      } catch (e, s) {
        AppLogger.instance.swallow('ai_service', 'summarizeStream.send', e, s);
        throw AiException('请求失败：$e');
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final errText = await response.stream
            .transform(const Utf8Decoder(allowMalformed: true))
            .join()
            .timeout(const Duration(seconds: 20), onTimeout: () => '');
        throw AiException(_errorMessage(response.statusCode, errText));
      }

      AppLogger.instance.i(
        'ai',
        'POST /chat/completions stream ${response.statusCode} '
            '${sw.elapsedMilliseconds}ms',
      );

      var gotAny = false;
      final lines = response.stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .timeout(const Duration(seconds: 90));

      try {
        await for (final line in lines) {
          final trimmed = line.trim();
          if (trimmed.isEmpty || trimmed.startsWith(':')) continue;
          if (!trimmed.startsWith('data:')) continue;
          final payload = trimmed.substring(5).trim();
          if (payload.isEmpty || payload == '[DONE]') continue;

          dynamic decoded;
          try {
            decoded = jsonDecode(payload);
          } catch (_) {
            continue;
          }
          if (decoded is Map && decoded['error'] != null) {
            final err = decoded['error'];
            final msg = err is Map
                ? (err['message'] ?? '').toString().trim()
                : err.toString().trim();
            throw AiException(
              '请求失败：${msg.isEmpty ? '服务返回错误' : msg}',
            );
          }
          final piece = _extractStreamDelta(decoded);
          if (piece.isNotEmpty) {
            gotAny = true;
            yield piece;
          }
        }
      } on TimeoutException {
        throw AiException('响应超时，请稍后重试');
      }

      if (!gotAny) {
        throw AiException('模型没有返回总结内容，请更换模型后重试');
      }
    } on AiException {
      rethrow;
    } on TimeoutException {
      throw AiException('请求超时，请检查网络或稍后重试');
    } catch (e, s) {
      AppLogger.instance.swallow('ai_service', 'summarizeStream', e, s);
      throw AiException('请求失败：$e');
    } finally {
      httpClient.close();
    }
  }

  void _validateSummaryArgs({
    required String baseUrl,
    required String apiKey,
    required String model,
  }) {
    if (apiKey.trim().isEmpty) throw AiException('请先配置 API Key');
    if (baseUrl.trim().isEmpty) throw AiException('请先配置 Base URL');
    if (model.trim().isEmpty) throw AiException('请先选择模型');
  }

  List<Map<String, String>> _summaryMessages(String title, String content) {
    return [
      {'role': 'system', 'content': _systemPrompt},
      {
        'role': 'user',
        'content': '帖子标题：${title.trim().isEmpty ? '（无标题）' : title.trim()}'
            '\n\n帖子内容：\n$content',
      },
    ];
  }

  /// 从一条流式 chunk JSON 中取出增量文本。
  String _extractStreamDelta(dynamic decoded) {
    if (decoded is! Map) return '';
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) return '';
    final first = choices.first;
    if (first is! Map) return '';

    final delta = first['delta'];
    if (delta is Map) {
      final content = delta['content'];
      if (content is String) return content;
      if (content is List) return _joinContentParts(content);
    }
    // 部分兼容接口即使 stream=true 也返回完整 message。
    final message = first['message'];
    if (message is Map) {
      final content = message['content'];
      if (content is String) return content;
      if (content is List) return _joinContentParts(content);
    }
    final text = first['text'];
    if (text is String) return text;
    return '';
  }

  String _joinContentParts(List parts) {
    final buffer = StringBuffer();
    for (final part in parts) {
      if (part is Map) {
        final t = part['text'];
        if (t is String) buffer.write(t);
      }
    }
    return buffer.toString();
  }

  /// 拉取该服务商可用的模型 id 列表。
  Future<List<String>> listModels({
    required String baseUrl,
    required String apiKey,
  }) async {
    if (apiKey.trim().isEmpty) throw AiException('请先填写 API Key');
    if (baseUrl.trim().isEmpty) throw AiException('请先填写 Base URL');
    http.Response res;
    try {
      res = await http.get(
        _endpoint(baseUrl, '/models'),
        headers: {
          'Accept': 'application/json',
          'Authorization': 'Bearer ${apiKey.trim()}',
        },
      ).timeout(const Duration(seconds: 25));
    } on TimeoutException {
      throw AiException('获取模型列表超时');
    } catch (e, s) {
      AppLogger.instance.swallow('ai_service', 'listModels', e, s);
      throw AiException('获取模型列表失败：$e');
    }

    final text = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AiException(_errorMessage(res.statusCode, text));
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (e, s) {
      AppLogger.instance.swallow('ai_service', 'listModels.parse', e, s);
      throw AiException('模型列表无法解析');
    }
    final list = <String>[];
    if (decoded is Map && decoded['data'] is List) {
      for (final item in decoded['data'] as List) {
        if (item is Map) {
          final id = (item['id'] ?? '').toString().trim();
          if (id.isNotEmpty) list.add(id);
        }
      }
    }
    if (list.isEmpty) throw AiException('接口没有返回可用模型');
    list.sort();
    return list;
  }

  /// 发送一条极短的请求验证配置是否可用。
  Future<String> testConnection({
    required String baseUrl,
    required String apiKey,
    required String model,
  }) async {
    if (apiKey.trim().isEmpty) throw AiException('请先填写 API Key');
    if (baseUrl.trim().isEmpty) throw AiException('请先填写 Base URL');
    if (model.trim().isEmpty) throw AiException('请先选择模型');

    http.Response res;
    try {
      res = await http
          .post(
            _endpoint(baseUrl, '/chat/completions'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': 'Bearer ${apiKey.trim()}',
            },
            body: jsonEncode(<String, dynamic>{
              'model': model.trim(),
              'messages': [
                {'role': 'user', 'content': '回复 ok'},
              ],
              'max_tokens': 8,
              'stream': false,
            }),
          )
          .timeout(const Duration(seconds: 40));
    } on TimeoutException {
      throw AiException('请求超时');
    } catch (e, s) {
      AppLogger.instance.swallow('ai_service', 'testConnection', e, s);
      throw AiException('请求失败：$e');
    }
    final text = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AiException(_errorMessage(res.statusCode, text));
    }
    return '连接成功，模型响应正常';
  }

  String _errorMessage(int status, String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is Map) {
          final msg = (err['message'] ?? '').toString().trim();
          if (msg.isNotEmpty) return '请求失败（HTTP $status）：$msg';
        }
        final msg = (decoded['message'] ?? '').toString().trim();
        if (msg.isNotEmpty) return '请求失败（HTTP $status）：$msg';
      }
    } catch (_) {
      // 非 JSON 错误体，退回原始文本片段。
    }
    final snippet = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    final short = snippet.length > 160 ? snippet.substring(0, 160) : snippet;
    return short.isEmpty ? '请求失败（HTTP $status）' : '请求失败（HTTP $status）：$short';
  }
}
