import 'package:cached_network_image/cached_network_image.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'tag_mention_chip.dart';
import 'package:flutter/services.dart';
// flutter_html 也导出了同名导航类型，这里隐藏掉，统一用 WebView 的版本。
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
// 自动播放策略只在 Android 平台控制器上暴露，通用接口没有这个能力。
import 'package:webview_flutter_android/webview_flutter_android.dart' as wva;

import '../core/image_saver.dart';
import '../core/services/forum_service.dart';
import '../core/services/github_repo_service.dart';
import '../core/services/link_preview_service.dart';
import '../core/services/image_cache.dart';
import '../core/services/webview_theme.dart';
import '../core/services/webview_tuning.dart';
import '../core/design_tokens.dart';
import '../core/tag_icons.dart';
import '../core/utils.dart';
import 'quote_selection_controls.dart';

/// 帖子正文 HTML 渲染。
///
/// 渲染管线是自建的，不走 flutter_html：正文先用 `package:html` 解析成
/// DOM，再由 [_DomBlockReader] 遍历成一棵 Widget 树 —— 块级元素各自成块、
/// 由 [Column] 纵向排列，行内元素聚合成 TextSpan 交给 [Text.rich]。
///
/// 为什么不用 flutter_html：3.0 把整棵树摊平成单棵 InlineSpan，块级元素
/// 被降级成 WidgetSpan 塞进同一个 RichText，同层多个块级兄弟会在同一行里
/// 互相压印，正文叠成一片。那是架构决定的，补样式补切分都堵不住。
///
/// 业务能力都在这一层保留：
/// - 楼层引用（PostMention）→「回复图标 + 昵称」，点击看原文或跳楼层；
/// - @用户提及、板块胶囊、黑幕、行内代码、上下标、删除线；
/// - 图片（含懒加载地址回退）、代码块、分割线、表格、告警框、折叠块；
/// - 长按拖选正文，选中后可「引用」。
class HtmlContent extends StatefulWidget {
  const HtmlContent({
    Key? key,
    required this.html,
    this.onImageTap,
    this.onFloorLink,
    this.onUserLink,
    this.onTagTap,
    this.onQuoteText,
    this.onNeedLogin,
    this.baseFontSize = 15,
  }) : super(key: key);

  final String html;
  final void Function(List<String> urls, int index)? onImageTap;
  final void Function(String discussionId, int postNumber)? onFloorLink;
  final void Function(String username)? onUserLink;

  /// 点正文里的板块胶囊：slug、显示名、官网色（可能为空）。
  final void Function(String slug, String name, String color)? onTagTap;

  /// 正文里点到「注册/登录」这类无 href 的登录提示锚点。
  ///
  /// 这类锚点由 Flarum 的 login2see 之类扩展输出，没有链接可跳，
  /// 但点上去应该引导用户去登录，而不是毫无反应。
  final VoidCallback? onNeedLogin;

  /// 选中一段正文后点「引用」：把选中的纯文本交出去，由外层带着帖子
  /// 信息跳转回复页。为空时不显示引用入口。
  final void Function(String selected)? onQuoteText;

  /// 正文基础字号。紧凑场景（如楼层上的站务警告条）可以调小。
  final double baseFontSize;

  @override
  State<HtmlContent> createState() => _HtmlContentState();
}

class _HtmlContentState extends State<HtmlContent> {
  // 这些 getter 让下面的渲染代码保持原样，同时保证「被缓存的 Html 控件」
  // 里的闭包每次执行时读到的都是最新的回调，而不是创建那一刻的旧引用。
  String get html => widget.html;
  void Function(List<String> urls, int index)? get onImageTap =>
      widget.onImageTap;
  void Function(String, int)? get onFloorLink => widget.onFloorLink;
  void Function(String)? get onUserLink => widget.onUserLink;
  void Function(String, String, String)? get onTagTap => widget.onTagTap;
  double get baseFontSize => widget.baseFontSize;

  /// 正文预处理结果（块切分 + 图片列表）。
  ///
  /// 纯字符串运算，但一篇长文要跑十几趟正则，随父级 setState 反复执行
  /// 就是白烧 CPU：PostTile 在点赞、表情、楼层变化时都会重建。
  String? _preparedFor;
  List<HtmlBlock> _blocks = const [];
  List<String> _imageUrls = const [];

  /// 缓存每段 HTML 的渲染控件：输入不变时返回同一个实例，Element 会直接
  /// 命中 `child.widget == newWidget` 的短路，flutter_html 不再重新解析。
  String _renderKey = '';
  final Map<String, Widget> _htmlCache = {};

  void _prepare() {
    if (_preparedFor == widget.html) return;
    _preparedFor = widget.html;
    _imageUrls = extractImageUrls(widget.html);
    _blocks = splitHtmlBlocks(resolveHtmlAssets(widget.html));
    _htmlCache.clear();
  }

  /// 影响样式的外部参数（主题色、深浅色、字号、宽度、文字缩放、方向）。
  /// 任一变化都必须让缓存失效，否则会留下上一套配色的旧控件。
  String _signature(BuildContext context, double width) {
    final scheme = Theme.of(context).colorScheme;
    final mq = MediaQuery.of(context);
    return '${scheme.brightness.index}/${scheme.primary.value}/'
        '${scheme.onSurface.value}/${scheme.surface.value}/'
        '${scheme.onSurfaceVariant.value}/${scheme.error.value}/'
        '${scheme.outline.value}/${baseFontSize}/${width.round()}/'
        '${mq.textScaleFactor}/${Directionality.of(context).index}';
  }

  /// 帖子链接：`/d/3961`、`/d/3961/2`，以及带 slug 的
  /// `/d/3905-fa-bu-you-yi-yi-nei-rong/4`。
  ///
  /// 旧写法只允许 `/d/数字/数字`，末尾带 slug 时楼层号匹配不到，
  /// 会解析成「3905 帖第 0 楼」，跳转直接变成什么都不做——用户看到的就是
  /// 「点站内链接没反应」。
  static final RegExp _floorRe =
      RegExp(r'/d/(\d+)(?:-[^/?#]*)?(?:/(\d+))?');
  static final RegExp _userRe = RegExp(r'/u/([^/?#]+)');
  static final RegExp _tagRe = RegExp(r'/t/([^/?#]+)');

  @override
  Widget build(BuildContext context) {
    _prepare();
    final imageUrls = _imageUrls;
    final blocks = _blocks;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : MediaQuery.of(context).size.width - 32;

        final signature = _signature(context, width);
        if (signature != _renderKey) {
          _renderKey = signature;
          _htmlCache.clear();
        }

        final children = <Widget>[];
        for (var i = 0; i < blocks.length; i++) {
          final block = blocks[i];
          if (block.isEmbed) {
            final info = block.embed!;
            children.add(_InlineEmbedPlayer(
              key: ValueKey('embed:$i:${info.src}'),
              src: info.src,
              landingUrl: info.landing,
              platform: info.platform,
              width: width,
              height: info.fixedHeight > 0 ? info.fixedHeight : width * 9 / 16,
            ));
          } else if (block.isCloud) {
            final info = block.cloud!;
            children.add(_CloudCard(
              key: ValueKey('cloud:$i:${info.url}'),
              url: info.url,
              title: info.title,
              password: info.password,
              type: info.type,
              width: width,
            ));
          } else if (block.isImage) {
            final info = block.image!;
            var idx = imageUrls.indexOf(info.url);
            if (idx < 0) idx = 0;
            // 图片按「快滚到了才创建」：一进帖子就把十几张图全挂上，带宽会
            // 被下面的图抢走，正在看的那张反而最后才出来。
            children.add(_LazyMount(
              key: ValueKey('lazy-img:$i:${info.url}'),
              estimatedHeight: _estimateImageHeight(width, url: info.url),
              child: _HtmlImage(
                key: ValueKey('img:$i:${info.url}'),
                url: info.url,
                onTap: () => onImageTap?.call(imageUrls, idx),
              ),
            ));
          } else if (block.isImageGroup) {
            final list = block.images!;
            children.add(_LazyMount(
              key: ValueKey('lazy-imgs:$i:${list.first.url}'),
              estimatedHeight:
                  _estimateImageHeight(width, url: list.first.url),
              child: _ImageCarousel(
                key: ValueKey('imgs:$i:${list.first.url}'),
                images: list,
                width: width,
                onTap: (index) {
                  final all = imageUrls.isEmpty
                      ? list.map((e) => e.url).toList()
                      : imageUrls;
                  final url = list[index].url;
                  var idx = all.indexOf(url);
                  if (idx < 0) idx = 0;
                  onImageTap?.call(all, idx);
                },
              ),
            ));
          } else if (block.isAlert) {
            children.add(_AlertCard(
              key: ValueKey('alert:$i:${block.alert!.title}'),
              info: block.alert!,
              width: width,
            ));
          } else if (block.isCode) {
            children.add(_CodeBlock(
              key: ValueKey('code:$i:${block.code!.text.hashCode}'),
              info: block.code!,
              width: width,
            ));
          } else if (block.isDetails) {
            children.add(_DetailsBlock(
              key: ValueKey('details:$i:${block.details!.title}'),
              info: block.details!,
              width: width,
              onImageTap: onImageTap,
              onFloorLink: onFloorLink,
              onUserLink: onUserLink,
              onTagTap: onTagTap,
              baseFontSize: baseFontSize,
            ));
          } else if (block.isGithub) {
            children.add(_GithubRepoCard(
              key: ValueKey('gh:$i:${block.github!.fullName}'),
              info: block.github!,
              width: width,
              onQuote: widget.onQuoteText,
            ));
          } else if (block.isLink) {
            children.add(_LinkPreviewCard(
              key: ValueKey('link:$i:${block.link!.url}'),
              info: block.link!,
              width: width,
              onQuote: widget.onQuoteText,
            ));
          } else if (block.html.trim().isNotEmpty) {
            children.addAll(_textBlocks(context, block.html, imageUrls, width));
          }
        }

        // 不再拦长按：正文本身已可选中（Html.selectable），长按直接拖选，
        // 选中后由 QuoteSelectionControls 浮出「复制 / 引用」。
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        );
      },
    );
  }

  /// 把一段正文 HTML 渲染出来。
  ///
  /// 这里不做二次切分 —— 渲染层 [_DomBlockReader] 自己解析整段 DOM、
  /// 自己把块级元素排成纵向列，切不切都与「块能否分开」无关了。
  /// 保留 [_LazyMount] 只是为了让长文首屏不必等整段解析：
  /// 首块立即渲染，其余滚到屏幕附近再建。
  List<Widget> _textBlocks(
    BuildContext context,
    String segment,
    List<String> imageUrls,
    double width,
  ) {
    final first = _htmlWidget(context, segment, imageUrls, selectable: true);
    // 短段没必要套懒挂载，多一层 Key 反而拖慢。
    if (segment.length < 1200) return <Widget>[first];
    return <Widget>[
      _LazyMount(
        key: ValueKey('lazy-text:${segment.hashCode}'),
        estimatedHeight: _estimateTextHeight(segment, width),
        child: first,
      ),
    ];
  }


  Widget _htmlWidget(
    BuildContext context,
    String segment,
    List<String> imageUrls, {
    bool selectable = false,
  }) {
    // 缓存键要带上可选标志：同一段文字在两种模式下渲染结果不同。
    final key = selectable ? 'sel:$segment' : segment;
    return _htmlCache.putIfAbsent(
      key,
      () => _buildHtml(context, segment, imageUrls, selectable: selectable),
    );
  }

  /// 懒挂载占位高度：按去标签后的字数估算行数。
  ///
  /// 只是给滚动条一个近似值——真正的误差由 [_LazyMount] 提前一屏挂载吸收。
  double _estimateTextHeight(String chunk, double width) {
    final text = chunk.replaceAll(RegExp(r'<[^>]*>'), '');
    final perLine = (width / (baseFontSize * 0.56)).clamp(8.0, 200.0);
    final lines = (text.length / perLine).ceil();
    return (lines * baseFontSize * 1.6 + 20).clamp(80.0, 4000.0);
  }

  



  /// 把一段 HTML 渲染成纵向排列的块。
  ///
  /// 这是整条链路的正确性核心：不用 flutter_html，而是自己用
  /// `package:html` 解析 DOM、自己遍历、自己决定布局。原因见文件头
  /// [HtmlContent] 的说明 —— flutter_html 3.0 把整棵树摊平成单棵
  /// InlineSpan，块级兄弟必然互相压印，任何补丁都堵不住所有嵌套形态。
  ///
  /// 分割点是 HTML 规范里的块级 / 行内：块级元素各自产出独立 Widget，
  /// 由 [Column] 纵向排列；行内元素聚合成 TextSpan 交给 [Text.rich]。
  Widget _buildHtml(
    BuildContext context,
    String segment,
    List<String> imageUrls, {
    bool selectable = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final env = _RenderCtx(
      scheme: scheme,
      isDark: isDark,
      buildCtx: context,
      imageUrls: imageUrls,
      baseFontSize: widget.baseFontSize,
      onImageTap: onImageTap,
      onUserLink: onUserLink,
      onFloorLink: onFloorLink,
      onTagTap: onTagTap,
      onNeedLogin: widget.onNeedLogin,
      widget: widget,
    );

    final parsed = _DomBlockReader(env, this).read(localizeHtmlLabels(segment));

    // 长按拖选正文：SelectionArea 把子树里的文字统一接管为可选中，
    // 且不像 SelectableText.rich 那样抢掉行内 WidgetSpan 的点击。
    // 选中后的「引用」入口再由 contextMenuBuilder 补上。
    if (!selectable) return parsed;
    return _QuoteSelectionArea(
      onQuote: widget.onQuoteText,
      child: parsed,
    );
  }

  /// 正文里的链接点击：分派到楼层 / 用户 / 图片 / 外链。
  void _handleLink(
    BuildContext context,
    String? url,
    List<String> imageUrls, {
    Map<Object, String>? attributes,
    dom.Element? element,
  }) async {
    if (url == null || url.isEmpty) return;

    // 图片直链（如 FancyBox 的 <a href="….jpg"> 包着 <img>）：
    // 走应用内预览，绝不能跳浏览器。
    final lower = url.toLowerCase();
    final isImage =
        RegExp(r'\.(png|jpe?g|gif|webp|bmp|avif)(\?|#|$)').hasMatch(lower) ||
            lower.contains('/assets/files/') && imageUrls.contains(url);
    if (isImage) {
      var idx = imageUrls.indexOf(url);
      if (idx < 0) idx = 0;
      onImageTap?.call(imageUrls.isEmpty ? [url] : imageUrls, idx);
      return;
    }

    // 楼层引用跳转。带 data-id 的那类（官网的 PostMention）优先弹窗看原文，
    // 拿到 postId 就不跳楼层——点名字是为了看被回复的那句话，不是导航。
    final floor = _floorRe.firstMatch(url);
    if (floor != null) {
      final postId = (attributes?['data-id'] ?? '').trim();
      if (postId.isNotEmpty) {
        final label = (element?.text ?? '').trim();
        _showQuoteDialog(
          context,
          name: label.isNotEmpty ? label : '原回复',
          postId: postId,
        );
        return;
      }
      final dId = floor.group(1) ?? '';
      final num = int.tryParse(floor.group(2) ?? '') ?? 0;
      // 只有带明确楼层号才是「跳楼层」。像 /d/2232-i3-6100... 这种是帖子
      // 的规范短链（标题 slug），没有楼层号，落到这里的 num 是 0。
      // 早先不分情况直接 onFloorLink，等于让列表去跳第 0 楼——那个楼层
      // 不存在，界面毫无反应，看起来就是「链接点不了」，只能靠长按选中
      // 证明它确实是段文字。
      if (dId.isNotEmpty && num > 0) {
        onFloorLink?.call(dId, num);
        return;
      }
      // 站内帖子短链（没有楼层号）：直接进那个帖子，而不是把论坛页面塞进
      // 内置浏览器——那样既丢了原生阅读界面，返回后还得重新找位置。
      if (dId.isNotEmpty) {
        onFloorLink?.call(dId, 1);
        return;
      }
    }

    // 用户主页跳转
    final user = _userRe.firstMatch(url);
    if (user != null) {
      // 同上：/u/ 后面可能是 URL 编码过的用户名。
      final uname = Uri.decodeComponent(user.group(1) ?? '').trim();
      if (uname.isNotEmpty) {
        onUserLink?.call(uname);
        return;
      }
    }

    // 外部链接：先在应用内打开（顶部可切到系统浏览器）。直接甩到浏览器
    // 会把用户从帖子里踢出去，读完还得自己找回来。
    final uri = Uri.tryParse(url);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      final host =
          uri.host.startsWith('www.') ? uri.host.substring(4) : uri.host;
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => _LinkBrowserPage(
            url: url,
            title: host.isEmpty ? '外部链接' : host,
          ),
        ),
      );
    }
  }
}

