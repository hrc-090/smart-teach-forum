import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../api_client.dart';
import '../config.dart';
import '../logger.dart';

/// 一条外链的预览信息（对应论坛 datlechin-link-preview 扩展）。
class LinkPreview {
  const LinkPreview({
    required this.url,
    required this.siteName,
    required this.title,
    required this.description,
    required this.image,
  });

  final String url;
  final String siteName;
  final String title;
  final String description;
  final String image;

  /// 站点名优先，拿不到时退回域名（`github.com` 这种）。
  String get domain {
    if (siteName.isNotEmpty) return siteName;
    final host = Uri.tryParse(url)?.host ?? '';
    if (host.isEmpty) return url;
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  /// 有没有值得画成「卡片」的内容。
  ///
  /// 只剩一章域名的结果（反爬 / 需要登录 / 纯前端渲染的站点）画出来是个空
  /// 壳子，不如把正文里原来的链接文字留着。
  bool get hasContent {
    if (description.isNotEmpty || image.isNotEmpty) return true;
    final t = title.trim();
    if (t.isEmpty) return false;
    return t != domain;
  }
}

/// 链接预览抓取。
///
/// 论坛网页版由前端调用 `GET /api/datlechin-link-preview?url=` 拿标题 / 描述 /
/// 缩略图，客户端没有 DOM 也就没有这一步——补上它，正文里的外链才不会只剩
/// 一行光秃秃的蓝色文字。
///
/// 服务端抓取本身有 5 秒 curl 超时，这里再兜一层，避免请求挂住整页渲染。
class LinkPreviewService {
  LinkPreviewService._();

  static final Map<String, Future<LinkPreview?>> _cache =
      <String, Future<LinkPreview?>>{};

  /// 取预览；失败返回 null（同样进缓存，滚动来回不会反复重试）。
  static Future<LinkPreview?> fetch(String url) {
    final key = url.trim();
    if (key.isEmpty) return Future<LinkPreview?>.value();
    return _cache.putIfAbsent(key, () => _request(key));
  }

  /// 仅供测试：塞一条固定结果，免得测试真的去打论坛接口。
  @visibleForTesting
  static void debugSeed(String url, LinkPreview preview) {
    _cache[url.trim()] = Future<LinkPreview?>.value(preview);
  }

  static Future<LinkPreview?> _request(String url) async {
    // 测试数据模式下不发起任何网络请求。
    if (ApiClient.instance.testDataMode) return null;
    // 1) 先问论坛：服务端抓取对不少站点比自己抓更稳（有缓存、有代理）。
    final fromForum = await _fromForum(url);
    if (fromForum != null) return fromForum;

    // 2) 论坛也拿不到（SPA、反爬站，接口只回一串 null）时自己抓一次网页，
    //    从 <title> / og:description 里取真正的文字，而不是只显示一个域名。
    final direct = await _fetchDirect(url);
    if (direct != null) return direct;

    // 3) 实在什么都没有，退回域名卡：至少让人知道这里有链接、点得进去。
    final host = _hostOf(url);
    if (host.isEmpty) return null;
    return LinkPreview(
      url: url,
      siteName: '',
      title: host,
      description: '',
      image: '',
    );
  }

  /// 论坛 `datlechin-link-preview` 接口。拿不到有信息量的内容时返回 null。
  static Future<LinkPreview?> _fromForum(String url) async {
    try {
      final uri =
          Uri.parse('${AppConfig.apiUrl}/datlechin-link-preview').replace(
        queryParameters: <String, String>{'url': url},
      );
      final res = await http.get(uri, headers: const <String, String>{
        'Accept': 'application/json',
      }).timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return null;

      final map = jsonDecode(utf8.decode(res.bodyBytes));
      if (map is! Map) return null;
      if (map['error'] != null) return null;

      final siteName = _text(map['site_name']);
      final description = _text(map['description']);
      final image = _text(map['image']);
      final title = _text(map['title']);

      if (title.isEmpty) return null;

      // 标题就是域名 / 链接本身，又没有描述和图：卡片只会把正文里的链接
      // 再抄一遍（很多 SPA 的 <title> 就是域名），交给下面自己抓网页。
      if (_isBareTitle(title, url, siteName) &&
          description.isEmpty &&
          image.isEmpty) {
        return null;
      }

      return LinkPreview(
        url: url,
        siteName: siteName,
        title: title,
        description: description,
        image: image,
      );
    } catch (e, s) {
      AppLogger.instance.swallow('link_preview_service', 'unknown', e, s);
      return null;
    }
  }

