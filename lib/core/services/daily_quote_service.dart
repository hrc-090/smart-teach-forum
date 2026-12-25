import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../api_client.dart';
import '../config.dart';
import '../logger.dart';

/// 每日一言。
class DailyQuote {
  const DailyQuote({required this.text, this.source = ''});

  final String text;
  final String source;
}

/// 每次进入首页请求一言，缓存只用于失败回退。
class DailyQuoteService {
  static const String _api =
      'https://v1.hitokoto.cn/?encode=json&charset=utf-8';

  static const List<DailyQuote> _fallbacks = [
    DailyQuote(text: '种一棵树最好的时间是十年前，其次是现在。', source: '丹比萨·莫约'),
    DailyQuote(text: '生活不是等待风暴过去，而是学会在雨中翩翩起舞。', source: '网络'),
    DailyQuote(text: '星光不问赶路人，时光不负有心人。', source: '网络'),
  ];

  static int _example = 0;

  static Future<DailyQuote> fetch() async {
    if (ApiClient.instance.testDataMode) {
      return _fallbacks[_example++ % _fallbacks.length];
    }

    try {
      final res = await http
          .get(Uri.parse(_api), headers: {
            'Accept': 'application/json',
            'Cache-Control': 'no-cache',
          })
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final body = jsonDecode(utf8.decode(res.bodyBytes));
        if (body is Map) {
          final text = (body['hitokoto'] ?? '').toString().trim();
          if (text.isNotEmpty) {
            final from = (body['from'] ?? '').toString().trim();
            final who = (body['from_who'] ?? '').toString().trim();
            final source = who.isNotEmpty
                ? '$who《$from》'
                : (from.isNotEmpty ? '《$from》' : '');
            final q = DailyQuote(text: text, source: source);
            await _save(q);
            return q;
          }
        }
      }
    } catch (e, s) {
      AppLogger.instance.swallow('daily_quote', 'fetch', e, s);
    }

    // 接口失败：沿用缓存里的旧句子（若有），否则用内置句子。
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString(AppConfig.kDailyQuoteText);
      if (cached != null && cached.trim().isNotEmpty) {
        return DailyQuote(
          text: cached,
          source: prefs.getString(AppConfig.kDailyQuoteSource) ?? '',
        );
      }
    } catch (_) {
      // 忽略。
    }
    return _fallbacks[DateTime.now().day % _fallbacks.length];
  }

  static Future<void> _save(DailyQuote quote) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(AppConfig.kDailyQuoteText, quote.text);
      await p.setString(AppConfig.kDailyQuoteSource, quote.source);
    } catch (e, s) {
      AppLogger.instance.swallow('daily_quote', 'saveCache', e, s);
    }
  }
}
