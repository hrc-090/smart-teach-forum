import 'package:flutter/material.dart';
import 'package:markdown/markdown.dart' as md;

import 'config.dart';
import 'text_format.dart';
import './logger.dart';

export 'text_format.dart';

/// 预编译的正则常量。
///
/// Dart 中在方法体内直接写 RegExp(r'...') 会在每次调用时新建一个正则对象，
/// 列表滚动时逐卡片解析 HTML 会造成明显的 GC 压力与卡顿。集中提为顶层
/// final，全局复用。
// ---- 正文 HTML 预处理（BBCode 扩展 / 网盘卡片等）----
final RegExp _reScriptBlock =
    RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false);
final RegExp _reCloudBtn =
    RegExp(r'<cloudbtn\b([^>]*)>[\s\S]*?</cloudbtn>', caseSensitive: false);
final RegExp _reCiteOpen = RegExp(r'<cite\b', caseSensitive: false);
final RegExp _reCiteClose = RegExp(r'</cite>', caseSensitive: false);
final RegExp _reInput = RegExp(r'<input\b[^>]*>', caseSensitive: false);

// ---- 网盘卡片（imeepo 云盘扩展）----
// 扩展有兩種输出形态，必须都认，否则其中一种会原样吐成「| 密码 + 空链接」：
//   A) <div class="imeepo_cloud cloud_lz">…<cloudbtn href="…">…</cloudbtn></div>
//   B) <div class="imeepo_cloud cloud_ty">…<a class="cloud_button" href="…">…</a></div>
final RegExp _reCloudCardA = RegExp(
  r'<div[^>]*class="[^"]*imeepo_cloud[^"]*"[^>]*>([\s\S]*?)<cloudbtn\b[^>]*href="([^"]*)"[^>]*>[\s\S]*?</cloudbtn>\s*</div>',
  caseSensitive: false,
);
final RegExp _reCloudCardB = RegExp(
  r'<div[^>]*class="[^"]*imeepo_cloud[^"]*"[^>]*>([\s\S]*?)<a\b([^>]*cloud_button[^>]*)>[\s\S]*?</div>',
  caseSensitive: false,
);
final RegExp _reCloudTitle =
    RegExp(r'cloud_title"[^>]*>([\s\S]*?)</div>', caseSensitive: false);
final RegExp _reCloudPwd = RegExp(
    r'<span class="cloud_text"></span>([\s\S]*?)</span>',
    caseSensitive: false);
final RegExp _reCloudType =
    RegExp(r'class="[^"]*imeepo_cloud\s+cloud_(\w+)', caseSensitive: false);

// ---- 媒体嵌入（s9e/mediaembed：B站、网易云等）----
// 形如：<span data-s9e-mediaembed="bilibili" …><span …><iframe src="//…"></iframe></span></span>
final RegExp _reS9eEmbed = RegExp(
  r'<span[^>]*\bdata-s9e-mediaembed="([^"]+)"[^>]*>[\s\S]*?<iframe[^>]*\bsrc="([^"]+)"[\s\S]*?</iframe>[\s\S]*?</span>\s*</span>',
  caseSensitive: false,
);
// 兜底的裸 iframe（无 s9e 包裹时）。
final RegExp _reIframe = RegExp(
    r'<iframe[^>]*\bsrc="([^"]+)"[^>]*>[\s\S]*?</iframe>',
    caseSensitive: false);

// ---- 板块标签（Flarum TagMention）----
// 形如：<a href="…/t/announcement" data-id="17" class="TagMention TagMention--colored"
//        style="--color:#ea0bbe"><span class="TagMention-text">
//        <i class="icon fas fa-bullhorn"></i>公告</span></a>
// flutter_html 不认 `--color` 变量，`<i>` 也只是空占位，结果是一串灰字链接。
// 转成占位节点，由渲染层画成「圆形色底 + 图标 + 名称」的 App 风格胶囊。
final RegExp _reTagMention = RegExp(
  r'<a\b([^>]*\bclass="[^"]*TagMention[^"]*"[^>]*)>([\s\S]*?)</a>',
  caseSensitive: false,
);
final RegExp _reHrefAttr = RegExp(r'href="([^"]*)"', caseSensitive: false);
final RegExp _reCssColorVar =
    RegExp(r'--color:\s*(#[0-9a-fA-F]{3,8})', caseSensitive: false);
final RegExp _reFaClass = RegExp(r'\bfa-([a-z0-9-]+)', caseSensitive: false);
final RegExp _reTagMentionText = RegExp(
  r'<span[^>]*class="[^"]*TagMention-text[^"]*"[^>]*>([\s\S]*?)</span>',
  caseSensitive: false,
);

// ---- 块级占位节点（渲染时必须脱离 RichText）----
// flutter_html 2.x 的 customRender 会把返回的 Widget 一律包成 WidgetSpan，
// 而 Android 的 PlatformView（WebView）在 WidgetSpan / RichText 里收不到
// 触摸事件，表现为「B站窗口态点不动、网易云不出声」。所以这些节点在渲染层
// 要按块切开，作为 Column 的兄弟节点参与正常布局。
final RegExp _reBlockNode = RegExp(
  r'<span class="st-(embed|cloud|img|github|alert|details|code)"([^>]*)></span>',
  caseSensitive: false,
);

// ---- 纯图片段落 ----
// 论坛的图片基本都是 FancyBox 包裹的独立段落（`<p><a href="…png"><img></a></p>`）。
// 图片留在 RichText 里会被 flutter_html 包成 WidgetSpan：行高按文字行计算，
// 图片下方因此多出一条空白（正文 TextStyle 带 height 时更明显），大图宽度
// 也不受控。这里把「整段只有图片」的段落换成占位节点，渲染层按普通图片布局。
/// 一个段落（内部不再嵌套 p / div）。
///
/// 以前只匹配「内容全是空白、链接、图片、换行」的段落，图文混排（958 的
/// 「两行说明 + <br> + 图」）整段漏给 flutter_html，图片又被包成 WidgetSpan，
/// 下方多出一大条空白。现在放宽到所有叶子段落，由 [_imageBlockPlaceholder]
/// 决定拆不拆。
final RegExp _reImageBlock = RegExp(
  r'<(p|div)\b[^>]*>((?:(?!</?(?:p|div)\b)[\s\S])*)</\1>',
  caseSensitive: false,
);

// ---- 警告框（BBCode 扩展 [CSUCCESS] / [CWARNING] 等）----
// 论坛输出两层 div：外层 `#aaalertbody`，内层 `.bbalert-box` / `.aaalert`。
// 网页版靠 CSS 画成「左边一道色条 + 标题 + 消息」，交给 flutter_html 只会摊平成
// 一行「标题: 消息」。整块换成占位节点，由渲染层画成卡片。
final RegExp _reAlertBody = RegExp(
  r'<div\b[^>]*id="aaalertbody"[^>]*>\s*<div\b([^>]*)>([\s\S]*?)</div>\s*</div>',
  caseSensitive: false,
);
final RegExp _reAlertDiv = RegExp(
  r'<div\b([^>]*\bclass="(?:bbalert-box[^"]*|aaalert)"[^>]*)>([\s\S]*?)</div>',
  caseSensitive: false,
);
final RegExp _reImgTag = RegExp(r'<img\b[^>]*>', caseSensitive: false);
final RegExp _reImgAltAttr = RegExp(r'\balt="([^"]*)"', caseSensitive: false);
final RegExp _reAnchorHrefTag =
    RegExp(r'<a\b[^>]*href="([^"]*)"', caseSensitive: false);

// ---- 链接预览（datlechin-link-preview 扩展）----
// 论坛网页版会把正文里的外链渲染成「缩略图 + 标题 + 描述 + 域名」的卡片，
// 客户端只能拿到原始 <a>，不补这一步就只剩一行干瘪的蓝色文字。
/// 可能单独承载一个外链的块：段落，以及 `h1`~`h6` 标题。
///
/// 帖子 3832 的「立即体验 >>> https://…」写在 `<h2>` 里，只扫 `<p>` 会整段
/// 漏掉，链接就一直没有预览卡。
final RegExp _reLinkContainer = RegExp(
  r'<(?:p|h[1-6])\b[^>]*>[\s\S]*?</(?:p|h[1-6])>',
  caseSensitive: false,
);
final RegExp _reAnchor =
    RegExp(r'<a\b([^>]*)>([\s\S]*?)</a>', caseSensitive: false);
final RegExp _reHrefHttp =
    RegExp(r'href="(https?://[^"]+)"', caseSensitive: false);
final RegExp _reImageExt = RegExp(
  r'\.(png|jpe?g|gif|webp|bmp|avif|svg)(\?|#|$)',
  caseSensitive: false,
);

/// 一篇正文最多补几张预览卡：再多会把正文挤成「链接展览」。
const int _maxLinkPreviews = 4;
final RegExp _reBlockWrapperTag = RegExp(
  r'</?(?:p|div|span|section|br)\b[^>]*>',
  caseSensitive: false,
);

/// 正文切分后的一个渲染单元。
///
/// [html] 非空表示普通 HTML 片段，交给 flutter_html；[embed] / [cloud] 非空
/// 表示该段要换成原生控件（WebView 播放器 / 网盘卡片），必须放在 RichText
/// 之外，否则平台视图无法交互。
class HtmlBlock {
  const HtmlBlock.html(this.html)
      : embed = null,
        cloud = null,
        link = null,
        image = null,
        images = null,
        github = null,
        alert = null,
        details = null,
        code = null;

  const HtmlBlock.embed(this.embed)
      : html = '',
        cloud = null,
        link = null,
        image = null,
        images = null,
        github = null,
        alert = null,
        details = null,
        code = null;

  const HtmlBlock.cloud(this.cloud)
      : html = '',
        embed = null,
        link = null,
        image = null,
        images = null,
        github = null,
        alert = null,
        details = null,
        code = null;

  const HtmlBlock.link(this.link)
      : html = '',
        embed = null,
        cloud = null,
        image = null,
        images = null,
        github = null,
        alert = null,
        details = null,
        code = null;

  const HtmlBlock.image(this.image)
      : html = '',
        embed = null,
        cloud = null,
        link = null,
        images = null,
        github = null,
        alert = null,
        details = null,
        code = null;

  const HtmlBlock.github(this.github)
      : html = '',
        embed = null,
        cloud = null,
        link = null,
        image = null,
        images = null,
        alert = null,
        details = null,
        code = null;

  /// 连续多张图（中间没有文字）合并成一组，用来画横向滑动。
  const HtmlBlock.imageGroup(this.images)
      : html = '',
        embed = null,
        cloud = null,
        link = null,
        image = null,
        github = null,
        alert = null,
        details = null,
        code = null;

  /// 论坛警告框（`[CSUCCESS]` 这类 BBCode 的输出）。
  const HtmlBlock.alert(this.alert)
      : html = '',
        embed = null,
        cloud = null,
        link = null,
        image = null,
        images = null,
        github = null,
        details = null,
        code = null;

  /// 独立成块的代码（`<pre><code>`）。
  const HtmlBlock.code(this.code)
      : html = '',
        embed = null,
        cloud = null,
        link = null,
        image = null,
        images = null,
        github = null,
        alert = null,
        details = null;

  /// 折叠块（`[details]` BBCode 的输出），内容默认收起。
  const HtmlBlock.details(this.details)
      : html = '',
        embed = null,
        cloud = null,
        link = null,
        image = null,
        images = null,
        github = null,
        alert = null,
        code = null;