  /// 直接抓网页，从 `og:*` / `<meta name="description">` / `<title>` 取文字。
  ///
  /// 只读前 400 KB，够覆盖 `<head>`；遇到 GBK 系编码直接放弃（Dart 没有内置
  /// 解码表，硬解只会出一屏乱码，不如退回域名卡）。
  static Future<LinkPreview?> _fetchDirect(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return null;
    }
    final client = http.Client();
    try {
      final req = http.Request('GET', uri)
        ..headers.addAll(const <String, String>{
          // 不少站点直接拒绝非浏览器 UA（返回 403 或空白页）。
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
              'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 '
              'Safari/537.36',
          'Accept': 'text/html,application/xhtml+xml',
          'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        });
      final res = await client.send(req).timeout(const Duration(seconds: 8));
      if (res.statusCode < 200 || res.statusCode >= 300) return null;

      final type = (res.headers['content-type'] ?? '').toLowerCase();
      if (type.isNotEmpty && !type.contains('html')) return null;

      final bytes = <int>[];
      await for (final chunk
          in res.stream.timeout(const Duration(seconds: 8))) {
        bytes.addAll(chunk);
        if (bytes.length >= 400 * 1024) break;
      }
      final body = _decodeBody(Uint8List.fromList(bytes), type);
      if (body.isEmpty) return null;
      return _fromHtml(url, body);
    } catch (e, s) {
      AppLogger.instance.swallow('link_preview_service', 'unknown', e, s);
      return null;
    } finally {
      client.close();
    }
  }

  /// 从网页 HTML 里取标题 / 描述 / 缩略图。只扫前 20 KB（够覆盖 `<head>`），
  /// 正文再长也不影响；取不到任何文字时返回 null。
  @visibleForTesting
  static LinkPreview? parseHtml(String url, String html) =>
      _fromHtml(url, html);

  static LinkPreview? _fromHtml(String url, String html) {
    final head = html.length > 20000 ? html.substring(0, 20000) : html;

    final title = _meta(head, 'og:title') ??
        _meta(head, 'twitter:title') ??
        _tagText(head, 'title') ??
        '';
    final description = _meta(head, 'og:description') ??
        _meta(head, 'description') ??
        _meta(head, 'twitter:description') ??
        '';
    final image = _resolve(_meta(head, 'og:image') ?? '', Uri.tryParse(url));
    final siteName = _meta(head, 'og:site_name') ?? '';

    if (title.isEmpty && description.isEmpty) return null;
    // 标题只是域名时，用描述开头顶上，别让卡片等于一条链接。
    final isBare = _isBareTitle(title, url, siteName);
    return LinkPreview(
      url: url,
      siteName: siteName,
      title:
          isBare ? (description.isEmpty ? _hostOf(url) : description) : title,
      description: isBare ? '' : description,
      image: image,
    );
  }

  static String _decodeBody(Uint8List bytes, String contentType) {
    final charset = RegExp(r'charset=([\w-]+)', caseSensitive: false)
            .firstMatch(contentType)
            ?.group(1)
            ?.toLowerCase() ??
        '';
    if (charset.startsWith('gb')) return '';
    try {
      return utf8.decode(bytes);
    } catch (e, s) {
      AppLogger.instance.swallow('link_preview_service', 'unknown', e, s);
      return utf8.decode(bytes, allowMalformed: true);
    }
  }

  /// 取 `<meta property|name="key" content="…">`，属性顺序不限。
  static String? _meta(String html, String key) {
    final tagRe = RegExp(
      "<meta\\b[^>]*\\b(?:property|name|itemprop)\\s*=\\s*[\"']"
      "${RegExp.escape(key)}[\"'][^>]*>",
      caseSensitive: false,
    );
    final tag = tagRe.firstMatch(html)?.group(0);
    if (tag == null) return null;
    final content = RegExp(
      "content\\s*=\\s*([\"'])([\\s\\S]*?)\\1",
      caseSensitive: false,
    ).firstMatch(tag)?.group(2);
    final text = _cleanText(content ?? '');
    return text.isEmpty ? null : text;
  }

  /// 取某个标签的文字内容（这里只用来取 `<title>`）。
  static String? _tagText(String html, String tag) {
    final m = RegExp('<$tag\\b[^>]*>([\\s\\S]*?)</$tag>', caseSensitive: false)
        .firstMatch(html);
    final text = _cleanText(m?.group(1) ?? '');
    return text.isEmpty ? null : text;
  }

  static String _cleanText(String raw) {
    var out = raw
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    out = _decodeEntities(out);
    out = _stripInvisible(out);
    return out.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// 去掉零宽 / 方向控制字符。
  ///
  /// 飞书表单这类页面 `<title>` 里只有一个 `&#8206;`（LRM），看着是空白却
  /// 能通过「非空」判断，于是一张卡只剩域名——正文里等于白占一块。
  static String _stripInvisible(String text) {
    return text
        .replaceAll(
          RegExp(r'[\u200B-\u200F\u202A-\u202E\u2060-\u2064\uFEFF\u00AD]'),
          '',
        )
        .trim();
  }

  static String _decodeEntities(String text) {
    var out = text;
    const named = <String, String>{
      'amp': '&',
      'lt': '<',
      'gt': '>',
      'quot': '"',
      'apos': "'",
      'nbsp': ' ',
      'hellip': '…',
      'mdash': '—',
      'ndash': '–',
      'middot': '·',
      'ldquo': '“',
      'rdquo': '”',
      'lsquo': '‘',
      'rsquo': '’',
    };
    out = out.replaceAllMapped(RegExp(r'&([a-zA-Z]+);'), (m) {
      final key = (m.group(1) ?? '').toLowerCase();
      return named[key] ?? m.group(0)!;
    });
    out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '');
      return code == null ? m.group(0)! : String.fromCharCode(code);
    });
    out = out.replaceAllMapped(RegExp(r'&#[xX]([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '', radix: 16);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    });
    return out;
  }

  /// 把 `og:image` 这类相对地址补成绝对地址。
  static String _resolve(String value, Uri? base) {
    if (value.isEmpty) return '';
    final uri = Uri.tryParse(value);
    if (uri == null) return '';
    if (uri.hasScheme) return value;
    if (base == null) return '';
    return base.resolveUri(uri).toString();
  }

  /// 取域名（去掉 www.），拿不到时返回空串。
  static String _hostOf(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  /// 判断标题是否只是「域名 / 链接本身」这种没有信息量的内容。
  @visibleForTesting
  static bool isBareTitle(String title, String url, String siteName) =>
      _isBareTitle(title, url, siteName);

  static bool _isBareTitle(String title, String url, String siteName) {
    String norm(String value) => value
        .toLowerCase()
        .replaceAll(RegExp(r'^https?://'), '')
        .replaceAll(RegExp(r'/+$'), '')
        .trim();

    final t = norm(title);
    if (t.isEmpty) return true;
    final host = norm(Uri.tryParse(url)?.host ?? '');
    if (host.isNotEmpty && (t == host || t == norm(url))) return true;
    if (siteName.isNotEmpty && t == norm(siteName)) return true;
    return false;
  }

  static String _text(dynamic value) {
    if (value is! String) return '';
    return _stripInvisible(value.replaceAll(RegExp(r'\s+'), ' '));
  }
}