/// 把 HTML 解析成 DOM，再渲染成纵向排列的 Widget。
///
/// 这是替代 flutter_html 的核心：不经过任何「整棵树摊平成 InlineSpan」的
/// 路径，块级元素每个都产出独立 Widget 交给 [Column] 排，行内元素聚合成
/// [TextSpan] 交给 [Text.rich]。分割点是 HTML 规范里的块级 / 行内，不存在
/// 「切不干净就叠字」的模糊地带。
///
/// 业务钩子都收在 [_RenderCtx] 里，这个类只负责「长什么样、怎么排」。
class _DomBlockReader {
  _DomBlockReader(this.env, this.owner);

  final _RenderCtx env;
  final _HtmlContentState owner;

  ColorScheme get scheme => env.scheme;
  bool get isDark => env.isDark;
  double get fontSize => env.baseFontSize;

  /// 正文行高倍数。
  static const double _lineHeight = 1.6;

  /// 入口。解析失败或空内容时退回纯文本，绝不返回空白。
  Widget read(String html) {
    dom.Document doc;
    try {
      doc = html_parser.parse(html);
    } catch (_) {
      return _plain(html);
    }
    final body = doc.body;
    if (body == null) return _plain(html);
    final blocks = _blocksOf(body.nodes, _ListKind.none);
    if (blocks.isEmpty) {
      // 兜底走纯文本时也要先摘掉 script/style，否则整段 JS 会被当正文显示。
      final clone = body.clone(true);
      for (final junk in clone.querySelectorAll('script, style, link')) {
        junk.remove();
      }
      final text = clone.text.trim();
      if (text.isEmpty) return const SizedBox.shrink();
      return Text(text, style: _bodyStyle());
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: blocks,
    );
  }

  Widget _plain(String html) {
    final text = html.replaceAll(RegExp(r'<[^>]*>'), '').trim();
    if (text.isEmpty) return const SizedBox.shrink();
    return Text(text, style: _bodyStyle());
  }

  TextStyle _bodyStyle() => TextStyle(
        fontSize: fontSize,
        height: _lineHeight,
        color: scheme.onSurface,
      );

  /// 把一组节点渲染成纵向排列的块。相邻的行内节点先攒成一段，只有块级
  /// 元素才打断段落单独成块 —— 这是页面能正常分行的根本。
  List<Widget> _blocksOf(List<dom.Node> nodes, _ListKind listKind) {
    final out = <Widget>[];
    var run = <InlineSpan>[];

    void flush() {
      if (run.isEmpty) return;
      final spans = List<InlineSpan>.from(run);
      run = <InlineSpan>[];
      if (spans.every(
        (s) => s is TextSpan && (s.text ?? '').trim().isEmpty,
      )) {
        return;
      }
      out.add(Text.rich(
        TextSpan(style: _bodyStyle(), children: spans),
        softWrap: true,
      ));
    }

    for (final node in nodes) {
      if (node is dom.Text) {
        final raw = node.text;
        if (raw.trim().isEmpty) {
          if (run.isNotEmpty && raw.contains(' ')) {
            run.add(const TextSpan(text: ' '));
          }
          continue;
        }
        run.add(TextSpan(text: _squash(raw)));
        continue;
      }
      if (node is! dom.Element) continue;
      final tag = node.localName?.toLowerCase() ?? '';
      // script / style 里的内容不是正文。论坛每个代码块后面都跟一段
      // highlight.js 的 <script>，不过滤就会被当成文字渲染出来。
      if (_skipTags.contains(tag)) continue;

      if (_blockTags.contains(tag)) {
        flush();
        final w = _renderBlock(node, tag, listKind);
        if (w != null) out.add(w);
        continue;
      }
      final span = _inlineSpan(node, tag, const _CumStyle());
      if (span != null) run.add(span);
    }
    flush();
    return out;
  }

  /// HTML 源码里的换行不该在正文里体现成空行，压成一个空格。
  static String _squash(String t) =>
      t.replaceAll(RegExp(r'[ \t\r\n]+'), ' ');

  /// 不是正文、必须整棵跳过的标签。
  static const Set<String> _skipTags = {
    'script', 'style', 'link', 'meta', 'noscript', 'template', 'head',
  };

  /// 自己成块、由 Column 纵向排列的标签。
  static const Set<String> _blockTags = {
    'p', 'div', 'section', 'article', 'header', 'footer', 'main', 'aside',
    'nav', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'blockquote',
    'pre', 'table', 'figure', 'figcaption', 'details', 'summary', 'hr',
    'dl', 'dt', 'dd', 'address', 'fieldset', 'form',
  };

  Widget? _renderBlock(dom.Element el, String tag, _ListKind listKind) {
    switch (tag) {
      case 'hr':
        return _hr();
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        return _heading(el, tag);
      case 'ul':
        return _list(el, _ListKind.bullet);
      case 'ol':
        return _list(el, _ListKind.number);
      case 'blockquote':
        return _blockquote(el);
      case 'pre':
        return _pre(el);
      case 'table':
        return _table(el);
      case 'details':
        return _details(el);
      case 'summary':
      case 'dt':
        return _para(el, bold: true);
      case 'dd':
        return Padding(
          padding: const EdgeInsets.only(left: 16, bottom: 4),
          child: _para(el),
        );
      case 'p':
        return _para(el);
      default:
        return _container(el);
    }
  }

