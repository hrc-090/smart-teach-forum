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

/// 每日一言服务：接入「一言」API（https://hitokoto.cn），按日期缓存。
///
/// 当天第一次需要展示时请求一次，成功后写入本地缓存；后续直接读缓存。
/// 请求失败时退回上一次缓存或内置句子，保证横幅始终有内容可显示。
class DailyQuoteService {
  static const String _api =
      'https://v1.hitokoto.cn/?encode=json&charset=utf-8';

  static const List<DailyQuote> _fallbacks = [
    DailyQuote(text: '种一棵树最好的时间是十年前，其次是现在。', source: '丹比萨·莫约'),
    DailyQuote(text: '生活不是等待风暴过去，而是学会在雨中翩翩起舞。', source: '网络'),
    DailyQuote(text: '星光不问赶路人，时光不负有心人。', source: '网络'),
  ];

  static String _today() {
    final now = DateTime.now();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '${now.year}-$m-$d';
  }

  static DailyQuote _fallback() {
    final idx = DateTime.now().day % _fallbacks.length;
    return _fallbacks[idx];
  }

  /// 取今日一言：优先当天缓存，其次请求接口，失败则用旧缓存/内置句子。
  static Future<DailyQuote> getToday() async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      final date = prefs.getString(AppConfig.kDailyQuoteDate);
      final text = prefs.getString(AppConfig.kDailyQuoteText);
      if (date == _today() && text != null && text.trim().isNotEmpty) {
        return DailyQuote(
          text: text,
          source: prefs.getString(AppConfig.kDailyQuoteSource) ?? '',
        );
      }
    } catch (e, s) {
      AppLogger.instance.swallow('daily_quote', 'readCache', e, s);
    }

    // 测试数据模式不发起任何网络请求。
    if (ApiClient.instance.testDataMode) {
      final q = _fallback();
      await _save(prefs, q);
      return q;
    }

    try {
      final res = await http
          .get(Uri.parse(_api), headers: {'Accept': 'application/json'})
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
            await _save(prefs, q);
            return q;
          }
        }
      }
    } catch (e, s) {
      AppLogger.instance.swallow('daily_quote', 'fetch', e, s);
    }

    // 接口失败：沿用缓存里的旧句子（若有），否则用内置句子。
    try {
      prefs ??= await SharedPreferences.getInstance();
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
    return _fallback();
  }

  static Future<void> _save(
    SharedPreferences? prefs,
    DailyQuote quote,
  ) async {
    try {
      final p = prefs ?? await SharedPreferences.getInstance();
      await p.setString(AppConfig.kDailyQuoteDate, _today());
      await p.setString(AppConfig.kDailyQuoteText, quote.text);
      await p.setString(AppConfig.kDailyQuoteSource, quote.source);
    } catch (e, s) {
      AppLogger.instance.swallow('daily_quote', 'saveCache', e, s);
    }
  }
}