  final String html;
  final EmbedInfo? embed;
  final CloudInfo? cloud;
  final LinkPreviewInfo? link;
  final PostImage? image;
  final List<PostImage>? images;
  final GithubInfo? github;
  final AlertInfo? alert;
  final DetailsInfo? details;
  final CodeInfo? code;

  bool get isEmbed => embed != null;
  bool get isCloud => cloud != null;
  bool get isLink => link != null;
  bool get isImage => image != null;
  bool get isImageGroup => images != null;
  bool get isGithub => github != null;
  bool get isAlert => alert != null;
  bool get isDetails => details != null;
  bool get isCode => code != null;
  bool get isHtml =>
      embed == null &&
      cloud == null &&
      link == null &&
      image == null &&
      images == null &&
      github == null &&
      alert == null &&
      details == null &&
      code == null;
}

/// GitHub 仓库链接（`fof/github-embed` 扩展的输出）。
class GithubInfo {
  const GithubInfo({
    required this.owner,
    required this.repo,
    required this.url,
  });

  final String owner;
  final String repo;
  final String url;

  String get fullName => '$owner/$repo';
}

/// 独立成段的图片。
class PostImage {
  const PostImage({required this.url, this.href = '', this.alt = ''});

  final String url;

  /// 灯箱原图地址（FancyBox 的 `<a href>`），没有时为空。
  final String href;

  final String alt;
}

/// 需要补预览卡的外链。
class LinkPreviewInfo {
  const LinkPreviewInfo({required this.url, this.label = ''});

  final String url;

  /// 链接原来的文字（`问卷直达 >>>` 这种）。预览抓不到任何内容时，卡片会
  /// 退化回这段文字，而不是在正文里凭空挖个洞。
  final String label;

  /// 退化用的显示文字：没抓到原文时用域名兜底。
  String get displayLabel {
    final text = label.trim();
    if (text.isNotEmpty) return text;
    final host = Uri.tryParse(url)?.host ?? '';
    return host.isEmpty ? url : host;
  }
}

/// 媒体嵌入的播放参数。
class EmbedInfo {
  const EmbedInfo({
    required this.src,
    required this.landing,
    required this.platform,
    required this.fixedHeight,
  });

  /// 播放页地址（WebView 直接加载）。
  final String src;

  /// 视频 / 歌曲详情页（「浏览器打开」用）。
  final String landing;

  /// bilibili / netease / embed。
  final String platform;

  /// 超过 0 时使用固定高度（网易云播放条），否则按 16:9。
  final double fixedHeight;
}

/// 网盘卡片的展示信息。
class CloudInfo {
  const CloudInfo({
    required this.url,
    required this.title,
    required this.password,
    required this.type,
  });

  final String url;
  final String title;
  final String password;
  final String type;
}

/// 论坛警告框（`[CSUCCESS]` / `[CWARNING]` 这类 BBCode 的输出）。
///
/// 网页版画成「左边一道色条 + 标题一行 + 消息一行」；flutter_html 只会把它
/// 摊平成一行「标题: 消息」，所以要自己排版。
class AlertInfo {
  const AlertInfo({
    required this.kind,
    required this.title,
    required this.message,
    this.color,
    this.background,
    this.border,
  });

  /// success / notice / warning / error / custom。
  final String kind;

  /// 标题，可能为空（`[ACUSTOM]` 这类只有一条消息）。
  final String title;

  /// 消息正文，已去掉标签。
  final String message;

  /// 作者指定的文字色 / 背景色 / 边框色，解析不到时为 null。
  final Color? color;
  final Color? background;
  final Color? border;
}

/// 折叠块（`[details]` / `<details>`）信息。
class DetailsInfo {
  const DetailsInfo({required this.title, required this.html});

  /// 标题（summary）。空标题或服务端默认的 "Details" 已本地化为「详情」。
  final String title;

  /// 折叠内容 HTML（去掉 `<summary>` 后的剩余部分）。
  final String html;
}

/// 一段独立成块的代码。
class CodeInfo {
  const CodeInfo({required this.text, this.language = ''});

  /// 代码原文（已还原 HTML 实体，保留原始缩进与换行）。
  final String text;

  /// 语言标记（`<code class="language-dart">` 里的 dart），没有时为空。
  final String language;
}

/// CSS 颜色值 → Color。支持 `#rgb`、`#rrggbb`、`rgb(...)` 与常见颜色名。
@visibleForTesting
Color? parseCssColor(String? raw) {
  final v = (raw ?? '').trim().toLowerCase();
  if (v.isEmpty ||
      v == 'transparent' ||
      v == 'inherit' ||
      v == 'initial' ||
      v == 'none') {
    return null;
  }
  if (v.startsWith('#')) {
    var hex = v.substring(1);
    if (hex.length == 3) {
      hex = hex.split('').map((c) => '$c$c').join();
    }
    if (hex.length != 6) return null;
    final value = int.tryParse(hex, radix: 16);
    return value == null ? null : Color(0xFF000000 | value);
  }
  final rgb = RegExp(r'rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)').firstMatch(v);
  if (rgb != null) {
    final r = int.tryParse(rgb.group(1)!) ?? 0;
    final g = int.tryParse(rgb.group(2)!) ?? 0;
    final b = int.tryParse(rgb.group(3)!) ?? 0;
    return Color.fromARGB(
        255, r.clamp(0, 255), g.clamp(0, 255), b.clamp(0, 255));
  }
  final named = _cssNamedColors[v];
  return named == null ? null : Color(named);
}

/// 论坛警告框实际用到的颜色名（CSS 全表太长，只收常见的这批）。
const Map<String, int> _cssNamedColors = <String, int>{
  'black': 0xFF000000,
  'white': 0xFFFFFFFF,
  'red': 0xFFFF0000,
  'green': 0xFF008000,
  'teal': 0xFF008080,
  'darkorange': 0xFFFF8C00,
  'orange': 0xFFFFA500,
  'blue': 0xFF0000FF,
  'navy': 0xFF000080,
  'purple': 0xFF800080,
  'gray': 0xFF808080,
  'grey': 0xFF808080,
  'silver': 0xFFC0C0C0,
  'maroon': 0xFF800000,
  'olive': 0xFF808000,
  'lime': 0xFF00FF00,
  'aqua': 0xFF00FFFF,
  'cyan': 0xFF00FFFF,
  'fuchsia': 0xFFFF00FF,
  'magenta': 0xFFFF00FF,
  'yellow': 0xFFFFFF00,
  'gold': 0xFFFFD700,
  'crimson': 0xFFDC143C,
  'brown': 0xFFA52A2A,
  'pink': 0xFFFFC0CB,
  'darkred': 0xFF8B0000,
  'darkgreen': 0xFF006400,
  'darkblue': 0xFF00008B,
};

/// 还原 HTML 实体（`&amp;` 可能被转义了不止一层，循环两次兜住）。
String _decodeEntities(String value) {
  var out = value;
  for (var i = 0; i < 2; i++) {
    out = out
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&');
  }
  return out;
}

/// 把 iframe 的播放地址转换为「用户更容易打开」的落地页。
/// B站优先取 bvid / aid 生成视频页，网易云转歌曲 / 歌单详情页（outchain
/// 播放页在系统浏览器里会被重定向到 `/m/outchain/…`，那个页面播不了）。
String _embedLandingUrl(String rawSrc) {
  var src = _decodeEntities(rawSrc.trim());
  if (src.startsWith('//')) src = 'https:$src';
  final lower = src.toLowerCase();
  if (lower.contains('player.bilibili.com')) {
    final bvid = RegExp(r'bvid=([A-Za-z0-9]+)').firstMatch(src)?.group(1) ?? '';
    if (bvid.isNotEmpty) {
      return 'https://www.bilibili.com/video/$bvid';
    }
    final aid = RegExp(r'aid=(\d+)').firstMatch(src)?.group(1) ?? '';
    if (aid.isNotEmpty) {
      return 'https://www.bilibili.com/video/av$aid';
    }
  }
  if (lower.contains('music.163.com')) {
    final id = RegExp(r'[?&]id=(\d+)').firstMatch(src)?.group(1) ?? '';
    final type = RegExp(r'[?&]type=(\d+)').firstMatch(src)?.group(1) ?? '2';
    if (id.isNotEmpty) {
      switch (type) {
        case '0': // 歌单
          return 'https://music.163.com/#/playlist?id=$id';
        case '1': // 专辑
          return 'https://music.163.com/#/album?id=$id';
        case '3': // 电台
          return 'https://music.163.com/#/djradio?id=$id';
        default: // 单曲
          return 'https://music.163.com/#/song?id=$id';
      }
    }
  }
  return src;
}

/// 根据宿主域给出平台短名，用于卡片文案。
String _embedPlatform(String hint, String url) {
  final h = hint.toLowerCase();
  final u = url.toLowerCase();
  if (h.contains('bilibili') ||
      u.contains('bilibili') ||
      u.contains('b23.tv')) {
    return 'bilibili';
  }
  if (h.contains('netease') ||
      h.contains('163') ||
      u.contains('music.163') ||
      u.contains('163.com')) {
    return 'netease';
  }
  return 'embed';
}

/// 生成渲染层识别的播放器占位节点。
///
/// 不直接留 `<iframe>`：flutter_html 2.x 不渲染 iframe，只会留白；
/// 也不换成 `<div>`：这些嵌入常嵌在 `<p>` 里，div 会被 HTML 解析器挪动结构。
/// 用 `<span class="st-embed" data-…>` 包住播放地址，渲染层再换成 WebView。
String _embedPlaceholder(String hint, String rawSrc) {
  final src = _embedPlayerUrl(rawSrc);
  final landing = _embedLandingUrl(rawSrc);
  if (src.isEmpty || landing.isEmpty) return '';
  final platform = _embedPlatform(hint, src);
  final height = _embedFixedHeight(src, platform);
  return '<span class="st-embed" data-platform="$platform"'
      ' data-src="${_attrEscape(src)}"'
      ' data-landing="${_attrEscape(landing)}"'
      ' data-h="${height.toStringAsFixed(0)}"></span>';
}

/// 规范化播放地址：还原实体字符、补全协议（论坛里写作 `//player…`）。
///
/// 另外把网易云的 `/m/outchain/` 换成 `/outchain/`：移动版播放页只为唤起
/// App 设计，在 WebView / 手机浏览器里既不渲染播放条也发不出声音。
String _embedPlayerUrl(String rawSrc) {
  var src = _decodeEntities(rawSrc.trim());
  if (src.startsWith('//')) src = 'https:$src';
  final lower = src.toLowerCase();
  if (lower.contains('music.163.com/m/outchain/')) {
    src = src.replaceFirst(
      RegExp(r'music\.163\.com/m/outchain/', caseSensitive: false),
      'music.163.com/outchain/',
    );
  }
  return src;
}

/// 网易云 outchain 播放器在地址里带高度（单曲 66 / 歌单 330 …），
/// 其余平台按 16:9 计算。返回 0 表示由渲染层按比例算。
double _embedFixedHeight(String src, String platform) {
  if (platform != 'netease') return 0;
  final raw = RegExp(r'[?&]height=(\d+)').firstMatch(src)?.group(1);
  final h = raw == null ? null : int.tryParse(raw);
  // 单曲条页面自带 12px 外边距，内容实际要 90 逻辑像素：按 66 给高度时
  // 进度条与时长会被裁掉一条，界面上看就是「框太小」。统一抬到 96。
  if (h == null || h <= 0 || h <= 90) return 96;
  return h.toDouble();
}