  /// 通用容器（div / section / figure ...）：内部还有块级子节点就继续
  /// 纵向排，否则当一段文字。
  Widget? _container(dom.Element el) {
    // alert 提示框（BBCode [AWARNING] 系列）：整块接管成带色底的横幅，
    // 不再按普通容器排版。必须在递归子节点之前判断，否则里面的
    // <p> 会先被拆成普通段落。
    final alert = _alertTheme(el.classes.toList());
    if (alert != null) {
      final text = el.text.trim();
      if (text.isNotEmpty) {
        final w = (MediaQuery.of(env.buildCtx).size.width - 64)
            .clamp(220.0, 560.0);
        return _AlertBox(
          text: text,
          color: alert.color,
          icon: alert.icon,
          width: w,
        );
      }
    }
    final hasBlock = el.nodes.any(
      (n) => n is dom.Element && _blockTags.contains(n.localName ?? ''),
    );
    final align = _textAlign(el);
    if (hasBlock) {
      final children = _blocksOf(el.nodes, _ListKind.none);
      if (children.isEmpty) return null;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      );
    }
    final spans = _inlineChildrenOf(el);
    if (spans.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text.rich(
        TextSpan(style: _bodyStyle(), children: spans),
        textAlign: align,
        softWrap: true,
      ),
    );
  }

  TextAlign? _textAlign(dom.Element el) {
    final s = (el.attributes['style'] ?? '').toLowerCase();
    if (s.contains('text-align')) {
      if (s.contains('center')) return TextAlign.center;
      if (s.contains('right')) return TextAlign.right;
      if (s.contains('left')) return TextAlign.left;
    }
    final cls = el.classes.map((c) => c.toLowerCase());
    if (cls.contains('text-center') || cls.contains('centered')) {
      return TextAlign.center;
    }
    return null;
  }

  Widget _hr() => Container(
        height: 1,
        margin: const EdgeInsets.symmetric(vertical: 12),
        color: scheme.onSurface.withOpacity(0.14),
      );

  Widget _heading(dom.Element el, String tag) {
    const sizes = {
      'h1': 22.0,
      'h2': 20.0,
      'h3': 18.0,
      'h4': 16.0,
      'h5': 15.0,
      'h6': 14.0,
    };
    final spans = _inlineChildrenOf(el);
    if (spans.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Text.rich(
        TextSpan(
          style: TextStyle(
            fontSize: sizes[tag] ?? fontSize,
            height: 1.35,
            fontWeight: FontWeight.bold,
            color: scheme.onSurface,
          ),
          children: spans,
        ),
        softWrap: true,
      ),
    );
  }

  Widget? _para(dom.Element el, {bool bold = false}) {
    // <p> 里也可能嵌块级元素（论坛的 [*] 列表项就是 <li><p>…</p></li>，
    // 或者表格里塞了列表）。这时必须纵向排，摊成一行会叠字。
    final hasBlock = el.nodes.any(
      (n) => n is dom.Element && _blockTags.contains(n.localName ?? ''),
    );
    if (hasBlock) {
      final blocks = _blocksOf(el.nodes, _ListKind.none);
      if (blocks.isNotEmpty) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: blocks,
          ),
        );
      }
    }
    // 段内混排的图片单独成块。
    //
    // 以行内 WidgetSpan 参与排版时，图片高度会撑大整行框，文字被挤到图片
    // 垂直中点，图与字之间空出一大块。这里把 <img>（含被 <a> 包着的）从
    // 行内序列里摘出来，改成纵向排列的独立图片块；纯图段落本来就走块级
    // 通道，不受影响。
    final hasImg = el.querySelectorAll('img').isNotEmpty;
    if (hasImg) {
      final mixed = _mixedWithImage(el);
      if (mixed != null) return mixed;
    }
    final spans = _inlineChildrenOf(el);
    if (spans.isEmpty) return null;
    final style = bold
        ? _bodyStyle().copyWith(fontWeight: FontWeight.w600)
        : _bodyStyle();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text.rich(
        TextSpan(style: style, children: spans),
        textAlign: _textAlign(el),
        softWrap: true,
      ),
    );
  }

  /// 段落里文字与图片混排时的排版：切成若干「文字段 / 图片段」纵向排。
  ///
  /// 图片若留在行内，会把它所在那一行的行框撑到图片高度，文字被挤到
  /// 垂直中点，图与字之间出现巨大空白。把图片摘成独占一行的块，文字
  /// 按正常行高排在图片上方、下方，观感与网页端一致。
  ///
  /// 返回 null 表示这张图本来就独占一行（前后没有文字），交给行内渲染
  /// 反而更省事。
  Widget? _mixedWithImage(dom.Element el) {
    final parts = <Widget>[];
    var pending = <dom.Node>[];

    void flushText() {
      if (pending.isEmpty) return;
      final spans = <InlineSpan>[];
      _collect(pending, const _CumStyle(), spans);
      pending = <dom.Node>[];
      if (spans.isEmpty) return;
      parts.add(Text.rich(TextSpan(style: _bodyStyle(), children: spans)));
    }

    for (final node in el.nodes.toList()) {
      final isImg = node is dom.Element &&
          node.localName?.toLowerCase() == 'img';
      if (!isImg) {
        pending.add(node);
        continue;
      }
      flushText();
      final span = _image(node, inline: false);
      if (span is WidgetSpan) {
        parts.add(Align(
          alignment: Alignment.centerLeft,
          child: span.child,
        ));
      }
    }
    flushText();

    // 只有一个部分说明没有文字夹着图片，不干预。
    if (parts.length < 2) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: parts,
      ),
    );
  }

  Widget _pre(dom.Element el) {
    // 论坛在代码块后面挂了一段 highlight.js 的 <script>，直接取 el.text
    // 会把它当代码内容打印出来。先把 script/style 摘掉再取文字。
    // 论坛在代码块后面挂了一段 highlight.js 的 <script>，直接取 el.text
    // 会把它当代码内容打印出来。先把 script/style 摘掉再取文字。
    final clone = el.clone(true);
    for (final junk in clone.querySelectorAll('script, style, link')) {
      junk.remove();
    }
    final code = clone.text.replaceAll(RegExp(r'^\n+'), '').trimRight();
    if (code.isEmpty) return const SizedBox.shrink();
    // 超长代码块限高：不限的话一段几百行的配置/日志会把整楼撑到十几屏，
    // 中间那些没法读，滚动也难定位。上限取视口高度的六成，够看清结构，
    // 又不至于把人堵在代码里。
    final maxHeight = MediaQuery.of(env.buildCtx).size.height * 0.6;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF1C1F1C)
            : scheme.onSurface.withOpacity(0.86),
        borderRadius: BorderRadius.circular(6),
        border: isDark
            ? Border.all(color: Colors.white.withOpacity(0.10), width: 0.8)
            : null,
      ),
      // 限高只对「行数多到超过上限」的代码块生效。
      //
      // 不能直接套纵向 SingleChildScrollView：它在无界高度里取不到自身高度
      // 会报错，而 ConstrainedBox 只给上限、LimitedBox 只在父级无界时才生效
      // （这里父级是有界 Column），两者都不可靠。代码块内层是横向滚动、
      // 文字不换行，所以高度就是行数乘以行高，直接按行数判断最稳。
      child: _codeBox(code, maxHeight),
    );
  }

  /// 代码正文：行数在限高内就原样铺开，超了才包一层限高的纵向滚动。
  Widget _codeBox(String code, double maxHeight) {
    final style = TextStyle(
      fontFamily: 'monospace',
      fontSize: fontSize - 1,
      height: 1.45,
      color: isDark ? const Color(0xFFE6E9E6) : scheme.surface,
    );
    final content = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Text(code, style: style),
    );
    final lines = '\n'.allMatches(code).length + 1;
    final estimated = lines * (fontSize - 1) * 1.45;
    if (estimated <= maxHeight) return content;
    return SizedBox(
      height: maxHeight,
      child: SingleChildScrollView(child: content),
    );
  }

  Widget _blockquote(dom.Element el) {
    final children = _blocksOf(el.nodes, _ListKind.none);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: scheme.primary.withOpacity(0.09),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      child: children.isEmpty
          ? const SizedBox.shrink()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: children,
            ),
    );
  }

  Widget _list(dom.Element el, _ListKind kind) {
    var n = int.tryParse(el.attributes['start'] ?? '') ?? 1;
    final items = <Widget>[];
    for (final child in el.children) {
      final name = child.localName?.toLowerCase() ?? '';
      if (name != 'li') {
        final w = _renderBlock(child, name, kind);
        if (w != null) items.add(w);
        continue;
      }
      final bullet = kind == _ListKind.number ? '$n.' : '•';
      n++;
      items.add(_listItem(child, bullet));
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 4, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: items,
      ),
    );
  }

  Widget _listItem(dom.Element li, String bullet) {
    final hasBlock = li.nodes.any(
      (n) => n is dom.Element && _blockTags.contains(n.localName ?? ''),
    );
    Widget body;
    if (hasBlock) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: _blocksOf(li.nodes, _ListKind.none),
      );
    } else {
      body = Text.rich(
        TextSpan(style: _bodyStyle(), children: _inlineChildrenOf(li)),
        softWrap: true,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 20, child: Text(bullet, style: _bodyStyle())),
          Expanded(child: body),
        ],
      ),
    );
  }

  Widget _table(dom.Element el) {
    // 先按全表最大列数铺平，宽表就横向滚动，不要挤压单元格。
    var colCount = 0;
    for (final tr in el.querySelectorAll('tr')) {
      final n = tr.children
          .where((c) =>
              (c.localName ?? '') == 'td' || (c.localName ?? '') == 'th')
          .length;
      if (n > colCount) colCount = n;
    }
    if (colCount == 0) return const SizedBox.shrink();
    // 单元格等宽，但整表有最小宽度：代码列往往很长，太挤会挤成竖排。
    final totalWidth = MediaQuery.of(env.buildCtx).size.width - 32;
    final minWidth = (colCount * 120.0).clamp(totalWidth, 2000.0);

    final rows = <Widget>[];
    for (final tr in el.querySelectorAll('tr')) {
      final cells = <Widget>[];
      for (final cell in tr.children) {
        final name = cell.localName?.toLowerCase() ?? '';
        if (name != 'td' && name != 'th') continue;
        final isHead = name == 'th';
        cells.add(Container(
          width: minWidth / colCount,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            border: Border.all(color: scheme.outline, width: 0.8),
            color: isHead ? scheme.primary.withOpacity(0.08) : null,
          ),
          child: _cellContent(cell, isHead),
        ));
      }
      if (cells.isEmpty) continue;
      // IntrinsicHeight 让同一行单元格等高，边框才对得齐；不套它会出现
      // 「上一行矮、下一行压上来」的错位。
      rows.add(IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: cells,
        ),
      ));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: rows,
        ),
      ),
    );
  }

  /// 单元格内容：里面还有块级元素（段落、列表、表格）时就按块纵排，
  /// 否则才当成一段行内文字 —— 一律摊平会把多段压成同一行。
  Widget _cellContent(dom.Element cell, bool isHead) {
    final hasBlock = cell.nodes.any(
      (n) => n is dom.Element && _blockTags.contains(n.localName ?? ''),
    );
    if (hasBlock) {
      final blocks = _blocksOf(cell.nodes, _ListKind.none);
      if (blocks.isNotEmpty) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: blocks,
        );
      }
    }
    return Text.rich(
      TextSpan(
        style: _bodyStyle().copyWith(
          fontWeight: isHead ? FontWeight.bold : null,
        ),
        children: _inlineChildrenOf(cell),
      ),
      softWrap: true,
    );
  }

  Widget _details(dom.Element el) {
    dom.Element? summary;
    for (final c in el.children) {
      if ((c.localName ?? '') == 'summary') {
        summary = c;
        break;
      }
    }
    final title = summary?.text.trim() ?? '详情';
    final bodyNodes = summary == null
        ? el.nodes
        : el.nodes.where((n) => n != summary).toList();
    final children = _blocksOf(bodyNodes, _ListKind.none);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Theme(
        data: Theme.of(env.buildCtx)
            .copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 6),
          title: Text(
            title.isEmpty ? '详情' : title,
            style: _bodyStyle().copyWith(
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          children: children,
        ),
      ),
    );
  }

  /// 把一个元素的子节点渲染成行内序列。
  List<InlineSpan> _inlineChildrenOf(dom.Element el) {
    final out = <InlineSpan>[];
    _collect(el.nodes, const _CumStyle(), out);
    return out;
  }

  /// 递归收集行内内容。[inherited] 沿树向下累积，值传递所以嵌套不污染。
  void _collect(
    List<dom.Node> nodes,
    _CumStyle inherited,
    List<InlineSpan> out,
  ) {
    for (final node in nodes) {
      if (node is dom.Text) {
        final t = _squash(node.text);
        if (t.trim().isEmpty) {
          if (out.isNotEmpty && t.contains(' ')) {
            out.add(const TextSpan(text: ' '));
          }
          continue;
        }
        out.add(TextSpan(text: t, style: inherited.toTextStyle(scheme, isDark)));
        continue;
      }
      if (node is! dom.Element) continue;
      final tag = node.localName?.toLowerCase() ?? '';
      if (_skipTags.contains(tag)) continue;
      if (_blockTags.contains(tag) && tag != 'br') {
        // 行内流里忽然冒出一个块级元素：只取它的文字，并在前后补换行，
        // 别把它的子节点直接铺进来 —— 那会让块边界消失、文字压在一起。
        final text = node.text.replaceAll(RegExp(r'[ \t\r\n]+'), ' ').trim();
        if (text.isEmpty) continue;
        if (out.isNotEmpty) out.add(const TextSpan(text: '\n'));
        out.add(TextSpan(
          text: text,
          style: inherited.toTextStyle(scheme, isDark),
        ));
        out.add(const TextSpan(text: '\n'));
        continue;
      }
      final span = _inlineSpan(node, tag, inherited);
      if (span != null) out.add(span);
    }
  }

  InlineSpan? _inlineSpan(dom.Element el, String tag, _CumStyle inherited) {
    switch (tag) {
      case 'br':
        return const TextSpan(text: '\n');
      case 'strong':
      case 'b':
        return _wrap(el, inherited.bold());
      case 'em':
      case 'i':
        return _wrap(el, inherited.italic());
      case 'u':
        return _wrap(el, inherited.addUnderline());
      case 'del':
      case 's':
      case 'strike':
        return _wrap(el, inherited.addStrike());
      case 'code':
        return _wrap(el, inherited.addCode());
      case 'sub':
        return _wrap(el, inherited.addSub());
      case 'sup':
        return _wrap(el, inherited.addSup());
      case 'cite':
        return _wrap(el, inherited.addCite());
      case 'span':
        final chip = _tagChip(el, inherited);
        if (chip != null) return chip;
        final spoiler = _spoiler(el);
        if (spoiler != null) return spoiler;
        return _wrap(el, inherited.withStyle(el.attributes['style']));
      case 'a':
        return _anchor(el, inherited);
      case 'img':
        return _image(el);
      default:
        return _wrap(el, inherited);
    }
  }

  /// 把元素内容包成一段带样式的行内。
  InlineSpan? _wrap(
    dom.Element el,
    _CumStyle next,
  ) {
    // 样式已经由 [_collect] 逐段合并进每个 TextSpan 的 style 里，
    // 这里只负责把结果收成一个节点：单节点直接返回，避免无谓嵌套。
    final out = <InlineSpan>[];
    _collect(el.nodes, next, out);
    if (out.isEmpty) return null;
    if (out.length == 1) return out.first;
    return TextSpan(children: out);
  }

  /// `<a>`：分派到各业务钩子。
  InlineSpan? _anchor(dom.Element el, _CumStyle inherited) {
    final href = el.attributes['href'] ?? '';
    final label = el.text.trim();
    final cls = el.classes.map((c) => c.toLowerCase()).toSet();

    // 楼层引用。
    if (cls.contains('postmention') ||
        (el.attributes['data-id'] != null && _floorRe.hasMatch(href))) {
      final name = label.isNotEmpty ? label : '原回复';
      final postId = (el.attributes['data-id'] ?? '').trim();
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: _PostMentionInline(
          name: name,
          color: scheme.primary,
          onTap: () => owner._handleLink(
            env.buildCtx,
            href,
            env.imageUrls,
            attributes: el.attributes,
            element: el,
          ),
        ),
      );
    }

    // @用户。
    if (cls.contains('usermention') ||
        cls.contains('mention') ||
        _userRe.hasMatch(href)) {
      final uname = Uri.decodeComponent(
        _userRe.firstMatch(href)?.group(1) ?? '',
      ).trim();
      final text = label.isNotEmpty ? label : (uname.isEmpty ? '' : '@$uname');
      if (text.isEmpty) return null;
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: GestureDetector(
          onTap: uname.isEmpty ? null : () => env.onUserLink?.call(uname),
          child: Text(
            text,
            style: TextStyle(
              fontSize: fontSize,
              color: scheme.primary,
              height: 1.2,
            ),
          ),
        ),
      );
    }

    // 板块提及。
    if (cls.contains('tagmention')) {
      final slug = _tagRe.firstMatch(href)?.group(1) ?? '';
      final style = el.attributes['style'] ?? '';
      final colorHex =
          RegExp(r'--color:\s*(#[0-9a-fA-F]{3,8})').firstMatch(style)?.group(1) ??
              '';
      final iconEl = el.querySelector('i');
      if (label.isEmpty) return null;
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: TagMentionChip(
          name: label,
          icon: TagIcons.fromFaClass(iconEl?.attributes['class'] ?? ''),
          color: colorFromHex(colorHex, fallback: scheme.primary),
          onTap: slug.isEmpty || env.onTagTap == null
              ? null
              : () => env.onTagTap!(slug, label, colorHex),
        ),
      );
    }

    // 列表里的普通外链：显示成预览卡。必须在这里拦下，否则会被当成
    // 普通行内链接，卡片样式全丢。
    if (_isListPreviewLink(el, href)) {
      final depth = _listDepth(el);
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: _LinkPreviewCard(
          info: LinkPreviewInfo(url: href, label: label),
          width: (MediaQuery.of(env.buildCtx).size.width - 64 - depth * 20)
              .clamp(180.0, 520.0),
          onQuote: env.widget.onQuoteText,
        ),
      );
    }

    // 普通链接：保持行内，用 recognizer 接管点击。
    if (label.isEmpty) {
      final inner = <InlineSpan>[];
      _collect(el.nodes, inherited, inner);
      if (inner.isEmpty) return null;
      return inner.length == 1 ? inner.first : TextSpan(children: inner);
    }
    final isLogin =
        el.classes.any((c) => c.toLowerCase().contains('login'));
    return TextSpan(
      text: label,
      style: TextStyle(
        fontSize: fontSize,
        height: _lineHeight,
        color: scheme.primary,
        decoration: href.isEmpty ? null : TextDecoration.underline,
        decorationColor: scheme.primary.withOpacity(0.4),
      ),
      recognizer: _TapLinkRecognizer(
        href: href,
        onNeedLogin: env.onNeedLogin,
        onLink: () => owner._handleLink(
          env.buildCtx,
          href,
          env.imageUrls,
          attributes: el.attributes,
          element: el,
        ),
      ),
    );
  }

  /// s9e 黑幕。
  InlineSpan? _spoiler(dom.Element el) {
    if (!el.classes.any((c) => c.toLowerCase() == 'spoiler')) return null;
    final text = el.text.trim();
    if (text.isEmpty) return null;
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: _SpoilerInline(text: text, dark: isDark),
    );
  }

  /// 板块胶囊（st-tagxb 扩展输出）。
  InlineSpan? _tagChip(dom.Element el, _CumStyle inherited) {
    if (!el.classes.any((c) => c.toLowerCase() == 'st-tagxb')) return null;
    final name = el.attributes['data-name'] ?? '';
    if (name.isEmpty) return null;
    final colorHex = el.attributes['data-color'] ?? '';
    final href = el.attributes['data-url'] ?? '';
    final slug = _tagRe.firstMatch(href)?.group(1) ?? '';
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: TagMentionChip(
        name: name,
        icon: TagIcons.fromFaClass(el.attributes['data-icon'] ?? ''),
        color: colorFromHex(colorHex, fallback: scheme.primary),
        onTap: slug.isEmpty || env.onTagTap == null
            ? null
            : () => env.onTagTap!(slug, name, colorHex),
      ),
    );
  }

  InlineSpan? _image(dom.Element el, {bool inline = true}) {
    var src = el.attributes['src'] ?? '';
    if (src.isEmpty) src = el.attributes['data-lazy-src'] ?? '';
    if (src.isEmpty) src = el.attributes['data-src'] ?? '';
    if (src.isEmpty) return null;
    final url = resolveAssetUrl(src);
    if (url.isEmpty) return null;
    final lower = url.toLowerCase();
    if (lower.startsWith('data:') ||
        lower.endsWith('.svg') ||
        url.startsWith('asset:')) {
      return null;
    }
    var idx = env.imageUrls.indexOf(url);
    if (idx < 0) idx = 0;
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: _HtmlImage(
        url: url,
        inline: inline,
        onTap: () => env.onImageTap?.call(env.imageUrls, idx),
      ),
    );
  }

  static final RegExp _floorRe = RegExp(r'/d/(\d+)(?:/(\d+))?');
  static final RegExp _userRe = RegExp(r'/u/([^/?#]+)');
  static final RegExp _tagRe = RegExp(r'/t/([^/?#]+)');
}

enum _ListKind { none, bullet, number }

/// 行内样式沿树向下累积的载体。值传递，不改已传出的对象。
class _CumStyle {
  const _CumStyle({
    this.strong = false,
    this.em = false,
    this.underline = false,
    this.strike = false,
    this.code = false,
    this.sub = false,
    this.sup = false,
    this.cite = false,
    this.styleAttr,
  });

  final bool strong;
  final bool em;
  final bool underline;
  final bool strike;
  final bool code;
  final bool sub;
  final bool sup;
  final bool cite;
  final String? styleAttr;

  _CumStyle bold() => _copy(strong: true);
  _CumStyle italic() => _copy(em: true);
  _CumStyle addUnderline() => _copy(underline: true);
  _CumStyle addStrike() => _copy(strike: true);
  _CumStyle addCode() => _copy(code: true);
  _CumStyle addSub() => _copy(sub: true);
  _CumStyle addSup() => _copy(sup: true);
  _CumStyle addCite() => _copy(cite: true);

  _CumStyle withStyle(String? s) => _copy(styleAttr: s);

  _CumStyle _copy({
    bool? strong,
    bool? em,
    bool? underline,
    bool? strike,
    bool? code,
    bool? sub,
    bool? sup,
    bool? cite,
    String? styleAttr,
  }) =>
      _CumStyle(
        strong: strong ?? this.strong,
        em: em ?? this.em,
        underline: underline ?? this.underline,
        strike: strike ?? this.strike,
        code: code ?? this.code,
        sub: sub ?? this.sub,
        sup: sup ?? this.sup,
        cite: cite ?? this.cite,
        styleAttr: styleAttr ?? this.styleAttr,
      );

  /// 没有额外样式时返回 null，减少 TextSpan 嵌套。
  TextStyle? toTextStyle(ColorScheme scheme, bool isDark) {
    final hasColor = _inlineColor() != null;
    final hasSize = _inlineSize() != null;
    if (!strong &&
        !em &&
        !underline &&
        !strike &&
        !code &&
        !sub &&
        !sup &&
        !cite &&
        !hasColor &&
        !hasSize) {
      return null;
    }
    var style = TextStyle();
    if (strong) style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    if (em) style = style.merge(const TextStyle(fontStyle: FontStyle.italic));
    if (underline) {
      style = style.merge(
        const TextStyle(decoration: TextDecoration.underline),
      );
    }
    if (strike) {
      style = style.merge(TextStyle(
        decoration: TextDecoration.lineThrough,
        decorationColor: scheme.onSurface.withOpacity(0.75),
      ));
    }
    final color = _inlineColor();
    if (color != null) style = style.merge(TextStyle(color: color));
    if (code) {
      style = style.merge(TextStyle(
        fontFamily: 'monospace',
        backgroundColor: scheme.onSurface.withOpacity(isDark ? 0.10 : 0.09),
        color: isDark
            ? AppTokens.readableOn(scheme.primary, const Color(0xFF232623))
            : scheme.primary,
      ));
    }
    // 上下标只缩字号。TextStyle 没有基线偏移能力，真正的下移/上抬
    // 要靠 WidgetSpan 包一个 Transform，这里按「缩小 + 不改行高」处理，
    // 视觉上已能和正文区分，且不会撑破行距。
    if (sub) {
      style = style.merge(const TextStyle(fontSize: 11.5));
    }
    if (sup) {
      style = style.merge(const TextStyle(fontSize: 11.5));
    }
    if (cite) {
      style = style.merge(TextStyle(
        fontSize: 12.5,
        color: scheme.onSurface.withOpacity(0.6),
        fontStyle: FontStyle.italic,
      ));
    }
    final size = _inlineSize();
    if (size != null) style = style.merge(TextStyle(fontSize: size));
    return style;
  }

  Color? _inlineColor() {
    final s = styleAttr;
    if (s == null) return null;
    final m = RegExp(r'color:\s*([#\w(),.\s%]+)').firstMatch(s);
    if (m == null) return null;
    final v = m.group(1)!.trim();
    if (v.startsWith('#')) return colorFromHex(v);
    switch (v.toLowerCase()) {
      case 'red':
        return const Color(0xFFE5484D);
      case 'green':
        return const Color(0xFF30A46C);
      case 'blue':
        return const Color(0xFF3E63DD);
      case 'orange':
        return const Color(0xFFF76B15);
      case 'yellow':
        return const Color(0xFFFFB224);
      case 'purple':
        return const Color(0xFF8E4EC6);
      case 'gray':
      case 'grey':
        return const Color(0xFF8B8D98);
      case 'white':
        return Colors.white;
      case 'black':
        return Colors.black;
      default:
        return null;
    }
  }

  double? _inlineSize() {
    final s = styleAttr;
    if (s == null) return null;
    final m = RegExp(r'font-size:\s*([\d.]+)px').firstMatch(s);
    if (m == null) return null;
    return double.tryParse(m.group(1)!);
  }
}

/// 普通链接的点击识别器。
///
/// [TapGestureRecognizer] 的事件入口是构造参数里的 `onTap` 回调，
/// 不是可覆写的方法 —— 继承覆写 `onTap()` 不会生效，链接会点了没反应。
class _TapLinkRecognizer extends TapGestureRecognizer {
  _TapLinkRecognizer({
    required String href,
    required VoidCallback onLink,
    VoidCallback? onNeedLogin,
  }) {
    onTap = () {
      // 没有 href 的锚点（如 [登录后可见] 扩展）走登录引导。
      if (href.isEmpty) {
        onNeedLogin?.call();
        return;
      }
      onLink();
    };
  }
}

/// 正文的「可选中 + 选中后引用」外壳。
///
/// flutter_html 3.0 删掉了 2.x 的 `selectable` / `selectionControls`，
/// 正文由 `Text.rich` 渲染，不再自带文本选择。这里用 [SelectionArea]
/// 把子树统一接管为可选中，并借 `onSelectionChanged` 记住当前选中文字，
/// 再在右键菜单里出一个「引用」入口——等价于旧版
/// [QuoteSelectionControls] 的效果。
class _QuoteSelectionArea extends StatefulWidget {
  const _QuoteSelectionArea({required this.onQuote, required this.child});

  final void Function(String selected)? onQuote;
  final Widget child;

  @override
  State<_QuoteSelectionArea> createState() => _QuoteSelectionAreaState();
}

class _QuoteSelectionAreaState extends State<_QuoteSelectionArea> {
  String _selected = '';

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      onSelectionChanged: (content) {
        _selected = content?.plainText.trim() ?? '';
      },
      contextMenuBuilder: widget.onQuote == null
          ? null
          : (ctx, state) {
              final items = <ContextMenuButtonItem>[
                if (_selected.isNotEmpty)
                  ContextMenuButtonItem(
                    label: '引用',
                    onPressed: () {
                      ContextMenuController.removeAny();
                      widget.onQuote!(_selected);
                    },
                  ),
                ContextMenuButtonItem(
                  label: '复制',
                  onPressed: () {
                    ContextMenuController.removeAny();
                    if (_selected.isNotEmpty) {
                      Clipboard.setData(ClipboardData(text: _selected));
                    }
                  },
                ),
              ];
              return AdaptiveTextSelectionToolbar.buttonItems(
                anchors: state.contextMenuAnchors,
                buttonItems: items,
              );
            },
      child: widget.child,
    );
  }
}


/// 一次解析过程中用到的运行时环境（主题色、回调、图片表）。
class _RenderCtx {
  _RenderCtx({
    required this.scheme,
    required this.isDark,
    required this.buildCtx,
    required this.imageUrls,
    required this.baseFontSize,
    required this.onImageTap,
    required this.onUserLink,
    required this.onFloorLink,
    required this.onTagTap,
    required this.onNeedLogin,
    required this.widget,
  });

  final ColorScheme scheme;
  final bool isDark;
  final BuildContext buildCtx;
  final List<String> imageUrls;
  final double baseFontSize;
  final void Function(List<String> urls, int index)? onImageTap;
  final void Function(String username)? onUserLink;
  final void Function(String discussionId, int postNumber)? onFloorLink;
  final void Function(String slug, String label, String colorHex)? onTagTap;
  final void Function()? onNeedLogin;
  final HtmlContent widget;
}

/// 帖子内的图片：占满整行显示，点击触发回调（应用内预览）。
/// 连续多图的横向滑动组。
///
/// 正文里「一段一张图、连贴六七张」时，竖排会把帖子拉成一条很长的画廊。
/// 这里改成一行横向滑动：固定高度、按原始比例缩放，右下角标页码；
/// 点一下进大图浏览，长按保存当前这张。
/// 横滑相册在某一页要占的高度。
///
/// 只按「已经停稳的那一页」取高度时，从竖图滑向横图的过程中，横图会被塞进
/// 竖图的高度里 contain，上下各拖一条底色——看着就是「图片下方一块空白」。
/// 这里按滑动进度在相邻两页之间插值，高度跟着手指走，图始终贴边。
@visibleForTesting
double carouselPageHeight(double page, List<double> heights) {
  if (heights.isEmpty) return 0;
  final last = heights.length - 1;
  final p = page.clamp(0.0, last.toDouble());
  final i = p.floor().clamp(0, last);
  final j = (i + 1).clamp(0, last);
  final t = p - i;
  final a = heights[i];
  if (t <= 0 || i == j) return a;
  return a + (heights[j] - a) * t;
}

/// 两组图片是不是同一批（地址与顺序都一样）。
///
/// 父级重建时会重新生成 List 对象，引用不同但内容相同；这种情况不能当成
/// 「换了图」，否则已经量好的比例会被反复清空。
@visibleForTesting
/// 图片 URL → 宽高比（w / h），保留给需要按原比例打开大图的场景。
///
/// 注意：**布局高度绝不读这个缓存**。日志实测：ListView 会回收图片块，
/// State 反复重建；比例是异步解码出来的，何时写入、重建时缓存里有没有都不
/// 确定。同一张竖图占位在 258（4:3 兜底）与 504（真实比例）之间反复跳，
/// 每跳一次整条回复就被推走。高度改由 [galleryContentHeight] 这个纯函数决定，
/// 与缓存、解码时机彻底解耦。
final Map<String, double> _imageRatioCache = <String, double>{};