/// 写进 HTML 属性前的转义（先还原再转义，避免 `&amp;` 二次编码）。
String _attrEscape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

/// 相对时间（如「3 分钟前」）。
String timeAgo(String? iso, {DateTime? now}) {
  if (iso == null || iso.isEmpty) return '';
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return '';
  final n = now ?? DateTime.now();
  final diff = n.difference(t);
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  if (diff.inDays < 365) return '${(diff.inDays / 30).floor()} 个月前';
  return '${(diff.inDays / 365).floor()} 年前';
}

/// 完整时间（如「2026-11-26 17:30」）。
String formatDateTime(String? iso) {
  if (iso == null || iso.isEmpty) return '';
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// 十六进制颜色字符串转 Color（带透明度）。
Color colorFromHex(String? hex, {Color fallback = const Color(0xFF26A03D)}) {
  if (hex == null || hex.isEmpty) return fallback;
  var h = hex.replaceAll('#', '').trim();
  if (h.length == 3) h = h.split('').map((c) => '$c$c').join();
  if (h.length == 6) h = 'FF$h';
  if (h.length == 8) {
    final v = int.tryParse(h, radix: 16);
    if (v != null) return Color(v);
  }
  return fallback;
}

/// 处理头像相对路径。
String resolveAssetUrl(String? url) {
  if (url == null || url.isEmpty) return '';
  if (url.startsWith('http://') || url.startsWith('https://')) return url;
  if (url.startsWith('//')) return 'https:$url';
  return '${AppConfig.baseUrl}$url';
}

/// 生成网盘卡片的占位节点（两种扩展形态共用）。
String _cloudPlaceholder({
  required String body,
  required String url,
  required String whole,
}) {
  final href = url.replaceAll('&amp;', '&').trim();
  if (href.isEmpty) return '';
  final title =
      stripHtml(_reCloudTitle.firstMatch(body)?.group(1) ?? '').trim();
  final pwd = stripHtml(_reCloudPwd.firstMatch(body)?.group(1) ?? '').trim();
  final type = _reCloudType.firstMatch(whole)?.group(1) ?? '';
  return '<span class="st-cloud"'
      ' data-title="${_attrEscape(title)}"'
      ' data-pwd="${_attrEscape(pwd)}"'
      ' data-type="${_attrEscape(type)}"'
      ' data-url="${_attrEscape(href)}"></span>';
}

/// 生成板块标签的占位节点（带官网色与 FontAwesome 图标名）。
String _tagMentionPlaceholder(String attrs, String body) {
  final href = _reHrefAttr.firstMatch(attrs)?.group(1) ?? '';
  final color = _reCssColorVar.firstMatch(attrs)?.group(1) ?? '';
  final icon = _reFaClass.firstMatch(body)?.group(1) ?? '';
  final nameHtml = _reTagMentionText.firstMatch(body)?.group(1) ?? body;
  final name = stripHtml(nameHtml).trim();
  if (name.isEmpty) return '';
  return '<span class="st-tagxb"'
      ' data-name="${_attrEscape(name)}"'
      ' data-color="${_attrEscape(color)}"'
      ' data-icon="${_attrEscape(icon)}"'
      ' data-url="${_attrEscape(href)}"></span>';
}

/// 取 `<img>` 的真实地址：src 为空时回退到懒加载属性。
String _imgSrcOf(String tag) {
  for (final key in const ['src', 'data-lazy-src', 'data-src']) {
    final m = RegExp('\\b$key="([^"]*)"', caseSensitive: false).firstMatch(tag);
    final value = (m?.group(1) ?? '').trim();
    if (value.isNotEmpty) return value;
  }
  return '';
}

/// 警告框 div → 块级占位节点。
///
/// 结构有两种：
/// - `[CSUCCESS]` 这类：`<div class="bbalert-box bbsuccess" style="…">`
///   `<span>标题: </span>消息</div>`，样式挂在外层 div 上；
/// - `[ACUSTOM]` 这类：`<div class="aaalert"><p class="aainner" style="…">…`
///   `</p></div>`，样式挂在里面的 p 上，没有标题。
String _alertPlaceholder(String attrs, String inner) {
  String attrOf(String source, String key) =>
      RegExp('\\b$key="([^"]*)"', caseSensitive: false)
          .firstMatch(source)
          ?.group(1) ??
      '';

  final outerStyle = attrOf(attrs, 'style');
  final innerPTag = RegExp(r'<p\b([^>]*)>', caseSensitive: false)
          .firstMatch(inner)
          ?.group(1) ??
      '';
  final style = outerStyle.isNotEmpty ? outerStyle : attrOf(innerPTag, 'style');
  final cls = attrOf(attrs, 'class');

  // 标题 = 第一个 span（后面紧跟消息），去掉结尾的冒号。
  final span = RegExp(r'<span\b[^>]*>([\s\S]*?)</span>', caseSensitive: false)
      .firstMatch(inner);
  var title = '';
  var message = inner;
  if (span != null) {
    title = _plainText(span.group(1) ?? '');
    message = inner.substring(span.end);
  }
  title = title.replaceAll(RegExp(r'[:：]\s*$'), '').trim();
  message = _plainText(message);
  if (title.isEmpty && message.isEmpty) return '';

  var kind = 'custom';
  for (final k in const ['success', 'notice', 'warning', 'error']) {
    if (cls.toLowerCase().contains(k)) {
      kind = k;
      break;
    }
  }

  return '<span class="st-alert"'
      ' data-kind="$kind"'
      ' data-title="${_attrEscape(title)}"'
      ' data-msg="${_attrEscape(message)}"'
      ' data-color="${_attrEscape(_cssProp(style, 'color'))}"'
      ' data-bg="${_attrEscape(_cssProp(style, 'background-color'))}"'
      ' data-border="${_attrEscape(_cssProp(style, 'border-color'))}">'
      '</span>';
}

/// 折叠块 `<details>` → 块级占位节点。
///
/// s9e/TextFormatter 的 `[details]` 输出 `<details><summary>标题</summary>
/// <div>内容…</div></details>`，flutter_html 不认这个标签，会把内容直接
/// 摊开（丢失折叠语义）。这里整块换成占位节点，由渲染层画成可折叠卡片。
final RegExp _reDetails = RegExp(
  // `<details>` 一律折叠处理：既包括 `[details]` 折叠块，也包括黑幕
  // `>!内容!<` 的块级形态 `<details class="spoiler">`。网页端浏览器对无
  // `open` 属性的 `<details>`（无论有没有 summary）都是默认收起、点标题
  // 展开，这里对齐网页端行为。
  r'<details\b[^>]*>([\s\S]*?)</details>',
  caseSensitive: false,
);
final RegExp _reSummary = RegExp(
  r'<summary\b[^>]*>([\s\S]*?)</summary>',
  caseSensitive: false,
);

String _detailsPlaceholder(String whole) {
  final summary = _reSummary.firstMatch(whole);
  var title = _plainText(summary?.group(1) ?? '').trim();
  // 服务端不带标题时写死 "Details"，跟界面语言无关，只能在展示层改。
  if (title.isEmpty || title.toLowerCase() == 'details') title = '详情';

  var inner = whole;
  inner = inner.replaceFirst(
      RegExp(r'^<details\b[^>]*>', caseSensitive: false), '');
  inner =
      inner.replaceFirst(RegExp(r'</details>\s*$', caseSensitive: false), '');
  inner = inner.replaceFirst(_reSummary, '');

  return '<span class="st-details"'
      ' data-title="${_attrEscape(title)}"'
      ' data-html="${_attrEscape(inner)}"></span>';
}

/// 代码块 `<pre><code>` → 块级占位节点。
///
/// 代码块内部不能按 Markdown 解析（会吃掉缩进和特殊字符），也不适合塞进
/// 行内 span，所以整块换成占位节点，由渲染层画成带「复制」按钮的卡片。
final RegExp _rePreBlock = RegExp(
  r'<pre\b[^>]*>\s*<code\b([^>]*)>([\s\S]*?)</code>\s*</pre>',
  caseSensitive: false,
);
// 没有 <code> 包裹的裸 <pre>。
final RegExp _rePreBare = RegExp(
  r'<pre\b[^>]*>([\s\S]*?)</pre>',
  caseSensitive: false,
);

String _codePlaceholder(String attributes, String inner) {
  final cls = RegExp(r'class="([^"]*)"', caseSensitive: false)
          .firstMatch(attributes)
          ?.group(1) ??
      '';
  final lang = RegExp(r'language-([\w+#-]+)', caseSensitive: false)
          .firstMatch(cls)
          ?.group(1) ??
      '';
  // 还原实体并去掉首尾空行；内部缩进原样保留。
  final text = _decodeEntities(inner.replaceAll(RegExp(r'<[^>]*>'), ''))
      .replaceAll(RegExp(r'^\n+|\n+$'), '');
  return '<span class="st-code"'
      ' data-lang="${_attrEscape(lang)}"'
      ' data-code="${_attrEscape(text)}"></span>';
}

/// 把 `<pre>` 块换成占位节点。必须在 Markdown 之外、切块之前执行。
String _codeBlockPlaceholder(String block) {
  var out = block.replaceAllMapped(
    _rePreBlock,
    (m) => _codePlaceholder(m.group(1) ?? '', m.group(2) ?? ''),
  );
  out = out.replaceAllMapped(
    _rePreBare,
    (m) => _codePlaceholder('', m.group(1) ?? ''),
  );
  return out;
}

/// 取 style 里的单个属性值（`background-color` 不会被 `color` 抢走）。
String _cssProp(String style, String name) {
  if (style.isEmpty) return '';
  final m = RegExp('(?:^|;)\\s*${RegExp.escape(name)}\\s*:\\s*([^;]+)',
          caseSensitive: false)
      .firstMatch(style);
  return (m?.group(1) ?? '').trim();
}

/// 去标签 + 还原实体 + 压掉多余空白，用于警告框的文字。
String _plainText(String source) {
  final text = _decodeEntities(
    source.replaceAll(RegExp(r'<[^>]*>'), ' '),
  );
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 段落里的一张图（含它在原文中的区间）。
class _PostImg {
  const _PostImg(this.start, this.end, this.src, this.alt, this.href);
  final int start;
  final int end;
  final String src;
  final String alt;
  final String href;
}

/// 含图片的段落 → 「完整文字段落 + 块级图片占位」；不适合拆时原样返回。
///
/// 图片留在 RichText 里会被 flutter_html 包成 WidgetSpan，这一行的高度按文字
/// 行高算，图片再高也只顶起一行——958 里的图高 269px、所在块却有 501px，
/// 下面多出的 221px 就是那条空白。
///
/// 拆分条件：图片前面以段首 / `<br>` 结束，图片后面以段尾 / `<br>` 开始。
/// 一句话中间夹着小图标（前后都紧贴文字）不拆，免得把句子切成两段。
String _imageBlockPlaceholder(String block) {
  // 灯箱链接整体（<a href><img></a>）优先：href 要跟着图走，也免得把普通
  // 文字链接的 <a> 一起剥掉。
  final hits = <_PostImg>[];
  final anchorRe = RegExp(
    r'<a\b([^>]*)>\s*(<img\b[^>]*>)\s*</a>',
    caseSensitive: false,
  );
  for (final m in anchorRe.allMatches(block)) {
    final attrs = m.group(1) ?? '';
    final tag = m.group(2) ?? '';
    final src = _imgSrcOf(tag);
    if (src.isEmpty) continue;
    final href = RegExp(r'href="([^"]*)"', caseSensitive: false)
            .firstMatch(attrs)
            ?.group(1) ??
        '';
    hits.add(_PostImg(
      m.start,
      m.end,
      src,
      _reImgAltAttr.firstMatch(tag)?.group(1) ?? '',
      href,
    ));
  }
  for (final m in _reImgTag.allMatches(block)) {
    if (hits.any((h) => m.start >= h.start && m.end <= h.end)) continue;
    final tag = m.group(0) ?? '';
    final src = _imgSrcOf(tag);
    // 有一张图取不到地址就整段不拆：拆一半会漏图。
    if (src.isEmpty) return block;
    // 裸图没有自己的链接，沿用段落里第一个 <a href>（与旧行为一致）。
    hits.add(_PostImg(
      m.start,
      m.end,
      src,
      _reImgAltAttr.firstMatch(tag)?.group(1) ?? '',
      _reAnchorHrefTag.firstMatch(block)?.group(1) ?? '',
    ));
  }
  if (hits.isEmpty) return block;
  hits.sort((a, b) => a.start.compareTo(b.start));

  // 把每张图换成标记，按标记把段落切成「文字 / 图 / 文字」。
  var inner = block;
  for (var i = hits.length - 1; i >= 0; i--) {
    inner = inner.replaceRange(hits[i].start, hits[i].end, '@@STIMG$i@@');
  }
  inner = inner.replaceFirst(
      RegExp(r'^<(?:p|div)\b[^>]*>', caseSensitive: false), '');
  inner =
      inner.replaceFirst(RegExp(r'</(?:p|div)>\s*$', caseSensitive: false), '');

  final texts = inner.split(RegExp(r'@@STIMG\d+@@'));
  if (texts.length != hits.length + 1) return block;

  for (var i = 0; i < hits.length; i++) {
    final after = texts[i + 1];
    if (!_fragmentEndsLine(texts[i]) || !_fragmentStartsLine(after)) {
      return block;
    }
  }

  final out = StringBuffer();
  for (var i = 0; i < hits.length; i++) {
    final text = _cleanFragment(texts[i]);
    if (text.isNotEmpty) out.write('<p>$text</p>');
    final h = hits[i];
    out.write('<span class="st-img"'
        ' data-src="${_attrEscape(h.src)}"'
        ' data-href="${_attrEscape(h.href)}"'
        ' data-alt="${_attrEscape(h.alt)}"></span>');
  }
  final tail = _cleanFragment(texts.last);
  if (tail.isNotEmpty) out.write('<p>$tail</p>');
  return out.toString();
}

/// 图片前的文字是不是「到这个图就换行了」：空内容或结尾是 `<br>`。
bool _fragmentEndsLine(String s) {
  final t = s.trimRight();
  if (t.trim().isEmpty) return true;
  return RegExp(r'<br\s*/?>$', caseSensitive: false).hasMatch(t);
}

/// 图片后的文字是不是「从这一行开始」：空内容或开头是 `<br>`。
bool _fragmentStartsLine(String s) {
  final t = s.trimLeft();
  if (t.trim().isEmpty) return true;
  return RegExp(r'^<br\s*/?>', caseSensitive: false).hasMatch(t);
}

/// 去掉片段首尾的空行与换行；没有可见文字（只剩标签）返回空串。
String _cleanFragment(String s) {
  var t = s
      .replaceAll(RegExp(r'^(?:\s|&nbsp;)+', caseSensitive: false), '')
      .replaceAll(RegExp(r'(?:\s|&nbsp;)+$', caseSensitive: false), '');
  t = t.replaceAll(RegExp(r'^(?:<br\s*/?>\s*)+', caseSensitive: false), '');
  t = t.replaceAll(RegExp(r'(?:\s*<br\s*/?>)+$', caseSensitive: false), '');
  final plain =
      t.replaceAll(RegExp(r'<[^>]*>'), '').replaceAll('&nbsp;', ' ').trim();
  return plain.isEmpty ? '' : t.trim();
}

bool _isGithubUrl(String url) {
  final host = Uri.tryParse(url.trim())?.host.toLowerCase() ?? '';
  return host == 'github.com' || host == 'www.github.com';
}

/// 仓库内容页的第三段路径（`/releases`、`/tree/main` 等），这些仍算「仓库」。
const Set<String> _kGithubRepoPaths = <String>{
  'releases',
  'tree',
  'blob',
  'archive',
  'commits',
  'tags',
};

/// 解析 GitHub **仓库**地址，返回 `[owner, repo]`。
///
/// 只认「仓库本身」：`/owner/repo`，以及 `/owner/repo/releases`、
/// `/owner/repo/tree/main` 这类仓库内容页。issue、PR、discussion、用户主页
/// 都返回 null —— 发布日志里一条一条的「#181」「#321」如果每句都配一张仓库
/// 卡，整篇就被同一张卡刷屏了（帖子 107 就是 47 条 issue 链接）。
List<String>? _parseGithubRepo(String url) {
  if (!_isGithubUrl(url)) return null;
  final segments =
      Uri.parse(url.trim()).pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.length < 2) return null;
  // 仓库本身之外只放行白名单里的内容页，其余（issues / pulls / discussions /
  // actions / settings …）一律当普通链接。
  if (segments.length > 2 &&
      !_kGithubRepoPaths.contains(segments[2].toLowerCase())) {
    return null;
  }
  var repo = segments[1];
  if (repo.toLowerCase().endsWith('.git')) {
    repo = repo.substring(0, repo.length - 4);
  }
  if (segments[0].isEmpty || repo.isEmpty) return null;
  return <String>[segments[0], repo];
}

/// GitHub 仓库链接 → 块级占位节点。
///
/// 论坛的 `fof/github-embed` 扩展输出
/// `<a class="Github-embed github-repo-link"><i class="fab fa-github"></i>owner/repo</a>`：
/// 客户端既没有 FontAwesome 字体（图标变空），也拿不到仓库信息，正文里只剩
/// 一行光秃秃的名字。换成占位节点，由渲染层画成统一的仓库卡。
String _githubPlaceholder(String href) {
  final repo = _parseGithubRepo(href);
  if (repo == null) return '';
  return '<span class="st-github"'
      ' data-owner="${_attrEscape(repo[0])}"'
      ' data-repo="${_attrEscape(repo[1])}"'
      ' data-url="${_attrEscape(href)}"></span>';
}

/// 把段落里的 GitHub 仓库链接提到段落外面。
///
/// 卡片是整块布局，留在 `<p>` 里会被拆出半个标签；这里连同包裹的段落一起
/// 重建：剩下的文字仍是段落，仓库卡紧跟其后。
String _extractGithubEmbeds(String html) {
  if (!html.toLowerCase().contains('github-embed')) return html;

  final replaced = html.replaceAllMapped(_reLinkContainer, (m) {
    final paragraph = m.group(0) ?? '';
    if (!paragraph.toLowerCase().contains('github-embed')) return paragraph;

    final tag = _containerTag(paragraph);
    final head = StringBuffer();
    final inner = _innerOf(paragraph, tag, head);
    final open = head.toString();

    final buffer = StringBuffer();
    var cursor = 0;
    var found = false;
    void pushText(String text) {
      final t = text.trim();
      if (t.isEmpty || _isBlankHtml(t)) return;
      buffer.write('$open$t</$tag>');
    }

    for (final a in _reAnchor.allMatches(inner)) {
      final attrs = a.group(1) ?? '';
      if (!attrs.toLowerCase().contains('github-embed')) continue;
      final href = _reHrefAttr.firstMatch(attrs)?.group(1) ?? '';
      final span = _githubPlaceholder(href);
      if (span.isEmpty) continue;
      // 卡片放在链接原来的位置：前面的文字自成一（几）段，后面的接着排，
      // 不再把整段文字并成一块、把卡统一堆到段尾。
      pushText(inner.substring(cursor, a.start));
      buffer.write(span);
      cursor = a.end;
      found = true;
    }
    if (!found) return paragraph;
    pushText(inner.substring(cursor));
    return buffer.toString();
  });

  // 兜底：不在 <p> 里的 github-embed（例如扩展自己套了 div）。
  return replaced.replaceAllMapped(_reAnchor, (a) {
    final attrs = a.group(1) ?? '';
    if (!attrs.toLowerCase().contains('github-embed')) return a.group(0) ?? '';
    final href = _reHrefAttr.firstMatch(attrs)?.group(1) ?? '';
    final span = _githubPlaceholder(href);
    return span.isEmpty ? (a.group(0) ?? '') : span;
  });
}

/// 把预处理后的正文切成「HTML 片段 / 原生控件」交替的渲染单元。
///
/// 为什么必须切：flutter_html 2.x 的 customRender 会把返回值统一包成
/// WidgetSpan，而 Android 的 PlatformView（WebView）在 RichText 里既收不到
/// 触摸事件、也无法正常播放媒体——这正是「B站窗口态点不动、网易云不出声」
/// 的根因。切成块之后，播放器变成 Column 的普通孩子，布局与手势都正常。
///
/// 没有 embed / cloud / 外链时返回单个 HTML 块，不产生额外解析开销。
List<HtmlBlock> splitHtmlBlocks(String html) {
  final previews = _LinkPreviewBudget();
  final matches = _reBlockNode.allMatches(html);
  if (matches.isEmpty) {
    return _mergeImageRuns(_splitLinkParagraphs(html, previews));
  }

  final blocks = <HtmlBlock>[];
  var cursor = 0;
  void pushHtml(String fragment) {
    if (!_hasVisibleContent(fragment)) return;
    blocks.addAll(_splitLinkParagraphs(fragment, previews));
  }

  for (final m in matches) {
    pushHtml(html.substring(cursor, m.start));

    final kind = (m.group(1) ?? '').toLowerCase();
    final attrs = _parseAttrs(m.group(2) ?? '');
    if (kind == 'embed') {
      final src = attrs['data-src'] ?? '';
      if (src.isNotEmpty) {
        blocks.add(HtmlBlock.embed(EmbedInfo(
          src: src,
          landing: attrs['data-landing'] ?? src,
          platform: attrs['data-platform'] ?? 'embed',
          fixedHeight: double.tryParse(attrs['data-h'] ?? '') ?? 0,
        )));
      }
    } else if (kind == 'img') {
      final src = attrs['data-src'] ?? '';
      if (src.isNotEmpty) {
        blocks.add(HtmlBlock.image(PostImage(
          url: src,
          href: attrs['data-href'] ?? '',
          alt: attrs['data-alt'] ?? '',
        )));
      }
    } else if (kind == 'alert') {
      blocks.add(HtmlBlock.alert(AlertInfo(
        kind: attrs['data-kind'] ?? 'custom',
        title: attrs['data-title'] ?? '',
        message: attrs['data-msg'] ?? '',
        color: parseCssColor(attrs['data-color']),
        background: parseCssColor(attrs['data-bg']),
        border: parseCssColor(attrs['data-border']),
      )));
    } else if (kind == 'github') {
      final owner = attrs['data-owner'] ?? '';
      final repo = attrs['data-repo'] ?? '';
      if (owner.isNotEmpty && repo.isNotEmpty) {
        blocks.add(HtmlBlock.github(GithubInfo(
          owner: owner,
          repo: repo,
          url: attrs['data-url'] ?? 'https://github.com/$owner/$repo',
        )));
      }
    } else if (kind == 'details') {
      final inner = attrs['data-html'] ?? '';
      if (inner.trim().isNotEmpty) {
        blocks.add(HtmlBlock.details(DetailsInfo(
          title: attrs['data-title'] ?? '详情',
          html: inner,
        )));
      }
    } else if (kind == 'code') {
      final text = attrs['data-code'] ?? '';
      if (text.trim().isNotEmpty) {
        blocks.add(HtmlBlock.code(CodeInfo(
          text: text,
          language: attrs['data-lang'] ?? '',
        )));
      }
    } else {
      final url = attrs['data-url'] ?? '';
      if (url.isNotEmpty) {
        blocks.add(HtmlBlock.cloud(CloudInfo(
          url: url,
          title: attrs['data-title'] ?? '',
          password: attrs['data-pwd'] ?? '',
          type: attrs['data-type'] ?? '',
        )));
      }
    }
    cursor = m.end;
  }
  pushHtml(html.substring(cursor));
  if (blocks.isEmpty) return [HtmlBlock.html(html)];
  return _mergeImageRuns(blocks);
}

/// 顶层块级容器：内部出现切点会破坏结构，所以只在配平深度为 0 时下刀。
const Set<String> _kHtmlContainers = {
  'ul',
  'ol',
  'li',
  'table',
  'thead',
  'tbody',
  'tfoot',
  'tr',
  'td',
  'th',
  'blockquote',
  'pre',
  'div',
  'section',
  'article',
  'figure',
  'figcaption',
  'dl',
  'dt',
  'dd',
  'details',
  'summary',
  'math',
};

/// 可以安全下刀的顶层块级结束标签。
const Set<String> _kHtmlCutTags = {
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'ul',
  'ol',
  'pre',
  'blockquote',
  'table',
  'figure',
  'div',
  'section',
  'article',
  'dl',
  'details',
};

/// 空元素 / 自闭合标签，不参与深度计算。
const Set<String> _kHtmlVoidTags = {
  'br',
  'img',
  'hr',
  'input',
  'meta',
  'link',
  'source',
  'wbr',
  'col',
  'area',
  'base',
  'embed',
  'param',
  'track',
};

/// 把超长正文按「顶层块级元素边界」切成若干段。
///
/// 目的：两三万字的帖子整块交给 flutter_html，首屏要等全篇解析完才画得出
/// 第一行；切开之后首屏只解析第一段，其余随滚动逐段挂载。
///
/// 只在标签配平、切点位于顶层两个块级元素之间时才切：遇到畸形 HTML
/// （深度变负、收尾仍未闭合、或根本切不出两段）就原样返回，宁可慢一点，
/// 也不能把列表、引用、代码块从中间劈开。
/// 正文里的英文默认标签本地化。
///
/// s9e/TextFormatter 的 `[details]` 不带标题时会写死 `<summary>Details</summary>`，
/// 这是服务端产出、跟界面语言无关，所以只能在展示层改。只替换「整段就是
/// 这个默认词」的 summary，用户自己写的 `[details=标题]` 原样保留。
String localizeHtmlLabels(String html) {
  if (html.isEmpty) return html;
  final cleaned = stripHtmlScripts(html);
  if (!cleaned.contains('<summary')) return cleaned;
  return cleaned.replaceAllMapped(
    RegExp(r'(<summary\b[^>]*>)\s*details\s*(</summary>)',
        caseSensitive: false),
    (m) => '${m[1]}详情${m[2]}',
  );
}

/// 去掉正文里的 `<script>` / `<style>` 整段。
///
/// s9e/TextFormatter 会在每个 `<pre><code>` 后面塞一段 hljs 高亮加载器：
/// 一个带 integrity 的 `<script src=...>` 加一段内联脚本。网页端正常执行，
/// 但 flutter_html 不跑脚本，只会把脚本内容当成普通文字排进正文——
/// `d/27` 有 40 处，正文上方于是糊成一片叠字。
///
/// `<style>` 同理：样式表内容不该出现在正文里。用非贪婪匹配到闭合标签，
/// 避免跨过多个脚本把中间的真实内容一起吃掉。
String stripHtmlScripts(String html) {
  if (!html.contains('<script') && !html.contains('<style')) return html;
  return html
      .replaceAll(
        RegExp(r'<script\b[^>]*>[\s\S]*?</script\s*>', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(r'<script\b[^>]*/>', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(r'<style\b[^>]*>[\s\S]*?</style\s*>', caseSensitive: false),
        '',
      );
}

/// 按顶层块级元素把一段 HTML 切成若干独立片段。
///
/// 为什么必须切：flutter_html 3.0 把整棵树摊平成一棵 InlineSpan 树，
/// 块级元素在里面被降级成 WidgetSpan 塞进同一个 RichText。同一层出现
/// 多个块级兄弟时，这些 WidgetSpan 会在同一行里互相压印，表现为正文
/// 文字叠在一起、行距塌陷 —— 补 Style.display 修不了，那是渲染架构决定
/// 的。切开之后每个片段只剩一个顶层块，块与块之间的换行由外层 Column
/// 保证，不再依赖 RichText 的行内排版。
///
/// 上游（[splitHtmlBlocks]）是按字节窗口切的，常把标签切在中间，吐出的
/// 片段可能残缺：开头是孤儿闭合标签，或结尾缺几个闭合标签。所以这里
/// 不假设输入配平，而是：
///   * 用栈记住开着的标签，片段末尾自动补齐未闭合的，让每片都自洽；
///   * 开头的孤儿闭合标签直接丢掉（它属于上一片）；
///   * 确实配不平的极端情况才整段原样交出。
List<String> splitTopLevelBlocks(String html) {
  final tagRe = RegExp(r'<(/)?([a-zA-Z][\w:-]*)([^>]*?)(/)?>');
  final out = <String>[];
  // 当前两刀之间攒着的内容。
  final buf = StringBuffer();
  // 未闭合的容器标签栈。
  final open = <String>[];
  // 已消费到的位置。标签之间的文本必须原样补进来，
  // 只写 m.group(0) 会把所有文字丢掉。
  var cursor = 0;

  void flush() {
    final piece = buf.toString();
    buf.clear();
    if (piece.trim().isEmpty) return;
    // 补齐未闭合的标签，让本片自成完整文档片段。
    for (final name in open.reversed) {
      buf.write('</$name>');
    }
    out.add('$piece$buf');
    buf.clear();
  }

  for (final m in tagRe.allMatches(html)) {
    final closing = (m.group(1) ?? '') == '/';
    final name = (m.group(2) ?? '').toLowerCase();
    final selfClosing =
        (m.group(4) ?? '') == '/' || _kHtmlVoidTags.contains(name);
    final raw = m.group(0)!;
    final text = html.substring(cursor, m.start);
    cursor = m.end;

    // 自闭合与非容器标签：不影响配对。
    if (selfClosing || !_kHtmlContainers.contains(name)) {
      buf.write(text);
      if (!closing && _kHtmlVoidBlocks.contains(name) && open.isEmpty) {
        // 顶层 hr 自己成一片，前后都断开。
        flush();
        out.add(raw);
        continue;
      }
      buf.write(raw);
      continue;
    }

    if (!closing) {
      buf.write(text);
      if (open.isEmpty && _kHtmlBlockStarts.contains(name)) {
        // 顶层块级元素开始：前面攒的裸文本先独立成片。
        flush();
        buf.write(raw);
      } else {
        buf.write(raw);
      }
      open.add(name);
      continue;
    }

    // 闭合标签。栈里找不到对应开始标签就是孤儿：它属于上一片，丢掉，
    // 但标签之间的文本仍要留下。
    final at = open.lastIndexOf(name);
    if (at < 0) {
      buf.write(text);
      continue;
    }
    buf.write(text);
    // 把夹在中间没闭合的标签一起补上，再关这一层。
    for (var i = open.length - 1; i > at; i--) {
      buf.write('</${open[i]}>');
    }
    open.removeRange(at, open.length);
    buf.write(raw);
    if (open.isEmpty && _kHtmlCutTags.contains(name)) {
      // 一个顶层块收尾，切一刀。
      flush();
    }
  }

  // 末尾剩余的文本。
  if (cursor < html.length) buf.write(html.substring(cursor));
  flush();
  if (out.isEmpty) return [html];
  return out;
}

/// 顶层出现时单独成片的空元素。
const Set<String> _kHtmlVoidBlocks = {'hr'};

/// 作为「新一片起点」的块级标签：遇到它们，前面的裸文本先独立成片。
const Set<String> _kHtmlBlockStarts = {
  'p',
  'div',
  'section',
  'article',
  'blockquote',
  'pre',
  'ul',
  'ol',
  'table',
  'figure',
  'details',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'hr',
};

List<String> splitLongHtml(String html, {int chunkSize = 2400}) {
  if (html.length <= chunkSize) return [html];

  final tagRe = RegExp(r'<(/)?([a-zA-Z][\w:-]*)([^>]*?)(/)?>');
  final chunks = <String>[];
  var depth = 0;
  var lastCut = 0;

  for (final m in tagRe.allMatches(html)) {
    final closing = m.group(1) == '/';
    final name = (m.group(2) ?? '').toLowerCase();
    final selfClosing =
        (m.group(4) ?? '') == '/' || _kHtmlVoidTags.contains(name);

    if (!selfClosing && _kHtmlContainers.contains(name)) {
      depth += closing ? -1 : 1;
      if (depth < 0) return [html];
    }

    if (closing && depth == 0 && _kHtmlCutTags.contains(name)) {
      if (m.end - lastCut >= chunkSize) {
        chunks.add(html.substring(lastCut, m.end));
        lastCut = m.end;
      }
    }
  }

  if (depth != 0 || lastCut == 0) return [html];

  final tail = html.substring(lastCut);
  if (_hasVisibleContent(tail)) chunks.add(tail);
  return chunks.length > 1 ? chunks : [html];
}

/// 把相邻的图片块合并成一组。
///
/// 论坛里「连发多张图」很常见（一次贴六七张截图），一张一张竖着排会把正文
/// 拉成一条长画廊，往下翻要划很多屏。相邻且中间没有文字时合成一组，界面上
/// 画成一行横向滑动；图文混排（图片前后有字）保持原样，不破坏行文。
List<HtmlBlock> _mergeImageRuns(List<HtmlBlock> blocks) {
  if (blocks.length < 2) return blocks;
  final out = <HtmlBlock>[];
  var i = 0;
  while (i < blocks.length) {
    if (!blocks[i].isImage) {
      out.add(blocks[i]);
      i++;
      continue;
    }
    final run = <PostImage>[];
    var j = i;
    while (j < blocks.length && blocks[j].isImage) {
      run.add(blocks[j].image!);
      j++;
    }
    if (run.length >= 2) {
      out.add(HtmlBlock.imageGroup(run));
    } else {
      out.add(blocks[i]);
    }
    i = j;
  }
  return out;
}

/// 一篇正文的预览卡配额（同一个链接只补一次）。
class _LinkPreviewBudget {
  final Set<String> _seen = <String>{};

  bool take(String url) {
    if (_seen.length >= _maxLinkPreviews) return false;
    return _seen.add(url);
  }
}

/// 在「含外链的段落」里把链接就地换成预览卡。
///
/// 卡片是整块布局，留在行内会被塞进 WidgetSpan，宽度与换行都不受控；
/// 所以按段落切开：链接**前面的文字一段、卡片、后面的文字一段**，卡片直接
/// 顶替链接本身，正文里不再重复出现一遍链接文字。
List<HtmlBlock> _splitLinkParagraphs(String html, _LinkPreviewBudget budget) {
  final paragraphs = _reLinkContainer.allMatches(html);
  if (paragraphs.isEmpty) return [HtmlBlock.html(html)];

  final blocks = <HtmlBlock>[];
  // 同一个仓库在一篇帖子里只画一张卡，后面对它的引用保持普通文字。
  final seenRepos = <String>{};
  var cursor = 0;
  for (final m in paragraphs) {
    final paragraph = m.group(0) ?? '';
    final urls = _linkPreviewUrls(paragraph);
    // 列表项里的链接由渲染层在完整的 <ul>/<li> 中直接画卡片。这里若再
    // 切成块，会把列表上下文切断，造成项目符号错位、后续列表项丢失缩进。
    if (urls.isEmpty || _insideList(html, m.start)) continue;

    final before = html.substring(cursor, m.start);
    if (_hasVisibleContent(before)) blocks.add(HtmlBlock.html(before));
    blocks.addAll(_cardifyLinks(paragraph, urls, budget, seenRepos));
    cursor = m.end;
  }
  if (blocks.isEmpty) return [HtmlBlock.html(html)];
  final tail = html.substring(cursor);
  if (_hasVisibleContent(tail)) blocks.add(HtmlBlock.html(tail));
  return blocks;
}

/// 段落是否位于 ul/ol 内。只统计标签，不解析正文，避免重复 DOM 开销。
bool _insideList(String html, int position) {
  var depth = 0;
  final tags = RegExp(r'<(/?)(ul|ol)\b[^>]*>', caseSensitive: false);
  for (final m in tags.allMatches(html.substring(0, position))) {
    depth += m.group(1) == '/' ? -1 : 1;
  }
  return depth > 0;
}

/// 段落的外层标签名（`p`、`h2`…），认不出时按段落处理。
String _containerTag(String block) {
  final m = RegExp(r'^<\s*([a-zA-Z][a-zA-Z0-9]*)').firstMatch(block);
  return (m?.group(1) ?? 'p').toLowerCase();
}

/// 去掉块级标签后的内容，以及可以直接复用的开标签。
String _innerOf(String block, String tag, StringBuffer head) {
  final open = RegExp('^<$tag\\b[^>]*>', caseSensitive: false);
  final close = RegExp('</$tag\\s*>\\s*\$', caseSensitive: false);
  head.write(open.firstMatch(block)?.group(0) ?? '<$tag>');
  return block.replaceFirst(open, '').replaceFirst(close, '');
}

/// 片段里有没有「看得见的东西」：只有 `<br>`、`&nbsp;` 的空行不算。
bool _isBlankHtml(String text) {
  final visible = text
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&nbsp;', ' ')
      .trim();
  return visible.isEmpty;
}

/// 把段落里的外链就地换成卡片，链接两侧的文字各自成段（各占一行）。
List<HtmlBlock> _cardifyLinks(
  String paragraph,
  List<String> urls,
  _LinkPreviewBudget budget,
  Set<String> seenRepos,
) {
  final tag = _containerTag(paragraph);
  final head = StringBuffer();
  final inner = _innerOf(paragraph, tag, head);
  final open = head.toString();

  final out = <HtmlBlock>[];
  final used = <String>{};
  var cursor = 0;
  var carded = false;

  void pushText(String text) {
    final t = text.trim();
    if (t.isEmpty || _isBlankHtml(t)) return;
    out.add(HtmlBlock.html('$open$t</$tag>'));
  }

  for (final a in _reAnchor.allMatches(inner)) {
    final rawAttrs = a.group(1) ?? '';
    final attrs = rawAttrs.toLowerCase();
    if (attrs.contains('cloud_button') ||
        attrs.contains('github-embed') ||
        attrs.contains('tagmention') ||
        attrs.contains('postmention') ||
        attrs.contains('usermention') ||
        attrs.contains('fancybox')) {
      continue;
    }
    final href = _reHrefHttp.firstMatch(rawAttrs)?.group(1) ?? '';
    if (href.isEmpty) continue;
    final url = href.replaceAll('&amp;', '&');
    if (!urls.contains(url) || !used.add(url)) continue;

    HtmlBlock? card;
    if (_isGithubUrl(url)) {
      // 仓库链接不走去论坛抓预览（服务端抓 github.com 经常 5 秒超时）；
      // issue / PR / 用户页干脆不出卡，也不占配额，否则一篇发布日志光这些
      // 引用就能把 4 个配额吃满。
      final repo = _parseGithubRepo(url);
      if (repo == null) continue;
      final key = '${repo[0]}/${repo[1]}'.toLowerCase();
      if (!seenRepos.add(key)) continue;
      if (!budget.take(url)) continue;
      card = HtmlBlock.github(GithubInfo(
        owner: repo[0],
        repo: repo[1],
        url: url,
      ));
    } else {
      if (!budget.take(url)) continue;
      card = HtmlBlock.link(LinkPreviewInfo(
        url: url,
        label: _anchorText(a.group(2) ?? ''),
      ));
    }

    pushText(inner.substring(cursor, a.start));
    out.add(card);
    cursor = a.end;
    carded = true;
  }

  if (!carded) return [HtmlBlock.html(paragraph)];
  pushText(inner.substring(cursor));
  return out;
}

/// 取 `<a>` 里的文字（去掉内嵌标签），作为卡片抓不到内容时的退化显示。
String _anchorText(String inner) {
  return inner
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// 段落里值得出卡的外链。
///
/// 排除站内跳转（帖子 / 用户 / 板块）、网盘按钮、图片灯箱，这些都有自己的
/// 交互；同一个 URL 在段内只留一次。
List<String> _linkPreviewUrls(String paragraph) {
  if (paragraph.contains('st-embed') || paragraph.contains('st-cloud')) {
    return const [];
  }
  final urls = <String>[];
  for (final m in _reAnchor.allMatches(paragraph)) {
    final rawAttrs = m.group(1) ?? '';
    final attrs = rawAttrs.toLowerCase();
    if (attrs.contains('cloud_button') ||
        attrs.contains('github-embed') ||
        attrs.contains('tagmention') ||
        attrs.contains('postmention') ||
        attrs.contains('usermention') ||
        attrs.contains('fancybox')) {
      continue;
    }
    final href = _reHrefHttp.firstMatch(rawAttrs)?.group(1) ?? '';
    if (href.isEmpty) continue;
    final url = href.replaceAll('&amp;', '&');
    final lower = url.toLowerCase();
    if (lower.contains('forum.smart-teach.cn')) continue;
    if (_reImageExt.hasMatch(lower)) continue;
    if (urls.contains(url)) continue;
    urls.add(url);
  }
  return urls;
}

final RegExp _reAttrPair = RegExp(r'([\w-]+)="([^"]*)"');

Map<String, String> _parseAttrs(String raw) {
  final map = <String, String>{};
  for (final m in _reAttrPair.allMatches(raw)) {
    // 占位节点里的地址是 `_attrEscape` 转义过的，这里必须还原：否则
    // `…?type=2&amp;id=123` 会把 `amp;id` 当成参数名，播放器读不到歌曲 id。
    map[m.group(1) ?? ''] = _decodeEntities(m.group(2) ?? '');
  }
  return map;
}

/// 片段里是否还有实际内容（去掉只有 `<p>` / `</p>` 这类空壳）。
bool _hasVisibleContent(String fragment) {
  final stripped = fragment.replaceAll(_reBlockWrapperTag, '').trim();
  return stripped.isNotEmpty;
}

/// 处理正文 HTML 中的图片相对路径，转绝对路径，并清理论坛扩展的
/// 非标准标签（BBCode 扩展 / 网盘卡片等），让 flutter_html 能正常渲染。
String resolveHtmlAssets(String html) {
  var out = html;

  // 1) 剥掉 <script>…</script>：s9e 及部分扩展会在正文里注入脚本，
  //    flutter_html 不执行脚本却会把源码当文本吐出来，必须移除。
  out = out.replaceAll(_reScriptBlock, '');

  // 1.1) 警告框（BBCode 扩展）：整块换成占位节点，渲染成「标题 + 消息」两行。
  out = out.replaceAllMapped(
    _reAlertBody,
    (m) => _alertPlaceholder(m.group(1) ?? '', m.group(2) ?? ''),
  );
  // 有些楼层没有外层 #aaalertbody，直接给内层 div。
  out = out.replaceAllMapped(
    _reAlertDiv,
    (m) => _alertPlaceholder(m.group(1) ?? '', m.group(2) ?? ''),
  );

  // 2) 网盘卡片（imeepo 云盘扩展）：原结构把标题、密码、按钮拆成三层 div，
  //    flutter_html 渲染出来是「| 密码」加一个孤立链接。整块换成占位节点，
  //    由渲染层画成一张带密码与打开按钮的卡片。
  //    扩展有两种输出形态（cloudbtn / a.cloud_button），必须都消费掉。
  out = out.replaceAllMapped(_reCloudCardA, (m) {
    return _cloudPlaceholder(
      body: m.group(1) ?? '',
      url: m.group(2) ?? '',
      whole: m.group(0) ?? '',
    );
  });
  out = out.replaceAllMapped(_reCloudCardB, (m) {
    final attrs = m.group(2) ?? '';
    final url = _reHrefAttr.firstMatch(attrs)?.group(1) ?? '';
    return _cloudPlaceholder(
      body: m.group(1) ?? '',
      url: url,
      whole: m.group(0) ?? '',
    );
  });

  // 2.1) 兜底：没有被整块消费掉的 <cloudbtn>（例如扩展其它形态），
  //      仍转成普通链接，避免标签消失。
  out = out.replaceAllMapped(_reCloudBtn, (m) {
    final attrs = m.group(1) ?? '';
    final href = RegExp(r'href="([^"]*)"', caseSensitive: false)
            .firstMatch(attrs)
            ?.group(1) ??
        '';
    if (href.isEmpty) return '';
    return '<a href="$href">⬇ 下载 / 打开网盘</a>';
  });

  // 2.2) 板块标签（TagMention）：正文里的 `[#板块]` 输出。
  //      原样渲染只是一串灰字链接，颜色和图标都丢了。
  out = out.replaceAllMapped(_reTagMention, (m) {
    return _tagMentionPlaceholder(m.group(1) ?? '', m.group(2) ?? '');
  });

  // 3) <cite>（引用出处）本身就在 <blockquote> 里，转成 blockquote 会套两层
  //    边框；改成斜体落款，读起来更像「引用自谁」。
  out = out.replaceAll(_reCiteOpen, '<em').replaceAll(_reCiteClose, '</em>');

  // 4) <input>（投票等扩展控件）在纯展示场景无意义，移除避免空白占位。
  out = out.replaceAll(_reInput, '');

  // 5) 媒体嵌入（B站 / 网易云 / 其他 iframe）：flutter_html 不渲染 iframe，
  //    原样保留只会留白。这里换成占位节点，由渲染层用 WebView 在帖内直接播放。
  out = out.replaceAllMapped(_reS9eEmbed, (m) {
    return _embedPlaceholder(m.group(1) ?? '', m.group(2) ?? '');
  });
  // 兜底：仍残留的裸 iframe 同样处理（hint 取播放地址本身）。
  out = out.replaceAllMapped(_reIframe, (m) {
    return _embedPlaceholder('', m.group(1) ?? '');
  });

  // 5) GitHub 仓库链接（github-embed 扩展）→ 块级仓库卡占位节点。
  out = _extractGithubEmbeds(out);

  // 6) 相对路径资源转绝对路径（图片懒加载属性 + 普通 src）。
  out = out
      .replaceAllMapped(
        RegExp(r'(data-lazy-src|data-src|src)="(/[^"]+)"',
            caseSensitive: false),
        (m) => '${m.group(1)}="${AppConfig.baseUrl}${m.group(2)}"',
      )
      .replaceAllMapped(
        RegExp(r'href="(/[^"]+)"', caseSensitive: false),
        (m) => 'href="${AppConfig.baseUrl}${m.group(1)}"',
      );

  // 7) 含图片的段落 → 「文字段 + 块级图片占位」（必须放在路径转换之后，
  //    占位节点里存绝对地址）。
  out = out.replaceAllMapped(
    _reImageBlock,
    (m) => _imageBlockPlaceholder(m.group(0) ?? ''),
  );

  // 8) 折叠块 <details> → 块级占位节点（内容默认收起）。
  out = out.replaceAllMapped(
    _reDetails,
    (m) => _detailsPlaceholder(m.group(0) ?? ''),
  );

  // 9) 代码块 <pre> → 块级占位节点，渲染成带「复制」的卡片。
  out = _codeBlockPlaceholder(out);
  return out;
}

/// 提取正文中的图片地址列表（用于全屏预览）。
///
/// 兼容 FoF Upload + FancyBox 的懒加载图片（地址在 data-lazy-src / data-src）。
List<String> extractImageUrls(String html) {
  final urls = <String>[];
  final re = RegExp(
    r'<img[^>]+(?:data-lazy-src|data-src|src)="([^"]+)"',
    caseSensitive: false,
  );
  for (final m in re.allMatches(html)) {
    urls.add(resolveAssetUrl(m.group(1)));
  }
  return urls;
}

/// Flarum 楼层引用提及：`@"username"#p123`。
final RegExp _reMentionPost = RegExp(r'@("|&quot;)([^"&]+)\1#p(\d+)');

/// Flarum 用户提及：`@"username"`。
final RegExp _reMentionUser = RegExp(r'@("|&quot;)([^"&]+)\1');

/// BBcode → 标准 Markdown 的预转换。
///
/// 站点的 s9e TextFormatter 是 Markdown + BBcode 混合解析（BBcode 还比
/// Markdown 优先），而本地预览只有 Markdown 引擎。不改写的话 `[b]粗体[/b]`
/// 会原样显示成方括号。这里只覆盖站点实际启用的、能用 Markdown 表达的那些
/// 标签；需要特殊渲染的（[CODE]、[CLOUD]、[MEDIA]、[ONEINDEX] 等）交给
/// 后面转成 HTML 标签，由正文渲染层处理。
String _bbcodeToMarkdown(String text) {
  var out = text;

  // 代码块最优先吃掉，内部不能再被其它规则改写。
  final codeBlocks = <String>[];
  out = out.replaceAllMapped(
    RegExp(r'\[code(?:=([^\]]*))?\]([\s\S]*?)\[/code\]', caseSensitive: false),
    (m) {
      final lang = (m.group(1) ?? '').trim();
      final body = (m.group(2) ?? '').trim();
      final fence = '```$lang\n$body\n```';
      codeBlocks.add(fence);
      return '\u0000CODE${codeBlocks.length - 1}\u0000';
    },
  );

  // 行内代码同样先保护起来。
  final inlineCodes = <String>[];
  out = out.replaceAllMapped(
    RegExp(r'\[c\]([\s\S]*?)\[/c\]', caseSensitive: false),
    (m) {
      inlineCodes.add('`${m.group(1) ?? ''}`');
      return '\u0000ICODE${inlineCodes.length - 1}\u0000';
    },
  );

  // 上下标：站点是 [sub]…[/sub] / [sup]…[/sup]，直出 <sub>/<sup>。
  // 必须在行内代码保护之后做，免得把代码里的方括号当语法。
  out = out.replaceAllMapped(
    RegExp(r'\[sub\]([\s\S]*?)\[/sub\]', caseSensitive: false),
    (m) => '<sub>${m.group(1)}</sub>',
  );
  out = out.replaceAllMapped(
    RegExp(r'\[sup\]([\s\S]*?)\[/sup\]', caseSensitive: false),
    (m) => '<sup>${m.group(1)}</sup>',
  );

  // 简单成对标签 → Markdown 标记。
  const simple = <String, List<String>>{
    'b': ['**', '**'],
    'i': ['*', '*'],
    'u': ['', ''], // Markdown 没有下划线，去掉标签保留文字
    's': ['~~', '~~'],
    'del': ['~~', '~~'],
    'center': ['', ''],
    'size': ['', ''],
    'color': ['', ''],
  };
  simple.forEach((tag, marks) {
    final re = RegExp('\\[$tag(?:=[^\\]]*)?\\]([\\s\\S]*?)\\[/$tag\\]',
        caseSensitive: false);
    out = out.replaceAllMapped(
        re, (m) => '${marks[0]}${m.group(1) ?? ''}${marks[1]}');
  });

  // 引用：可带作者。
  out = out.replaceAllMapped(
    RegExp(r'\[quote(?:=([^\]]*))?\]([\s\S]*?)\[/quote\]',
        caseSensitive: false),
    (m) {
      final who = (m.group(1) ?? '').trim();
      final body = (m.group(2) ?? '').trim();
      final lines = body.split('\n').map((l) => '> $l').join('\n');
      return who.isEmpty ? '$lines\n' : '> $who\n$lines\n';
    },
  );

  // 图片：`[img]url[/img]`。
  out = out.replaceAllMapped(
    RegExp(r'\[img\]([\s\S]*?)\[/img\]', caseSensitive: false),
    (m) => '![图片](${(m.group(1) ?? '').trim()})',
  );

  // 链接：`[url=地址]文字[/url]` 与 `[url]地址[/url]`。
  out = out.replaceAllMapped(
    RegExp(r'\[url=([^\]]*)\]([\s\S]*?)\[/url\]', caseSensitive: false),
    (m) => '[${m.group(2) ?? ''}](${m.group(1) ?? ''})',
  );
  out = out.replaceAllMapped(
    RegExp(r'\[url\]([\s\S]*?)\[/url\]', caseSensitive: false),
    (m) {
      final u = (m.group(1) ?? '').trim();
      return '[$u]($u)';
    },
  );

  // 列表：`[list][*]项[/list]` 与 `[list=1]`。Markdown 的列表语法要求
  // 每项独占一行，先把 [*] 换成换行加项目符号。
  out = out.replaceAllMapped(
    RegExp(r'\[list(?:=([^\]]*))?\]([\s\S]*?)\[/list\]', caseSensitive: false),
    (m) {
      final ordered = (m.group(1) ?? '').trim() == '1';
      final body = m.group(2) ?? '';
      final items = body
          .split(RegExp(r'\[\*\]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (items.isEmpty) return '';
      final lines = <String>[];
      for (var i = 0; i < items.length; i++) {
        lines.add(ordered ? '${i + 1}. ${items[i]}' : '- ${items[i]}');
      }
      return '\n${lines.join('\n')}\n';
    },
  );

  // 警告框：两组前缀不同的标签，输出站点那套 HTML 结构，
  // 这样预览和帖子页走同一份渲染（颜色、图标都一致）。
  const alertTags = <String, String>{
    // 站点只输出这四种颜色类，没有 aawarning / aabasic。
    'AINFO': 'aainfo',
    'ASUCCESS': 'aasuccess',
    'AWARNING': 'aaerror',
    // 站点没有 aabasic 这个类，[ABASIC] 输出的是裸 aaalert（无颜色修饰）。
    'ABASIC': '',
    'BERROR': 'bberror',
    'BINFO': 'bbinfo',
    'BNOTICE': 'bbnotice',
    // 站点没有 bbbasic 类；[BBASIC] 输出的是裸 bbalert-box，cls 留空即可。
    'BBASIC': '',
    'BWARNING': 'bbwarning',
    'BSUCCESS': 'bbsuccess',
  };
  alertTags.forEach((tag, cls) {
    final re =
        RegExp('\\[$tag\\]([\\s\\S]*?)\\[/$tag\\]', caseSensitive: false);
    out = out.replaceAllMapped(re, (m) {
      final body = m.group(1) ?? '';
      // aa 系列用 p.aainner，bb 系列用 span + p。
      final isAa = cls.startsWith('aa');
      if (isAa) {
        // cls 为空就是 ABASIC（裸 aaalert，没有颜色类修饰）。
        final colorCls = cls.isEmpty ? '' : ' $cls';
        return '<div id="aaalertbody"><div class="aaalert$colorCls">'
            '<p class="aainner">$body</p></div></div>';
      }
      // bb 系列的真实结构（d/27 实测）：
      //   <div id="aaalertbody"><div class="bbalert-box bbwarning">
      //     <span>WARNING: </span><p>消息</p></div></div>
      // 外层 #aaalertbody 不能少，否则渲染端的块切分会漏掉这一块；
      // 标题放 <span>，_alertPlaceholder 正是靠它拆出「标题 + 消息」。
      final title = cls.isEmpty
          ? ''
          : ' <span>${cls.replaceFirst('bb', '').toUpperCase()}: </span>';
      return '<div id="aaalertbody"><div class="bbalert-box $cls">'
          '$title<p>$body</p></div></div>';
    });
  });

  // 自定义颜色警告：[ACUSTOM]前景,背景,边框,内容[/ACUSTOM]。
  out = out.replaceAllMapped(
    RegExp(r'\[ACUSTOM\]([\s\S]*?)\[/ACUSTOM\]', caseSensitive: false),
    (m) {
      final parts = (m.group(1) ?? '').split(',');
      if (parts.length < 4) {
        return '<div id="aaalertbody"><div class="aaalert">'
            '<p class="aainner">${m.group(1) ?? ''}</p></div></div>';
      }
      final c = parts[0].trim();
      final bg = parts[1].trim();
      final bd = parts[2].trim();
      final body = parts.sublist(3).join(',').trim();
      return '<div id="aaalertbody">'
          '<div class="aaalert"><p class="aainner" '
          'style="color:$c;background-color:$bg;border-color:$bd">'
          '$body</p></div></div>';
    },
  );

  // BBcode 的自定义颜色警告：[BCUSTOM]title=标题 font=红 bg=底 border=边框[/BCUSTOM]
  // 注意它虽然叫 B*，但站点实测（d/27）输出的是 aaalert 结构而不是 bbalert-box。
  out = out.replaceAllMapped(
    RegExp(r'\[BCUSTOM\]([\s\S]*?)\[/BCUSTOM\]', caseSensitive: false),
    (m) {
      final raw = m.group(1) ?? '';
      // 值里可能带空格（title=【BCUSTOM 警告框】…），所以不能用 \S+ 直接切。
      // 按下一个 key= 的位置界定当前值的结束。
      final kv = <String, String>{};
      final keys =
          RegExp(r'(\w+)=').allMatches(raw).map((e) => e.start).toList();
      for (var i = 0; i < keys.length; i++) {
        final start = keys[i];
        final end = i + 1 < keys.length ? keys[i + 1] : raw.length;
        final seg = raw.substring(start, end);
        final eq = seg.indexOf('=');
        if (eq <= 0) continue;
        kv[seg.substring(0, eq).toLowerCase()] = seg.substring(eq + 1).trim();
      }
      final style = <String>[];
      if (kv['font'] != null) style.add('color:${kv['font']}');
      if (kv['bg'] != null) style.add('background-color:${kv['bg']}');
      if (kv['border'] != null) style.add('border-color:${kv['border']}');
      final styleAttr = style.isEmpty ? '' : ' style="${style.join(';')}"';
      final body = kv['title'] ?? '';
      return '<div id="aaalertbody"><div class="aaalert">'
          '<p class="aainner"$styleAttr>$body</p></div></div>';
    },
  );

  // 限制查看：[LOGIN] / [LIKE] / [REPLY]。服务端没登录时本就不下发内容，
  // 预览里保留一条提示，免得用户以为字丢了。
  out = out.replaceAllMapped(
    RegExp(r'\[(LOGIN|LIKE|REPLY)\]([\s\S]*?)\[/\1\]', caseSensitive: false),
    (m) {
      final kind = (m.group(1) ?? '').toUpperCase();
      var hint = '回复后可见';
      if (kind == 'LOGIN') hint = '登录后可见';
      if (kind == 'LIKE') hint = '点赞后可见';
      return '<div class="bbalert-box bbwarning"><p>'
          '${m.group(2) ?? ''}（$hint）</p></div>';
    },
  );

  // 网盘卡片：[cloud type=lz title=标题 url=地址]密码[/cloud]。
  out = out.replaceAllMapped(
    RegExp(r'\[cloud\b([^\]]*)\]([\s\S]*?)\[/cloud\]', caseSensitive: false),
    (m) {
      final attrs = m.group(1) ?? '';
      String attrOf(String key) {
        final hit = RegExp(key + r'=([^\s\]]+)', caseSensitive: false)
            .firstMatch(attrs);
        if (hit == null) return '';
        return hit.group(1)!.replaceAll(RegExp(r'^["]|["]$'), '');
      }

      final type = attrOf('type');
      final title = attrOf('title');
      final url = attrOf('url');
      final pwd = (m.group(2) ?? '').trim();
      final titleText = title.isEmpty ? '网盘链接' : title;
      final pwdHtml =
          pwd.isEmpty ? '' : '<div class="cloud_password">$pwd</div>';
      return '<div class="imeepo_cloud cloud_' +
          type +
          '">'
              '<div class="cloud_title">' +
          titleText +
          '</div>'
              '<div class="cloud_describe">' +
          url +
          '</div>' +
          pwdHtml +
          '</div>';
    },
  );

  // 嵌入资源 [media]…[/media]。
  out = out.replaceAllMapped(
    RegExp(r'\[media\]([\s\S]*?)\[/media\]', caseSensitive: false),
    (m) =>
        '<div class="st-embed" data-src="${(m.group(1) ?? '').trim()}"></div>',
  );

  // 提及 [@名字]（站点自定义）与 [reply]…[/reply]。
  out = out.replaceAllMapped(
    RegExp(r'\[@([^\]]+)\]', caseSensitive: false),
    (m) => '@"${m.group(1) ?? ''}"',
  );

  // 还原被保护的代码块。
  for (var i = 0; i < codeBlocks.length; i++) {
    out = out.replaceAll('\u0000CODE$i\u0000', codeBlocks[i]);
  }
  for (var i = 0; i < inlineCodes.length; i++) {
    out = out.replaceAll('\u0000ICODE$i\u0000', inlineCodes[i]);
  }
  return out;
}

/// 把用户输入的 Markdown 转成 HTML，供回复框下的实时预览使用。
///
/// 论坛正文由 s9e TextFormatter 渲染（Markdown + BBCode 混合），本地没法
/// 100% 复刻，这里用标准 Markdown 引擎覆盖工具栏支持的常用语法（粗体、
/// 斜体、删除线、代码、引用、链接、图片、列表、标题、代码块）。Flarum
/// 特有的楼层/用户提及（`@"xxx"#p123`、`@"xxx"`）也会渲染成提及样式，
/// 不再是一串干巴巴的原文。
String markdownToHtml(String text) {
  if (text.trim().isEmpty) return '';
  try {
    // 先做 BBcode → Markdown，再把黑幕 `>!…!<` 换成站点同款的行内
    // `<span class="spoiler">`。标准 Markdown 不认识这对定界符，不换掉的话
    // 预览里会原样露出 `>!` 和 `!<`。
    final prepared = _spoilerToDetails(_italicToEm(_bbcodeToMarkdown(text)));
    // 用 GitHub 风格扩展集，额外支持删除线 / 表格 / 自动链接，更贴近论坛
    // s9e TextFormatter 的实际渲染。
    final html = md.markdownToHtml(
      prepared,
      extensionSet: md.ExtensionSet.gitHubFlavored,
      // BBcode 转换会产出 <div class="bbalert-box"> 这类原始标签，
      // 必须让它们穿过引擎；转义掉的话预览里会看到一坨 HTML 源码。
      // 内容来自用户自己的输入框，不接外部数据，放行是安全的。
      encodeHtml: false,
    );
    return _renderMentions(_newlineToBr(html));
  } catch (e, s) {
    AppLogger.instance.swallow('utils', 'pushText', e, s);
    // 引擎异常时退化为纯文本，预览至少不空白。
    final esc = text
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    return '<p>${esc.replaceAll('\n', '<br>')}</p>';
  }
}

/// 把紧贴文字的 `_斜体_` 换成 `<em>斜体</em>`。
///
/// GFM 对 `_` 有额外限制：两侧必须是空白或行边界，否则不算强调
/// （CommonMark「intraword emphasis」规则）。所以「前面_斜体_后面」
/// 在站点上会渲染成斜体，在我们这里却是原样下划线——用户在正文中间
/// 选中一段点斜体，正好就是这个形态。
///
/// 只在内容含中日韩文字时兜底：中文紧贴是常见写法，而英文下划线
/// 多半是 `a_b_c` 这类标识符，误伤代价更大。
String _italicToEm(String text) {
  // 先保护代码块和行内代码，里面的下划线不能动。
  final guards = <String>[];
  String stash(String s) {
    guards.add(s);
    return '\u0000${guards.length - 1}\u0000';
  }

  var out = text.replaceAllMapped(
    RegExp(r'```[\s\S]*?```'),
    (m) => stash(m.group(0)!),
  );
  out = out.replaceAllMapped(
    RegExp(r'`[^`\n]+`'),
    (m) => stash(m.group(0)!),
  );

  // 只在内容含中日韩文字时兜底：`_斜体_` 前后紧贴文字，GFM 的
  // intraword 规则不认，但站点 s9e 是认的。英文的 a_b_c、my_file_name
  // 这类标识符必须原样保留，所以只对中日韩内容生效。
  out = out.replaceAllMapped(
    RegExp(r'_([^_\n]{1,80}?)_'),
    (m) {
      final body = m.group(1) ?? '';
      if (body.trim().isEmpty) return m.group(0)!;
      final hasCjk = RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]').hasMatch(body);
      if (!hasCjk) return m.group(0)!;
      return '<em>$body</em>';
    },
  );

  out = out.replaceAllMapped(
    RegExp(r'\u0000(\d+)\u0000'),
    (m) => guards[int.parse(m.group(1)!)],
  );
  return out;
}

/// 把黑幕块语法改写成 `<details>`，好让标准 Markdown 也能渲染。
///
/// 站点语法是每行以 `>!` 开头（`>` 后面必须紧跟空格，这是解析器的要求，
/// 见 s9e 的 block 正则 `>(?!!)` —— `>` 后直接跟 `!` 反而不算引用），
/// 整块以单独一行的 `!<` 收尾。
///
/// 改写后交给 `markdownToHtml`，输出的 `<details>` 会被 `_reDetails` 转成
/// 可折叠卡片，和网页端表现一致。
/// 把黑幕块语法改写成 `<details>`，好让标准 Markdown 也能渲染。
///
/// 站点语法是每行以 `>!` 开头（`>` 后面紧跟空格是解析器的要求，
/// 见 s9e 的 block 正则 `>(?!!)`），`!<` 独占一行收尾。这里整块吃掉，
/// 换成 `<details>`，避免 `>!` 被 Markdown 当成普通引用块。
String _spoilerToDetails(String text) {
  // 站点真实输出（post/48261 实测）：
  //   <span class="spoiler" onclick="removeAttribute('class')">文字</span>
  // 是**行内**标记，和 `**加粗**` 同一层，原地包住文字，不换行、不拆块。
  // s9e 里 `>!` 和 `!<` 就是一对行内定界符，跨行时才被当成块。
  //
  // 之前按块级实现（拆成独立 span 段落）是错的：会产生多余换行，
  // 而且把同一段里的其他内容挤出段落。
  return text.replaceAllMapped(
    RegExp(r'>!([\s\S]*?)!<'),
    (m) {
      final body = m.group(1) ?? '';
      // 多行内容在 span 里保留换行，交给渲染层按 <br> 处理。
      return '<span class="spoiler">$body</span>';
    },
  );
}

/// 把 HTML 里的换行转成 `<br>`。
///
/// 只在渲染阶段做，**不动用户输入的原文**。
///
/// 论坛服务端（s9e TextFormatter）本来就把段内单个换行渲染成 `<br>`：
/// 实测帖子 21963 原文三行，返回的 HTML 是 `<p>a<br>b<br>c</p>`。所以
/// 换行一直是对的，问题只在本地预览——Markdown 引擎和 flutter_html 都
/// 不认段内单换行，几行字会被挤成一整段。
///
/// 不能改输入侧（例如给行尾补两个空格）：那样虽然引擎会转 `<br>`，但
/// 空格会跟着正文一起提交上去，等于往帖子里塞看不见的垃圾。
///
/// `<pre>` 与 `<code>` 内的换行原样保留，代码块靠它分行；标签本身的
/// 换行也不动，只处理标签之外的文字。
String _newlineToBr(String html) {
  // 只处理 <p> 内部的换行。
  //
  // 之前是全文替换，结果块级标签之间的那个换行也被转成了 <br>——图片、
  // 段落之间凭空多出一个空行，预览里看着就是「间距过大」。块与块之间本来
  // 由 <p> 的边距负责，那里的换行必须原样留着。
  return html.replaceAllMapped(
    RegExp(r'<p\b[^>]*>[\s\S]*?</p>'),
    (m) => _brInsideParagraph(m.group(0)!),
  );
}

/// 把单个段落内部的换行转成 `<br>`，`<pre>` / `<code>` 内的保留。
String _brInsideParagraph(String para) {
  final out = StringBuffer();
  var i = 0;
  var preserve = 0;
  while (i < para.length) {
    final ch = para[i];
    if (ch == '<') {
      final end = para.indexOf('>', i);
      if (end < 0) {
        out.write(para.substring(i));
        break;
      }
      final tag = para.substring(i, end + 1);
      final lower = tag.toLowerCase();
      if (lower.startsWith('<pre') || lower.startsWith('<code')) {
        preserve++;
      } else if (lower.startsWith('</pre') || lower.startsWith('</code')) {
        if (preserve > 0) preserve--;
      }
      out.write(tag);
      i = end + 1;
      continue;
    }
    if (ch == '\n') {
      out.write(preserve > 0 ? '\n' : '<br>');
      i++;
      continue;
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

/// 把 Markdown 输出里的 Flarum 提及还原成可点击样式：
///   `@"username"#p123` → 楼层引用（渲染成「回复图标 + 昵称」）
///   `@"username"`      → 用户提及链接（渲染成 @昵称）
String _renderMentions(String html) {
  // 先处理带楼层引用的形式，替换后不再含 `@"…"` 前缀，避免和纯用户提及重复。
  var out = html.replaceAllMapped(_reMentionPost, (m) {
    final name = m.group(2) ?? '';
    final num = m.group(3) ?? '';
    return '<a class="PostMention" href="/d/0/$num" data-id="$num">@$name</a>';
  });
  out = out.replaceAllMapped(_reMentionUser, (m) {
    final name = m.group(2) ?? '';
    return '<a class="UserMention" href="/u/$name">@$name</a>';
  });
  return out;
}