/// 测试用：直接写入已知比例，免得依赖真实网络图片。
@visibleForTesting
void debugSeedImageRatio(String url, double ratio) {
  _imageRatioCache[url] = ratio;
}

/// 测试用：清空比例缓存，避免用例之间互相影响。
@visibleForTesting
void debugResetImageRatios() => _imageRatioCache.clear();

/// 图库/单图占的内容高度（不含上下各 6px padding）。
///
/// 这是整条链路唯一的高度来源：懒挂载占位、carousel 实际高度都调它。
/// 只依赖正文宽度，不读图片比例、不读缓存——所以占位与挂载后、翻页前后、
/// 列表回收重建后的高度**恒等**，楼层绝不会因图片解码而被推走。
///
/// 取 1.4 倍宽并夹到 [240, 460]：论坛图片以手机竖屏截图为主，这个高度
/// 能容纳绝大多数竖图；比例不同的图用 BoxFit.contain 放进去，上下/左右
/// 留一点底色，换来楼层高度绝对稳定。
/// 图库/单图占的内容高度（不含上下各 6px padding）。
///
/// [ratio] 是当前这张图的宽高比（w / h）。给定时按真实比例算高度，图片
/// 完整显示、不留底色；为 null（还没解码出来）时退回 4:3 的保守估计。
///
/// 上下限仍然保留：极端长图（如整页截图）不限高会占满几屏，把后面的
/// 楼层顶到看不见的地方；限定 240~720 后超出部分在块内裁剪。
@visibleForTesting
double galleryContentHeight(double width, {double? ratio}) {
  if (ratio != null && ratio > 0) {
    return (width / ratio).clamp(240.0, 720.0);
  }
  return (width * 1.4).clamp(240.0, 460.0);
}

/// 图片块占位高度 = 内容高度 + 上下 padding，与 carousel 一样。
///
/// 若该图的比例已在缓存里（同一张图别处已经解码过），占位就按真实比例来，
/// 挂载时高度不会变；否则用兜底比例，等解码回来再长一次。
double _estimateImageHeight(double width, {String? url}) {
  final ratio = url == null ? null : _imageRatioCache[url];
  return galleryContentHeight(width, ratio: ratio) + 12;
}

bool sameImageUrls(List<PostImage> a, List<PostImage> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].url != b[i].url) return false;
  }
  return true;
}

class _ImageCarousel extends StatefulWidget {
  const _ImageCarousel({
    Key? key,
    required this.images,
    required this.width,
    required this.onTap,
  }) : super(key: key);

  final List<PostImage> images;
  final double width;
  final void Function(int index) onTap;

  @override
  State<_ImageCarousel> createState() => _ImageCarouselState();
}

class _ImageCarouselState extends State<_ImageCarousel> {
  final PageController _controller = PageController();
  int _index = 0;

  /// 正在预热解码的地址，避免同一张图重复挂监听。
  ///
  /// 图库高度是 [galleryContentHeight] 的纯函数，解码只用于让图片尽快显示，
  /// 不再触发任何 setState——比例变化绝不会改变容器高度。
  final Set<String> _learning = <String>{};

  /// 解码宽度：正文宽度的两倍已足够清晰，不必把 4000px 的原图整张解进内存。
  int get _decodeWidth => (widget.width * 2).round().clamp(480, 1600);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _warmUp(_index);
    });
  }

  @override
  void didUpdateWidget(covariant _ImageCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 高度已与图片比例解耦，这里只需在地址真的变了时重置预热状态。
    if (!sameImageUrls(oldWidget.images, widget.images)) {
      _learning.clear();
      _warmUp(_index);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 只预热「当前这张 + 后 2 张」。
  ///
  /// 以前一进帖子就把整组全部下载解码（958 那篇一组 12 张），带宽被后面
  /// 的图抢光，正在看的那张反而最后才出来，还白占几十兆内存。
  void _warmUp(int index) {
    final n = widget.images.length;
    for (var i = index; i < index + 3 && i < n; i++) {
      _probe(i);
    }
  }

  void _probe(int index) {
    final url = widget.images[index].url;
    if (url.isEmpty || _learning.contains(url)) return;
    _learning.add(url);
    // maxWidth 与下面的 CachedNetworkImage 保持一致，才能共用同一份缓存。
    final stream = CachedNetworkImageProvider(
      url,
      maxWidth: _decodeWidth,
      cacheManager: AppImageCache.manager,
    ).resolve(const ImageConfiguration());
    var done = false;
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        if (done) return;
        done = true;
        stream.removeListener(listener);
        if (!mounted) return;
        final w = info.image.width.toDouble();
        final h = info.image.height.toDouble();
        if (w <= 0 || h <= 0) return;
        _imageRatioCache[url] = w / h;
        // 比例刚拿到，当前页高度要跟着变。只更新缓存不重建的话，
        // 图会一直保持兜底比例，竖图仍被裁。
        if (mounted && widget.images[_index].url == url) {
          setState(() {});
        }
      },
      onError: (_, __) {
        if (done) return;
        done = true;
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
  }

  /// 图库容器高度：按**当前这张图**的真实比例算。
  ///
  /// 以前这里恒等于 [galleryContentHeight] 的固定值，横图竖图都塞进同一个
  /// 框里 contain，竖图上下留一大片底色，长图又显示不全。现在用解码出的
  /// 比例换高度，图能按原比例铺满宽度。
  ///
  /// 比例未知时（还没解码完）退回保守估计，解码回来后由 [_probe] 触发
  /// 一次 setState 更新。为避免这次更新把楼层推得突兀，用 [_height] 的
  /// 那条动画过渡（见 build 里的 AnimatedContainer）。
  double get _contentHeight {
    if (widget.images.isEmpty) return 0;
    final ratio = _imageRatioCache[widget.images[_index].url];
    return galleryContentHeight(widget.width, ratio: ratio);
  }

  void _go(int delta) {
    final next = (_index + delta).clamp(0, widget.images.length - 1);
    if (next == _index) return;
    _controller.animateToPage(
      next,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final multi = widget.images.length > 1;
    // Flutter 3.0 的 PageView 在宽度为 0 的预布局/离屏布局阶段会触发
    // _cachedPage! 空指针崩溃；没有有效尺寸时不要创建 PageView。
    if (widget.images.isEmpty || _contentHeight <= 0) {
      return const SizedBox.shrink();
    }
    return LayoutBuilder(builder: (context, constraints) {
      if (!constraints.hasBoundedWidth || constraints.maxWidth <= 0) {
        return const SizedBox.shrink();
      }
      return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 6),
      // 高度跟着当前这张图的比例走。不做隐式动画：一次高度变化被拉成
      // 160ms 的连续重排，滑动手势在这期间会被反复抵消，观感就是「闪」。
      child: SizedBox(
        height: _contentHeight,
        child: Stack(
          children: [
            PageView.builder(
              controller: _controller,
              itemCount: widget.images.length,
              // Flutter 3.0 在零宽视口重新附着时可能走进 _cachedPage! 的
              // 空指针分支；隐式滚动可避开该框架缺陷。
              allowImplicitScrolling: true,
              // 直接在图片上左右滑就能翻页，不用先点开大图；滑到头不弹回。
              physics: const PageScrollPhysics(),
              onPageChanged: (i) {
                setState(() => _index = i);
                _warmUp(i);
              },
              itemBuilder: (context, i) {
                final url = widget.images[i].url;
                return GestureDetector(
                  onTap: () => widget.onTap(i),
                  onLongPress: () => _save(context, url),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      color: scheme.onSurface.withOpacity(0.05),
                      child: CachedNetworkImage(
                        imageUrl: url,
                        cacheManager: AppImageCache.manager,
                        // 和 _probe 里的 maxWidth 保持一致，磁盘缓存键才会
                        // 相同——否则预热过的那张会被再下载一遍。
                        maxWidthDiskCache: _decodeWidth,
                        memCacheWidth: _decodeWidth,
                        width: double.infinity,
                        fit: BoxFit.contain,
                        // 高度固定，图片只管 contain 显示；这里不再做比例回填。
                        imageBuilder: (context, provider) => Image(
                          image: provider,
                          width: double.infinity,
                          fit: BoxFit.contain,
                        ),
                        placeholder: (_, __) => const Center(
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                        errorWidget: (_, __, ___) => Center(
                          child: Icon(
                            Icons.broken_image_outlined,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            // 左右按钮：不用先点开大图，也不用试着手势能不能滑。
            if (multi)
              Positioned(
                left: 8,
                top: 0,
                bottom: 0,
                child: Center(
                  child: _navButton(
                    icon: Icons.chevron_left,
                    enabled: _index > 0,
                    onTap: () => _go(-1),
                  ),
                ),
              ),
            if (multi)
              Positioned(
                right: 8,
                top: 0,
                bottom: 0,
                child: Center(
                  child: _navButton(
                    icon: Icons.chevron_right,
                    enabled: _index < widget.images.length - 1,
                    onTap: () => _go(1),
                  ),
                ),
              ),
            // 页码：比小圆点更省地方，也直接告诉用户一共几张。
            Positioned(
              right: 10,
              bottom: 9,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.55),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${_index + 1} / ${widget.images.length}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      );
    });
  }

  Widget _navButton({
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.black.withOpacity(enabled ? 0.44 : 0.16),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(
            icon,
            size: 20,
            color: Colors.white.withOpacity(enabled ? 0.95 : 0.35),
          ),
        ),
      ),
    );
  }

  Future<void> _save(BuildContext context, String url) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(
        content: Text('正在保存图片…'),
        duration: Duration(seconds: 1),
      ),
    );
    final ok = await ImageSaver.saveFromUrl(url);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(ok ? '已保存到相册' : '保存失败，请检查存储权限')),
    );
  }
}

/// 警告框卡片：标题一行、消息一行。
///
/// 网页版就是「左边一道色条 + 标题 + 消息」，而 flutter_html 会把
/// `<span>标题: </span>消息` 排成同一行，读起来像一句话。这里按作者给的
/// 颜色画一张小卡片，标题加粗独占一行。
class _AlertCard extends StatelessWidget {
  const _AlertCard({Key? key, required this.info, required this.width})
      : super(key: key);

  final AlertInfo info;
  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;

    final accent = info.border ?? info.color ?? _kindColor(info.kind, scheme);
    // `background-color:white` 是论坛警告框的默认底，跟着主题走才不会在深色
    // 模式下闪一块白板；作者明确写黑底（`[ACUSTOM]` 的示例）就照用。
    var bg = info.background;
    if (bg == null || bg == Colors.white) {
      bg = Color.alphaBlend(
        accent.withOpacity(dark ? 0.16 : 0.07),
        scheme.surface,
      );
    }
    final onBg = bg.computeLuminance() < 0.5 ? Colors.white : scheme.onSurface;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        width: width,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
        ),
        padding: const EdgeInsets.fromLTRB(11, 9, 12, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(_kindIcon(info.kind), size: 15, color: accent),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (info.title.isNotEmpty)
                    Text(
                      info.title,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                  if (info.title.isNotEmpty && info.message.isNotEmpty)
                    const SizedBox(height: 3),
                  if (info.message.isNotEmpty)
                    Text(
                      info.message,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        color: onBg,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 类型色：深色主题下提亮，否则深绿 / 深红在暗底上看不清。
  Color _kindColor(String kind, ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    Color base;
    switch (kind) {
      case 'success':
        base = const Color(0xFF2E7D32);
        break;
      case 'notice':
        base = const Color(0xFF00796B);
        break;
      case 'warning':
        base = const Color(0xFFEF6C00);
        break;
      case 'error':
        base = const Color(0xFFC62828);
        break;
      default:
        base = scheme.primary;
    }
    return dark ? Color.lerp(base, Colors.white, 0.45)! : base;
  }

  IconData _kindIcon(String kind) {
    switch (kind) {
      case 'success':
        return Icons.check_circle_outline;
      case 'notice':
        return Icons.info_outline;
      case 'warning':
        return Icons.warning_amber_rounded;
      case 'error':
        return Icons.error_outline;
      default:
        return Icons.campaign_outlined;
    }
  }
}

/// 折叠块（`[details]` / `<details>`）：默认收起，点标题展开 / 收起。
///
/// 内容可能含图片、楼层引用、链接等，直接交给 [HtmlContent] 递归渲染，
/// 与正文走同一套处理链路。
/// 代码块：等宽字体、可横向滚动，右上角一个「复制」按钮。
///
/// 用独立的卡片而不是 `<pre>` 样式：这样复制按钮才有地方放，长代码也
/// 不会撑破楼层宽度（横向滚动即可）。
class _CodeBlock extends StatefulWidget {
  const _CodeBlock({Key? key, required this.info, required this.width})
      : super(key: key);

  /// 楼层正文的可用宽度。代码块必须钉死在这个宽度里，否则长行会把
  /// 整个楼层撑宽（页面横向溢出），横向滚动也失去意义。
  final double width;

  final CodeInfo info;

  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  bool _copied = false;

  /// 代码块内部的纵向滚动。内容不超过限高时它没有可滚动范围，
  /// 此时纵向拖动应当由外层页面接管，靠 [_forwardToPage] 转发。
  final ScrollController _inner = ScrollController();

  @override
  void dispose() {
    _inner.dispose();
    super.dispose();
  }

  /// 内层滚到头之后，把剩下的位移交给外层页面。
  ///
  /// 内层一旦在竖直方向装上了滚动视图，手势竞技场就归它，外层拿不到；
  /// 而代码块顶部恰好卡在屏幕中间时，用户往上滑却不动页面，很别扭。
  /// 这里在内层已到两端时手动把增量喂给祖先滚动视图。
  void _forwardToPage(PointerMoveEvent e) {
    if (!_inner.hasClients) return;
    final inner = _inner.position;
    final outer = Scrollable.maybeOf(context)?.position;
    if (outer == null || !outer.hasContentDimensions) return;
    final dy = e.delta.dy;
    // 手指下滑 = 内容下移 = 偏移减小；内层已在顶端才需要转发。
    if (dy > 0 && inner.pixels <= inner.minScrollExtent + 0.5) {
      outer.jumpTo(
        (outer.pixels - dy).clamp(outer.minScrollExtent, outer.maxScrollExtent),
      );
    } else if (dy < 0 && inner.pixels >= inner.maxScrollExtent - 0.5) {
      outer.jumpTo(
        (outer.pixels - dy).clamp(outer.minScrollExtent, outer.maxScrollExtent),
      );
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.info.text));
    if (!mounted) return;
    setState(() => _copied = true);
    // 1.2 秒后复原，避免一直显示「已复制」。
    Future<void>.delayed(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // 宽度钉死：`SingleChildScrollView` 的横轴是 unbounded，
    // 里面再长也不会溢出，但外层 Container 会被内容撑到那条长行的宽度，
    // 于是整段正文横向溢出、右边被切掉。显式给一个宽度上限就守住了。
    return Container(
      width: widget.width,
      // 底部留一点内边距，顶部由标题行自己撑，不再额外加，否则标题会下沉。
      padding: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF1C1F1C)
            : scheme.onSurface.withOpacity(0.86),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 头：语言标记 + 复制按钮。
          // 标题与复制按钮共用一条紧凑的行高：先前上下各留了一段内边距，
          // 加上按钮自身的 4px，视觉上两者都比分割线低一截。
          Padding(
            // 右侧只留 2：按钮自己的水平内边距是 6，加起来约 8，和左边
            // 的 10 基本对称。之前给到 8，右边就空出一截，看着按钮偏左。
            padding: const EdgeInsets.fromLTRB(10, 0, 2, 0),
            child: SizedBox(
              height: 30,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (widget.info.language.isNotEmpty)
                    Flexible(
                      child: Text(
                        widget.info.language,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.1,
                          color: Colors.white.withOpacity(0.55),
                        ),
                      ),
                    ),
                  const Spacer(),
                  // 外面包一层透明点击区，按钮本体去掉内边距后仍好按。
                  InkWell(
                    onTap: _copy,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 5,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _copied ? Icons.check_rounded : Icons.copy_rounded,
                            size: 14,
                            color: Colors.white.withOpacity(0.7),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _copied ? '已复制' : '复制',
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.1,
                              color: Colors.white.withOpacity(0.7),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // 标题行与代码之间的分割线：两侧不留边，一条通到底更利落。
          Divider(
            height: 1,
            thickness: 1,
            color: Colors.white.withOpacity(0.08),
          ),
          // 超长代码块限高：不限的话一段几百行的脚本会把整楼撑到十几屏，
          // 中间没法读、滚动也难定位。上限取视口高度的六成。
          //
          // 纵向滚动里再套横向滚动：外层限高管换行后的总高，内层横向滑动
          // 管长行不换行，两层各管一轴，互不干扰。
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.42,
            ),
            // 竖向手势同时喂给内层与外层：内层到顶/到底后由 _forwardToPage
            // 把余下的位移转给页面，这样代码块卡在屏幕中间时也能继续翻页。
            child: Listener(
              onPointerMove: _forwardToPage,
              child: SingleChildScrollView(
                controller: _inner,
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Text(
                    widget.info.text,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 13,
                      height: 1.5,
                      color: isDark
                          ? const Color(0xFFE6E9E6)
                          : scheme.surface,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailsBlock extends StatefulWidget {
  const _DetailsBlock({
    Key? key,
    required this.info,
    required this.width,
    required this.onImageTap,
    required this.onFloorLink,
    required this.onUserLink,
    required this.onTagTap,
    required this.baseFontSize,
  }) : super(key: key);

  final DetailsInfo info;
  final double width;
  final void Function(List<String> urls, int index)? onImageTap;
  final void Function(String discussionId, int postNumber)? onFloorLink;
  final void Function(String username)? onUserLink;
  final void Function(String slug, String name, String color)? onTagTap;
  final double baseFontSize;

  @override
  State<_DetailsBlock> createState() => _DetailsBlockState();
}

class _DetailsBlockState extends State<_DetailsBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        width: widget.width,
        decoration: BoxDecoration(
          color: scheme.primary.withOpacity(0.06),
          borderRadius: BorderRadius.circular(8),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  children: [
                    Icon(
                      _expanded ? Icons.expand_more : Icons.chevron_right,
                      size: 20,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        widget.info.title,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_expanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: HtmlContent(
                  html: widget.info.html,
                  onImageTap: widget.onImageTap,
                  onFloorLink: widget.onFloorLink,
                  onUserLink: widget.onUserLink,
                  onTagTap: widget.onTagTap,
                  baseFontSize: widget.baseFontSize,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 视口外的图片块先只占个高度，滚到附近才真正创建。
///
/// 正文里十几张大图如果一进帖子就同时开下载，带宽全被下面的图占去，
/// 第一张反而迟迟不出来。这里挂一个滚动监听做闸门：进入「视口 + 一屏」
/// 才构建真正的图片控件。
class _LazyMount extends StatefulWidget {
  const _LazyMount({
    Key? key,
    required this.estimatedHeight,
    required this.child,
  }) : super(key: key);

  /// 挂载前占的高度，尽量接近真实高度，避免滚动条大幅跳动。
  final double estimatedHeight;
  final Widget child;

  @override
  State<_LazyMount> createState() => _LazyMountState();
}

class _LazyMountState extends State<_LazyMount> {
  bool _visible = false;
  bool _scheduled = false;
  ScrollPosition? _position;

  @override
  void initState() {
    super.initState();
    // 首帧布局完成后先判断一次：本来就在首屏的图要立刻加载。
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Flutter 3.0 还没有 Scrollable.maybeOf，从祖先里找 ScrollableState。
    final pos = context.findAncestorStateOfType<ScrollableState>()?.position;
    if (pos != _position) {
      _position?.removeListener(_onScroll);
      _position = pos;
      _position?.addListener(_onScroll);
    }
  }

  @override
  void dispose() {
    _position?.removeListener(_onScroll);
    super.dispose();
  }

  /// 滚动过程中位置每秒变几十次，统一挪到帧末再判断：那时布局已经更新，
  /// 拿到的才是新坐标（滚动通知里读到的还是上一帧的位置）。
  void _onScroll() {
    if (_visible || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      _check();
    });
  }

  void _check() {
    if (_visible || !mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    final viewport = MediaQuery.of(context).size.height;
    // 提前一屏加载；已经滚到视口上方两屏外的块不再挂载。
    // 之前只判断 `top < viewport * 1.6`，所有历史图片（top 是大负数）
    // 都会被误判为「快到了」，长帖几十张图同时解码，高度暴增、滚动卡死。
    if (bottom > -viewport * 2 && top < viewport * 1.6) {
      setState(() => _visible = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_visible) return widget.child;
    return SizedBox(height: widget.estimatedHeight);
  }
}

class _HtmlImage extends StatefulWidget {
  const _HtmlImage({
    Key? key,
    required this.url,
    required this.onTap,
    this.inline = false,
  }) : super(key: key);

  final String url;
  final VoidCallback onTap;

  /// 行内小图（句子中间夹的图标 / 小按钮截图）：按原图尺寸显示，最大不
  /// 超过正文宽度；独立成段的大图才撑满宽度。对齐网页端 `max-width:100%`。
  final bool inline;

  @override
  State<_HtmlImage> createState() => _HtmlImageState();
}

class _HtmlImageState extends State<_HtmlImage> {
  /// 图片宽高比（w / h），非行内模式撑满高度用。
  double? _ratio;

  /// 解码后的像素宽高，行内模式按原图尺寸显示用。
  double? _decodedW;
  double? _decodedH;
  bool _probing = false;

  @override
  void initState() {
    super.initState();
    // 行内模式需要像素宽高（而不只是比例），缓存里没有，必须重新解码。
    if (!widget.inline) {
      final cached = _imageRatioCache[widget.url];
      if (cached != null) _ratio = cached;
    }
  }

  /// 触发一次解码：拿到宽高比（非行内）或像素宽高（行内）。
  ///
  /// 用与显示一致的 maxWidth 解码，磁盘缓存键相同，不会重复下载。
  void _ensureSize(double w) {
    if (_probing) return;
    if (widget.inline ? _decodedW != null : _ratio != null) return;
    _probing = true;
    final decodeWidth = (w * 2).round().clamp(480, 1600);
    final stream = CachedNetworkImageProvider(
      widget.url,
      maxWidth: decodeWidth,
      cacheManager: AppImageCache.manager,
    ).resolve(const ImageConfiguration());
    var done = false;
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        if (done) return;
        done = true;
        stream.removeListener(listener);
        final iw = info.image.width.toDouble();
        final ih = info.image.height.toDouble();
        if (iw <= 0 || ih <= 0) return;
        final r = iw / ih;
        _imageRatioCache[widget.url] = r;
        if (mounted) {
          setState(() {
            _ratio = r;
            _decodedW = iw;
            _decodedH = ih;
          });
        }
      },
      onError: (_, __) {
        if (done) return;
        done = true;
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.inline ? 2 : 6),
      child: GestureDetector(
        onTap: widget.onTap,
        onLongPress: () => _saveImage(context),
        behavior: HitTestBehavior.opaque,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(widget.inline ? 4 : 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth.isFinite && constraints.maxWidth > 0
                  ? constraints.maxWidth
                  : MediaQuery.of(context).size.width;
              _ensureSize(w);
              final cacheW = (w * 2).round().clamp(480, 1600);

              if (widget.inline) {
                // 行内小图：按解码像素尺寸显示，超宽才缩到正文宽度。
                // 小图不再被放大成全宽大图（网页端小按钮截图就这样）。
                final double dispW;
                final double dispH;
                if (_decodedW != null && _decodedH != null) {
                  dispW = _decodedW!.clamp(1.0, w);
                  dispH = dispW * _decodedH! / _decodedW!;
                } else {
                  dispW = 80.0;
                  dispH = 60.0;
                }
                return Align(
                  alignment: Alignment.centerLeft,
                  child: SizedBox(
                    width: dispW,
                    height: dispH,
                    child: _image(scheme, cacheW),
                  ),
                );
              }

              // 独立大图：高度按真实比例撑开，横图不上下留白、竖图自然撑满。
              final double h;
              if (_ratio == null) {
                h = galleryContentHeight(w);
              } else {
                final r = _ratio!.clamp(0.4, 2.5);
                h = (w / r).clamp(60.0, 1200.0);
              }
              return ConstrainedBox(
                constraints: BoxConstraints(maxWidth: w),
                child: SizedBox(
                  width: w,
                  height: h,
                  child: _image(scheme, cacheW),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _image(ColorScheme scheme, int cacheW) {
    return CachedNetworkImage(
      imageUrl: widget.url,
      cacheManager: AppImageCache.manager,
      maxWidthDiskCache: cacheW,
      memCacheWidth: cacheW,
      fit: BoxFit.contain,
      alignment: Alignment.center,
      placeholder: (_, __) => Container(
        color: scheme.onSurface.withOpacity(0.06),
        alignment: Alignment.center,
        child: const SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
      errorWidget: (_, __, ___) => Container(
        color: scheme.onSurface.withOpacity(0.06),
        alignment: Alignment.center,
        child: Icon(Icons.broken_image_outlined, color: scheme.onSurfaceVariant),
      ),
    );
  }

  /// 长按图片保存到相册。
  Future<void> _saveImage(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(
        content: Text('正在保存图片…'),
        duration: Duration(seconds: 1),
      ),
    );
    final ok = await ImageSaver.saveFromUrl(widget.url);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(ok ? '已保存到相册' : '保存失败，请检查存储权限')),
    );
  }
}

/// 帖内媒体播放器（B站 / 网易云等）。
///
/// 网页版论坛里这些嵌入就是 `<iframe>`，可以直接播放；Flutter 侧加载同一个
/// 播放页即可还原。但 WebView 很重、正文里可能同屏出现多个，所以默认只画
/// 品牌封面，**点击后才创建 WebView**，避免列表滚动掉帧。
class _InlineEmbedPlayer extends StatefulWidget {
  const _InlineEmbedPlayer({
    Key? key,
    required this.src,
    required this.landingUrl,
    required this.platform,
    required this.width,
    required this.height,
  }) : super(key: key);

  final String src;
  final String landingUrl;
  final String platform;
  final double width;
  final double height;

  @override
  State<_InlineEmbedPlayer> createState() => _InlineEmbedPlayerState();
}

/// 允许媒体自动播放。
///
/// B站 / 网易云的播放按钮是 JS 调 play()。默认策略下 WebView 会判定
/// 「非用户手势」而拒绝播放，所以要把这条限制关掉。
/// 4.x 里这个能力只在 Android 的平台控制器上，通用接口没有，
/// 因此必须做类型判断；其它平台直接跳过（iOS 侧行为本就不同）。
Future<void> _allowAutoPlay(WebViewController controller) async {
  // 显式转换：controller 是平台接口的包壳，`is` 判断不会把静态类型
  // 提升到平台实现，必须自己 cast 才能调到平台专有方法。
  final android = controller.platform;
  if (android is wva.AndroidWebViewController) {
    try {
      await android.setMediaPlaybackRequiresUserGesture(false);
    } catch (_) {
      // 平台实现不支持时忽略，播放器会退回需要点两次的默认行为。
    }
  }
}

/// 桌面 UA：给没有 viewport meta 的页面（网易云）用，避免移动端按 980 宽缩放。
const String _desktopUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

class _InlineEmbedPlayerState extends State<_InlineEmbedPlayer> {
  WebViewController? _controller;

  bool get _isBili => widget.platform == 'bilibili';
  bool get _isMusic => widget.platform == 'netease';

  /// webview_flutter 4.x：配置全在 controller 上，控件只负责显示。
  WebViewController? _webCtrl;

  WebViewController _ensureController(BuildContext context, bool dark) {
    final existing = _webCtrl;
    if (existing != null) return existing;

    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            if (!mounted) return;
            WebViewTheme.paintDarkPage(
              _webCtrl,
              dark: WebViewTheme.isDark(context),
              extraCss: _isMusic ? WebViewTheme.neteasePlayerCss : '',
            );
          },
        ),
      );

    if (_isMusic) {
      controller.setUserAgent(_desktopUserAgent);
      // 网易云要带 Referer，只能走 loadRequest。
      controller.loadRequest(
        Uri.parse(widget.src),
        headers: const {'Referer': 'https://music.163.com/'},
      );
    } else {
      controller.loadRequest(Uri.parse(widget.src));
    }

    WebViewTuning.allowMixedContent(
      backgroundColor: dark ? WebViewTheme.darkBackground : Colors.white,
    );
    _webCtrl = controller;
    return controller;
  }

  Color get _brand {
    if (_isBili) return const Color(0xFFFB7299);
    if (_isMusic) return const Color(0xFFE60026);
    return Theme.of(context).colorScheme.primary;
  }

  String get _label {
    if (_isBili) return '哔哩哔哩';
    if (_isMusic) return '网易云音乐';
    return '嵌入媒体';
  }

  IconData get _icon {
    if (_isBili) return Icons.play_circle_fill_rounded;
    if (_isMusic) return Icons.music_note_rounded;
    return Icons.ondemand_video_rounded;
  }

  /// 只允许播放器自身域名在 WebView 内跳转，其余（点 B 站 logo 去首页、
  /// 点视频进详情页）交给浏览器，避免用户在播放器里迷路。
  NavigationDecision _onNavigation(NavigationRequest request) {
    final uri = Uri.tryParse(request.url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return NavigationDecision.navigate;
    }
    final srcHost = Uri.tryParse(widget.src)?.host ?? '';
    final host = uri.host;
    final sameHost =
        srcHost.isNotEmpty && (host == srcHost || host.endsWith('.$srcHost'));
    final known = host.endsWith('bilibili.com') ||
        host.endsWith('163.com') ||
        host.endsWith('126.net');
    if (sameHost || known) return NavigationDecision.navigate;
    launchUrl(uri, mode: LaunchMode.externalApplication);
    return NavigationDecision.prevent;
  }

  /// webview_flutter 4.x 的写法：控件改成 WebViewWidget(controller:)，
  /// 所有配置（JS、UA、媒体播放策略）都挪到 controller 上，
  /// 不再作为 WebView 的构造参数。
  Widget _buildWebView(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      // 第一帧先把 controller 建起来，下一帧就能渲染真实控件。
      _controller = _createController(context);
      return const ColoredBox(color: Color(0x00000000));
    }
    return WebViewWidget(controller: controller);
  }

  WebViewController _createController(BuildContext context) {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: _onNavigation,
          onPageFinished: (_) {
            if (!mounted) return;
            WebViewTheme.paintDarkPage(
              _controller,
              dark: WebViewTheme.isDark(context),
              extraCss: _isMusic ? WebViewTheme.neteasePlayerCss : '',
            );
          },
        ),
      );

    // 网易云 outchain 页面没有 viewport meta：移动 UA 下浏览器按 980 CSS 宽
    // 排版再整体缩放，播放器会被压成「邮票」。桌面 UA 才能按正常宽度排版。
    if (_isMusic) {
      controller.setUserAgent(_desktopUserAgent);
      // 外链播放器会校验来源，loadRequest 才能附加 Referer。
      controller.loadRequest(
        Uri.parse(widget.src),
        headers: const {'Referer': 'https://music.163.com/'},
      );
    } else {
      controller.loadRequest(Uri.parse(widget.src));
    }

    _allowAutoPlay(controller);

    // 底色跟着主题走：深色模式下不再先闪一块白。
    WebViewTheme.applyBackground(context);
    return controller;
  }

  void _openExternal() {
    final uri = Uri.tryParse(widget.landingUrl);
    if (uri == null) return;
    launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  void _openFullscreen() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => _EmbedPlayerPage(
          src: widget.src,
          title: _label,
          platform: widget.platform,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        width: widget.width,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          // 卡片一律不描边，靠底色分层（下同）。
          color: _brand.withOpacity(0.10),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: 30,
              padding: const EdgeInsets.only(left: 10, right: 2),
              color: _brand.withOpacity(0.10),
              child: Row(
                children: [
                  Icon(_icon, size: 14, color: _brand),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: _brand,
                      ),
                    ),
                  ),
                  // 播放前后都给全屏入口：网易云窗口态只有 96 高，想听歌看词
                  // 时还能放大；设备限制窗口态播放时也有第二条路。
                  _toolButton(Icons.fullscreen_rounded, '全屏', _openFullscreen),
                  _toolButton(
                      Icons.open_in_new_rounded, '浏览器打开', _openExternal),
                ],
              ),
            ),
            SizedBox(
              width: widget.width,
              height: widget.height,
              child: _buildWebView(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolButton(IconData icon, String tooltip, VoidCallback onTap) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, size: 15, color: _brand.withOpacity(0.9)),
        ),
      ),
    );
  }
}

/// 播放器全屏页（视频按 16:9 居中；网易云是加宽的播放条）。
class _EmbedPlayerPage extends StatefulWidget {
  const _EmbedPlayerPage({
    Key? key,
    required this.src,
    required this.title,
    this.platform = 'embed',
  }) : super(key: key);

  final String src;
  final String title;
  final String platform;

  @override
  State<_EmbedPlayerPage> createState() => _EmbedPlayerPageState();
}

class _EmbedPlayerPageState extends State<_EmbedPlayerPage> {
  WebViewController? _controller;

  bool get _isMusic => widget.platform == 'netease';

  /// webview_flutter 4.x：配置全在 controller 上，控件只负责显示。
  WebViewController _ensureController(BuildContext context, bool dark) {
    final existing = _controller;
    if (existing != null) return existing;

    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            if (!mounted) return;
            WebViewTheme.paintDarkPage(
              _controller,
              dark: WebViewTheme.isDark(context),
              extraCss: _isMusic ? WebViewTheme.neteasePlayerCss : '',
            );
          },
        ),
      );

    if (_isMusic) {
      controller.setUserAgent(_desktopUserAgent);
      // 网易云要带 Referer，只能走 loadRequest。
      controller.loadRequest(
        Uri.parse(widget.src),
        headers: const {'Referer': 'https://music.163.com/'},
      );
    } else {
      controller.loadRequest(Uri.parse(widget.src));
    }

    WebViewTuning.allowMixedContent(
      backgroundColor: dark ? WebViewTheme.darkBackground : Colors.white,
    );
    _allowAutoPlay(controller);
    _controller = controller;
    return controller;
  }

  @override
  Widget build(BuildContext context) {
    final dark = WebViewTheme.isDark(context);
    final player = WebViewWidget(controller: _ensureController(context, dark));

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(widget.title, style: const TextStyle(fontSize: 15)),
      ),
      body: _isMusic
          // 播放条本体只有 90 高，铺满屏也还是那条，给它一块底居中显示。
          // 深色模式下这块底也跟着变暗，不然全屏页正中会亮一条白。
          ? Align(
              alignment: Alignment.topCenter,
              child: Container(
                height: 120,
                color: dark ? WebViewTheme.darkBackground : Colors.white,
                child: player,
              ),
            )
          : Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: player,
              ),
            ),
    );
  }
}

/// 楼层引用的内联样式：回复图标 + 昵称。
/// 点「引用回复」里的名字时，在上方弹窗展示被引用那条回复的原文。
///
/// 原文不在当前帖子里（`[quote]` 只留了名字和链接），得按 `data-id` 单独
/// 拉一次 `GET /posts/{id}`。
Future<void> _showQuoteDialog(
  BuildContext context, {
  required String name,
  required String postId,
  String fallback = '',
}) {
  final scheme = Theme.of(context).colorScheme;
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withOpacity(0.35),
    builder: (ctx) => _QuoteDialog(
      name: name,
      postId: postId,
      fallback: fallback,
      scheme: scheme,
    ),
  );
}

class _QuoteDialog extends StatefulWidget {
  const _QuoteDialog({
    Key? key,
    required this.name,
    required this.postId,
    required this.fallback,
    required this.scheme,
  }) : super(key: key);

  final String name;
  final String postId;
  final String fallback;
  final ColorScheme scheme;

  @override
  State<_QuoteDialog> createState() => _QuoteDialogState();
}

class _QuoteDialogState extends State<_QuoteDialog> {
  String? _html;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    final post = widget.postId.isEmpty
        ? null
        : await ForumService.instance.getPost(widget.postId);
    if (!mounted) return;
    setState(() {
      _html = post?.contentHtml ?? '';
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final html = _html ?? '';
    return Dialog(
      insetPadding: const EdgeInsets.fromLTRB(20, 60, 20, 140),
      backgroundColor: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: Row(
                children: [
                  Icon(Icons.reply, size: 16, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop(),
                    child: Icon(Icons.close,
                        size: 18, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: scheme.onSurface.withOpacity(0.08),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                child: _buildBody(scheme, html),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme, String html) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 26),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (html.trim().isNotEmpty) {
      // 复用正文渲染，图片、代码块、表情都能正常显示。
      return HtmlContent(html: html);
    }
    if (widget.fallback.trim().isNotEmpty) {
      return Text(
        widget.fallback,
        style: TextStyle(fontSize: 14, height: 1.6, color: scheme.onSurface),
      );
    }
    return Text(
      '这条回复已删除或不可见',
      style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
    );
  }
}

class _PostMentionInline extends StatelessWidget {
  const _PostMentionInline({
    Key? key,
    required this.name,
    required this.color,
    required this.onTap,
  }) : super(key: key);

  final String name;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.reply, size: 16, color: color),
          const SizedBox(width: 4),
          Text(
            name,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w500,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}

/// 正文里的板块标签（`[#板块]` / TagMention）。
///
/// 官网用 CSS 变量 `--color` 上色、FontAwesome `<i>` 做图标，两者 flutter_html
/// 都不认，原样渲染只剩一串灰字链接。这里按官网色重画成「圆形色底图标 +
/// 名称」的胶囊，和 App 内其它板块标识保持同一套语言。

/// 警示框配色（BBCode [AWARNING] / [BWARNING] 系列）。
class _AlertStyle {
  const _AlertStyle(this.color, this.icon);

  final Color color;
  final IconData icon;
}

_AlertStyle? _alertTheme(List<String> classes) {
  if (classes.contains('aaerror') || classes.contains('bberror')) {
    return const _AlertStyle(Color(0xFFE5484D), Icons.error_outline);
  }
  if (classes.contains('aasuccess') || classes.contains('bbsuccess')) {
    return const _AlertStyle(Color(0xFF2E9E6B), Icons.check_circle_outline);
  }
  if (classes.contains('aainfo')) {
    return const _AlertStyle(Color(0xFF3B82F6), Icons.info_outline);
  }
  if (classes.contains('bbwarning') || classes.contains('aacustom')) {
    return const _AlertStyle(Color(0xFFD99A00), Icons.warning_amber_rounded);
  }
  if (classes.contains('aaalert')) {
    return const _AlertStyle(Color(0xFF6B7280), Icons.sticky_note_2_outlined);
  }
  return null;
}

/// 正文警示框：左侧色条 + 淡色底，保留网页版的语义色。
class _AlertBox extends StatelessWidget {
  const _AlertBox({
    Key? key,
    required this.text,
    required this.color,
    required this.icon,
    required this.width,
  }) : super(key: key);

  final String text;
  final Color color;
  final IconData icon;
  final double width;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Container(
        width: width,
        padding: const EdgeInsets.fromLTRB(11, 9, 12, 9),
        decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 正文外链的预览卡：缩略图 + 标题 + 描述 + 域名。
///
/// 论坛网页版由 datlechin-link-preview 在浏览器里抓取渲染，客户端没有 DOM，
/// 只能自己请求同一个接口再画一张卡。抓不到数据时静默隐藏——正文里原本的
/// 链接文字还在，不会留下空壳。
/// GitHub 仓库卡（`fof/github-embed` 扩展的输出）。
///
/// 正文里的仓库链接原本只剩一行名字和一个渲染不出来的 FontAwesome 图标；
/// 这里统一成与网盘卡 / 预览卡同风格的卡片：图标 + owner/repo + 描述 +
/// star / 语言。仓库名来自链接本身，不依赖网络；描述等字段异步补。
class _GithubRepoCard extends StatefulWidget {
  const _GithubRepoCard({
    Key? key,
    required this.info,
    required this.width,
    this.onQuote,
  }) : super(key: key);

  final GithubInfo info;
  final double width;
  final void Function(String text)? onQuote;

  @override
  State<_GithubRepoCard> createState() => _GithubRepoCardState();
}

class _GithubRepoCardState extends State<_GithubRepoCard> {
  late final Future<GithubRepoInfo?> _future =
      GithubRepoService.fetch(widget.info.owner, widget.info.repo);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: _open,
          // 长按不再直接跳浏览器：误触代价太大，而且想复制或引用这条链接
          // 时没地方下手。改成弹菜单。
          onLongPress: () => _showLinkMenu(
            context,
            widget.info.url,
            label: '${widget.info.owner}/${widget.info.repo}',
            onQuote: widget.onQuote,
          ),
          child: Container(
            width: widget.width,
            padding: const EdgeInsets.fromLTRB(11, 10, 8, 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withOpacity(0.55),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Row(
              children: [
                _logo(scheme),
                const SizedBox(width: 10),
                Expanded(child: _body(scheme)),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _logo(ColorScheme scheme) {
    return Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.onSurface.withOpacity(0.06),
        borderRadius: BorderRadius.circular(9),
      ),
      // 单色 PNG 用 srcIn 染色，深浅色模式下都能看清。
      child: Image.asset(
        'assets/github_mark.png',
        width: 20,
        height: 20,
        color: scheme.onSurface,
        colorBlendMode: BlendMode.srcIn,
      ),
    );
  }

  Widget _body(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.info.fullName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13.5,
            height: 1.25,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        FutureBuilder<GithubRepoInfo?>(
          future: _future,
          builder: (context, snapshot) {
            final data = snapshot.data;
            final desc = data?.description ?? '';
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (desc.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    desc,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.35,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                _meta(scheme, data),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _meta(ColorScheme scheme, GithubRepoInfo? data) {
    final labelStyle = TextStyle(
      fontSize: 10.5,
      fontWeight: FontWeight.w600,
      color: scheme.onSurfaceVariant,
    );
    return Row(
      children: [
        Text('GitHub 仓库', style: labelStyle),
        if (data != null && data.stars > 0) ...[
          const SizedBox(width: 8),
          const Icon(Icons.star_rounded, size: 12, color: Color(0xFFE0A63A)),
          const SizedBox(width: 2),
          Text(_stars(data.stars), style: labelStyle),
        ],
        if (data != null && data.language.isNotEmpty) ...[
          const SizedBox(width: 8),
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: scheme.primary,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              data.language,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: labelStyle,
            ),
          ),
        ],
      ],
    );
  }

  String _stars(int value) {
    if (value < 1000) return '$value';
    final k = value / 1000;
    return k >= 10 ? '${k.round()}k' : '${k.toStringAsFixed(1)}k';
  }

  void _open() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _LinkBrowserPage(
          url: widget.info.url,
          title: widget.info.fullName,
        ),
      ),
    );
  }
}

/// 链接祖先链上的列表项数量，用于给列表内卡片预留缩进宽度。
int _listDepth(dom.Element? element) {
  var depth = 0;
  dom.Element? node = element;
  while (node != null) {
    final name = node.localName?.toLowerCase();
    if (name == 'li') depth++;
    node = node.parent;
  }
  return depth;
}

/// 只给列表中的普通外链使用行内卡片；站内跳转、图片、嵌入与特殊链接除外。
bool _isListPreviewLink(dom.Element element, String href) {
  if (_listDepth(element) == 0 || !href.startsWith('http')) return false;
  if (href.toLowerCase().contains('forum.smart-teach.cn')) return false;
  if (RegExp(r'\.(png|jpe?g|gif|webp|bmp|avif|svg)(\?|#|$)',
          caseSensitive: false)
      .hasMatch(href)) {
    return false;
  }
  return !element.classes.any((c) =>
      c == 'PostMention' ||
      c == 'UserMention' ||
      c == 'TagMention' ||
      c == 'github-embed' ||
      c == 'cloud_button');
}

class _LinkPreviewCard extends StatefulWidget {
  const _LinkPreviewCard({
    Key? key,
    required this.info,
    required this.width,
    this.onQuote,
  }) : super(key: key);

  final LinkPreviewInfo info;
  final double width;
  final void Function(String text)? onQuote;

  @override
  State<_LinkPreviewCard> createState() => _LinkPreviewCardState();
}

class _LinkPreviewCardState extends State<_LinkPreviewCard> {
  late final Future<LinkPreview?> _future =
      LinkPreviewService.fetch(widget.info.url);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<LinkPreview?>(
      future: _future,
      builder: (context, snapshot) {
        // 结果没回来之前先按原样显示链接文字，**不画骨架卡**。
        //
        // 以前这里是一张灰色占位卡，但很多站点（飞书表单、需要登录的页面、
        // 纯前端渲染的 SPA）永远抓不到标题，结果就是「进帖先闪一张卡，
        // 一两秒后又变回一行文字」。既然大多数情况最终都是文字，不如从
        // 第一帧就保持文字，抓到真正有内容的预览再升级成卡片。
        if (snapshot.connectionState != ConnectionState.done) {
          return _plainLink(context);
        }
        final data = snapshot.data;
        // 抓不到任何文字（反爬、要登录、纯前端渲染）时不出卡：卡片只会把
        // 域名再抄一遍，正文里那块空白反而像加载失败。恢复成普通链接文字。
        if (data == null || !data.hasContent) {
          return _plainLink(context);
        }
        return _card(context, data);
      },
    );
  }

  /// 退化形态：一行蓝色链接文字（就是 <a> 原本的样子）。
  Widget _plainLink(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => _LinkBrowserPage(
                url: widget.info.url,
                title: widget.info.displayLabel,
              ),
            ),
          );
        },
        onLongPress: () => _showLinkMenu(
          context,
          widget.info.url,
          label: widget.info.displayLabel,
          onQuote: widget.onQuote,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Text(
            widget.info.displayLabel,
            style: TextStyle(
              color: scheme.primary,
              fontSize: 15,
              height: 1.4,
              decoration: TextDecoration.underline,
              decorationColor: scheme.primary.withOpacity(0.45),
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(BuildContext context, LinkPreview data) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => _LinkBrowserPage(
                  url: data.url,
                  title: data.domain,
                ),
              ),
            );
          },
          onLongPress: () => _showLinkMenu(
            context,
            data.url,
            label: data.domain,
            onQuote: widget.onQuote,
          ),
          child: Container(
            width: widget.width,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withOpacity(0.55),
              borderRadius: BorderRadius.circular(11),
            ),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (data.image.startsWith('http'))
                    _thumb(scheme, data.image)
                  else
                    _linkMark(scheme),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            data.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                          if (data.description.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              data.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.45,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          // 标题本身就是域名时不重复写一遍。
                          if (data.title.trim().toLowerCase() !=
                              data.domain.trim().toLowerCase()) ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Icon(
                                  Icons.public_rounded,
                                  size: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    data.domain,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 没有缩略图时的占位：一枚链接图标。
  ///
  /// 抓不到标题的站点会退化成「域名卡」，只有一行字会显得像加载失败；
  /// 加个图标至少明确「这是一条链接」。
  Widget _linkMark(ColorScheme scheme) {
    return SizedBox(
      width: 54,
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: scheme.onSurface.withOpacity(0.05),
          borderRadius:
              const BorderRadius.horizontal(left: Radius.circular(10)),
        ),
        child: Icon(
          Icons.link_rounded,
          size: 22,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _thumb(ColorScheme scheme, String image) {
    return SizedBox(
      width: 86,
      child: CachedNetworkImage(
        // 少数站点给的是站内相对路径，统一转绝对地址，避免整块缩略图裂掉。
        imageUrl: resolveAssetUrl(image),
        cacheManager: AppImageCache.manager,
        fit: BoxFit.cover,
        placeholder: (_, __) =>
            Container(color: scheme.onSurface.withOpacity(0.05)),
        errorWidget: (_, __, ___) => Container(
          color: scheme.onSurface.withOpacity(0.05),
          alignment: Alignment.center,
          child: Icon(
            Icons.public_rounded,
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

}

/// 链接卡长按菜单：复制链接 / 用浏览器打开 / 引用。
///
/// 以前长按直接唤起浏览器，误触就跳走了；而且想复制或引用这条链接时
/// 反而没地方下手。改成先弹菜单，把三件事都摆出来。
Future<void> _showLinkMenu(
  BuildContext context,
  String url, {
  required String label,
  void Function(String text)? onQuote,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Text(
              label.isEmpty ? url : label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.copy_rounded),
            title: const Text('复制链接'),
            onTap: () => Navigator.of(ctx).pop('copy'),
          ),
          ListTile(
            leading: const Icon(Icons.open_in_browser_rounded),
            title: const Text('用浏览器打开'),
            onTap: () => Navigator.of(ctx).pop('open'),
          ),
          if (onQuote != null)
            ListTile(
              leading: const Icon(Icons.format_quote_rounded),
              title: const Text('引用'),
              onTap: () => Navigator.of(ctx).pop('quote'),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (!context.mounted) return;
  switch (action) {
    case 'copy':
      await Clipboard.setData(ClipboardData(text: url));
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('链接已复制')),
      );
    case 'open':
      final uri = Uri.tryParse(url);
      if (uri != null) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    case 'quote':
      onQuote?.call(url);
  }
}

/// 应用内浏览外链（点预览卡进入），保留浏览器打开入口。
class _LinkBrowserPage extends StatefulWidget {
  const _LinkBrowserPage({Key? key, required this.url, required this.title})
      : super(key: key);

  final String url;
  final String title;

  @override
  State<_LinkBrowserPage> createState() => _LinkBrowserPageState();
}

class _LinkBrowserPageState extends State<_LinkBrowserPage> {
  WebViewController? _webCtrl;

  /// webview_flutter 4.x：进度、底色、JS 开关都挂在 controller 上。
  WebViewController _ensureController(BuildContext context) {
    final existing = _webCtrl;
    if (existing != null) return existing;

    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (progress) {
            if (progress >= 100 && _loading) {
              setState(() => _loading = false);
            }
          },
          onPageFinished: (_) {
            if (_loading) setState(() => _loading = false);
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.url));

    // 只改 WebView 自身的底色消白闪，不硬改外站正文配色（容易黑底黑字）。
    WebViewTheme.applyBackground(context);
    _webCtrl = controller;
    return controller;
  }

  bool _loading = true;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 15),
        ),
        actions: [
          IconButton(
            tooltip: '浏览器打开',
            icon: const Icon(Icons.open_in_new_rounded),
            onPressed: () {
              final uri = Uri.tryParse(widget.url);
              if (uri != null) {
                launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            },
          ),
        ],
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: WebViewWidget(controller: _ensureController(context)),
    );
  }
}

/// 网盘卡片：标题 + 提取码 + 打开按钮（imeepo 云盘扩展的输出）。
class _CloudCard extends StatelessWidget {
  const _CloudCard({
    Key? key,
    required this.url,
    required this.title,
    required this.password,
    required this.type,
    required this.width,
  }) : super(key: key);

  final String url;
  final String title;
  final String password;
  final String type;
  final double width;

  static const Map<String, String> _typeLabels = {
    'lz': '蓝奏云',
    '123': '123 云盘',
    'ali': '阿里云盘',
    'github': 'GitHub',
    'google': 'Google Drive',
    'one': 'OneDrive',
    'mega': 'MEGA',
    'dropbox': 'Dropbox',
    'mediafire': 'MediaFire',
    'bd': '百度网盘',
    'tx': '腾讯微云',
    'ty': '腾讯微云',
    'ct': '城通网盘',
    'gitee': 'Gitee',
    '360': '360 云盘',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = scheme.primary;
    final typeLabel = _typeLabels[type] ?? '网盘';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        width: width,
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withOpacity(0.55),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: accent.withOpacity(0.12),
                borderRadius: BorderRadius.circular(9),
              ),
              child:
                  Icon(Icons.cloud_download_outlined, size: 19, color: accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title.isEmpty ? typeLabel : title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    password.isEmpty ? typeLabel : '$typeLabel · 提取码 $password',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              onTap: () {
                final uri = Uri.tryParse(url);
                if (uri != null) {
                  launchUrl(uri, mode: LaunchMode.externalApplication);
                }
              },
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.open_in_new_rounded,
                        size: 13, color: scheme.onPrimary),
                    const SizedBox(width: 4),
                    Text(
                      '打开',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: scheme.onPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}


/// 行内黑幕：默认一条黑底，点击后显示原文（再点收起）。
class _SpoilerInline extends StatefulWidget {
  const _SpoilerInline({required this.text, required this.dark});

  final String text;
  final bool dark;

  @override
  State<_SpoilerInline> createState() => _SpoilerInlineState();
}

class _SpoilerInlineState extends State<_SpoilerInline> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final bg = _revealed
        ? (widget.dark ? Colors.white10 : Colors.black.withOpacity(0.06))
        : (widget.dark ? const Color(0xFF444444) : const Color(0xFF3A3A3A));
    return GestureDetector(
      onTap: () => setState(() => _revealed = !_revealed),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(4),
        ),
        // WidgetSpan 的宽度不受行内约束，长黑幕会顶出屏幕；
        // 给一个屏宽上限让它自己换行。
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: (MediaQuery.of(context).size.width - 72).clamp(80.0, 560.0),
          ),
          child: Text(
            widget.text,
            style: TextStyle(
              fontSize: 14,
              height: 1.5,
              color: _revealed
                  ? (widget.dark ? Colors.white : Colors.black87)
                  : Colors.transparent,
            ),
          ),
        ),
      ),
    );
  }
}
