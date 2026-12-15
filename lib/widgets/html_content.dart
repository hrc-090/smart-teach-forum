import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_html/flutter_html.dart'
    hide NavigationDecision, NavigationDelegate, NavigationRequest;
import 'package:html/dom.dart' as dom;
import 'package:flutter/material.dart';

import 'tag_mention_chip.dart';
import 'package:flutter/services.dart';
// flutter_html 也导出了同名导航类型，这里隐藏掉，统一用 WebView 的版本。
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
// 自动播放策略只在 Android 平台控制器上暴露，通用接口没有这个能力。
import 'package:webview_flutter_android/webview_flutter_android.dart' as wva;

import '../core/image_saver.dart';
import '../core/logger.dart';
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
/// 特殊处理：
/// - 楼层引用（PostMention）渲染为「回复图标 + 昵称」，点击跳转到对应楼层；
/// - 普通链接、图片等按默认行为处理。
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

  /// 主题签名 → 标签样式表。只保留最近几套配色（切主题、开动态取色
  /// 时签名会变），旧的直接丢掉，避免长会话里越攒越多。
  static final Map<String, Map<String, Style>> _styleCaches = {};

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
            ));
          } else if (block.isLink) {
            children.add(_LinkPreviewCard(
              key: ValueKey('link:$i:${block.link!.url}'),
              info: block.link!,
              width: width,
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

  /// 普通 HTML 段：按顶层块级元素切开，一块一个控件。
  ///
  /// 切分不是可选的优化，而是正确性前提：flutter_html 3.0 把整棵树摊平成
  /// 一棵 InlineSpan 树，块级元素被降级成 WidgetSpan 塞进同一个 RichText，
  /// 同层多个块级兄弟会在同一行里互相压印，正文文字叠成一片。切到「一个
  /// 片段只含一个顶层块」之后，块间换行由外层 Column 保证。
  ///
  /// 首块立即渲染，其余用 [_LazyMount] 等滚到屏幕附近再解析，长文首屏
  /// 不用等整篇解析完。
  List<Widget> _textBlocks(
    BuildContext context,
    String segment,
    List<String> imageUrls,
    double width,
  ) {
    final blocks = splitTopLevelBlocks(segment);
    // 诊断：这一层正文被切成了几块、每块的顶层标签是什么。
    // 「文字叠成一片」要靠这份日志定位到底是没切到、还是切了仍被并渲染：
    //   blocks>1 —— 切分生效，重叠若仍在，问题在单块内部（块里有嵌套块）
    //   blocks==1 —— 这一段没有可切的顶层块，说明它本身就是一个大容器，
    //                里面的块级兄弟仍会走 flutter_html 的摊平渲染。
    AppLogger.instance.i(
      'html_content',
      '切块 len=${segment.length} blocks=${blocks.length}',
      detail: blocks.length > 1
          ? blocks
              .take(6)
              .map((b) => b.length > 60 ? '${b.substring(0, 60)}…' : b)
              .join(' | ')
          : (segment.length > 200
              ? '${segment.substring(0, 200)}…'
              : segment),
    );
    // 一块一个控件：这是消除重叠的关键，不能为了省控件再把多个块合并
    // 回同一个 Html —— 那等于把问题原样搬回来。
    final out = <Widget>[];
    for (var i = 0; i < blocks.length; i++) {
      final piece = blocks[i];
      if (i == 0) {
        out.add(_htmlWidget(context, piece, imageUrls, selectable: true));
      } else {
        out.add(_LazyMount(
          key: ValueKey('lazy-block:${segment.hashCode}:$i'),
          estimatedHeight: _estimateTextHeight(piece, width),
          child: _htmlWidget(context, piece, imageUrls, selectable: true),
        ));
      }
    }
    return out;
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

  /// 数一段 HTML 里「顶层」块级标签有几个。
  ///
  /// 这是判断切分有没有生效的直接依据：切干净之后每片应当恰好 1 个。
  static int _countTopLevelBlocks(String html) {
    final tagRe = RegExp(r'<(/)?([a-zA-Z][\w:-]*)([^>]*?)(/)?>');
    const containers = {
      'div', 'p', 'section', 'article', 'blockquote', 'ul', 'ol',
      'table', 'pre', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
      'figure', 'details',
    };
    var depth = 0;
    var count = 0;
    for (final m in tagRe.allMatches(html)) {
      final closing = (m.group(1) ?? '') == '/';
      final name = (m.group(2) ?? '').toLowerCase();
      if (!containers.contains(name)) continue;
      if (!closing) {
        if (depth == 0) count++;
        depth++;
      } else {
        depth--;
        if (depth < 0) depth = 0;
      }
    }
    return count;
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

  


/// 渲染一段普通 HTML。
  ///
  /// flutter_html 3.0 去掉了 2.x 的 `customRender`：现在只能在扩展的
  /// `matches`（拦不拦）和 `build`（出什么）两个钩子里做事，拿不到
  /// 「已解析子控件」。正文这六类标签要么只用属性自绘，要么把整块内容
  /// 自己接管，所以改用 [_RichTagExtension] 承载，业务逻辑逐段搬过来。
  ///
  /// 注意这里只处理**行内**自定义节点：播放器 / 网盘卡这类需要原生控件
  /// 或整块布局的节点已经在 [splitHtmlBlocks] 阶段切出去了。
  Widget _buildHtml(
    BuildContext context,
    String segment,
    List<String> imageUrls, {
    bool selectable = false,
  }) {
    // 诊断：这一片交出去时还带几个顶层块级标签。
    // 正常应当是 1（切分生效）；若 >=2，说明切分没切干净，这些块仍会
    // 在 flutter_html 里被摊平到同一行，叠字依旧。
    final topLevel = _countTopLevelBlocks(segment);
    AppLogger.instance.i(
      'html_content',
      'buildHtml len=${segment.length} topLevel=$topLevel',
      detail: segment.length > 160
          ? '${segment.substring(0, 160)}…'
          : segment,
    );
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;


    // 样式表只跟主题色和基础字号有关，但 _buildHtml 每渲染一段都会走一遍。
    // 一页正文几十段，每段都重新构造这 100 多个 Style、连带几十次
    // withOpacity，纯属白烧 CPU —— 滑动时这些开销全落在 UI 线程上。
    // 按「主题签名 + 字号」缓存，命中就直接复用。
    final stylesKey = '${_signature(context, 0)}/$baseFontSize';
    if (_styleCaches.length > 4) _styleCaches.remove(_styleCaches.keys.first);
    final styles = _styleCaches[stylesKey] ??= <String, Style>{
            'body': Style(
              margin: const Margins(),
              padding: const HtmlPaddings(),
              fontSize: FontSize(baseFontSize),
              lineHeight: const LineHeight(1.6),
              color: scheme.onSurface,
            ),
            // 段落必须显式声明 block：flutter_html 3.0 靠 display 决定换行，
            // 不写就按 inline 排，相邻段落会挤在同一行、文字互相压住。
            'p': Style(
              display: Display.block,
              margin: Margins(left: Margin(0), top: Margin(4), right: Margin(0), bottom: Margin(4)),
            ),
            'div': Style(display: Display.block),
            'a': Style(color: scheme.primary, textDecoration: TextDecoration.none),
            // [details] 折叠块：flutter_html 不认这个标签，把 summary 当正文画，
            // 这里至少让它单独成行、加粗，和下面的内容区分开。
            'details': Style(
              display: Display.block,
              margin: Margins(left: Margin(0), top: Margin(6), right: Margin(0), bottom: Margin(6)),
            ),
            'summary': Style(
              display: Display.block,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
              margin: Margins(bottom: Margin(4)),
            ),
            'blockquote': Style(
              backgroundColor: scheme.primary.withOpacity(0.09),
              border: Border(
                left: BorderSide(color: scheme.primary, width: 3),
              ),
              margin: Margins(left: Margin(0), top: Margin(8), right: Margin(0), bottom: Margin(8)),
              padding: HtmlPaddings(left: HtmlPadding(12), top: HtmlPadding(8), right: HtmlPadding(12), bottom: HtmlPadding(8)),
            ),
            // 行内 code 用主色文字 + 淡底；深色下主色若偏暗，按底色提亮。
            'code': Style(
              backgroundColor: scheme.onSurface.withOpacity(isDark ? 0.10 : 0.09),
              fontFamily: 'monospace',
              color: isDark
                  ? AppTokens.readableOn(scheme.primary, const Color(0xFF232623))
                  : scheme.primary,
            ),
            // 代码块：浅色下保持「深底浅字」的终端观感；深色下换成比页面亮
            // 一档的深灰，靠描边和正文区分，不再出现一块刺眼的浅色底。
            'pre': Style(
              backgroundColor: isDark
                  ? const Color(0xFF1C1F1C)
                  : scheme.onSurface.withOpacity(0.86),
              color: isDark ? const Color(0xFFE6E9E6) : scheme.surface,
              border: isDark
                  ? Border.all(color: Colors.white.withOpacity(0.10), width: 0.8)
                  : null,
              padding: HtmlPaddings(left: HtmlPadding(12), top: HtmlPadding(12), right: HtmlPadding(12), bottom: HtmlPadding(12)),
              margin: Margins(left: Margin(0), top: Margin(8), right: Margin(0), bottom: Margin(8)),
            ),
            'img': Style(margin: Margins(left: Margin(0), top: Margin(6), right: Margin(0), bottom: Margin(6))),
            'table': Style(
              border: Border.all(color: scheme.outline),
              margin: Margins(left: Margin(0), top: Margin(8), right: Margin(0), bottom: Margin(8)),
            ),
            'td': Style(
              border: Border.all(color: scheme.outline),
              padding: HtmlPaddings(left: HtmlPadding(6), top: HtmlPadding(6), right: HtmlPadding(6), bottom: HtmlPadding(6)),
            ),
            'th': Style(
              border: Border.all(color: scheme.outline),
              padding: HtmlPaddings(left: HtmlPadding(6), top: HtmlPadding(6), right: HtmlPadding(6), bottom: HtmlPadding(6)),
              backgroundColor: scheme.primary.withOpacity(0.08),
              fontWeight: FontWeight.bold,
            ),
            'ul': Style(
              display: Display.block,
              margin: Margins(left: Margin(18), top: Margin(4), bottom: Margin(8)),
              padding: const HtmlPaddings(),
            ),
            'ol': Style(
              display: Display.block,
              margin: Margins(left: Margin(18), top: Margin(4), bottom: Margin(8)),
              padding: const HtmlPaddings(),
            ),
            // 项目符号放在首行内，避免列表项含卡片/多段内容时外侧符号垂直居中。
            'li': Style(
              display: Display.listItem,
              listStylePosition: ListStylePosition.inside,
            ),
            // 上下标：flutter_html 默认不下移基线，只缩字号，看着像缩小正文。
            // 这里用 verticalAlign 把下标压低、上标抬高，和网页一致。
            'sub': Style(
              fontSize: FontSize(0.78, Unit.em),
              verticalAlign: VerticalAlign.sub,
            ),
            'sup': Style(
              fontSize: FontSize(0.78, Unit.em),
              verticalAlign: VerticalAlign.sup,
            ),
            // 分隔线：flutter_html 默认画 1px 纯黑，深色主题下完全看不见。
            // d/27 里就有 25 条，统一改成跟主题走的中性色。
            'hr': Style(
              margin: Margins(left: Margin(0), top: Margin(12), right: Margin(0), bottom: Margin(12)),
              width: Width(100, Unit.percent),
              height: Height(1),
              backgroundColor: scheme.onSurface.withOpacity(0.14),
              display: Display.block,
            ),
            // 引用出处（<cite>）：默认只继承斜体，字号和正文一样，看不出是来源。
            // 压一档并降到次要色，跟引用块里的内容区分开。
            'cite': Style(
              fontSize: FontSize(12.5),
              color: scheme.onSurface.withOpacity(0.6),
              fontStyle: FontStyle.italic,
            ),
            // 删除线：flutter_html 给 <del> 只设 textDecoration，没给颜色，
            // TextDecoration 就退回默认黑，深色主题下是一条黑线压在深底上，
            // 几乎看不见。这里把线的颜色绑到正文前景色。
            'del': Style(
              textDecoration: TextDecoration.lineThrough,
              textDecorationColor: scheme.onSurface.withOpacity(0.75),
            ),
            's': Style(
              textDecoration: TextDecoration.lineThrough,
              textDecorationColor: scheme.onSurface.withOpacity(0.75),
            ),
            'strike': Style(
              textDecoration: TextDecoration.lineThrough,
              textDecorationColor: scheme.onSurface.withOpacity(0.75),
            ),
            'h1': Style(
              display: Display.block,
              fontSize: FontSize(22),
              fontWeight: FontWeight.bold,
            ),
            'h2': Style(
              display: Display.block,
              fontSize: FontSize(20),
              fontWeight: FontWeight.bold,
            ),
            'h3': Style(
              display: Display.block,
              fontSize: FontSize(18),
              fontWeight: FontWeight.bold,
            ),
            'h4': Style(
              display: Display.block,
              fontSize: FontSize(16),
              fontWeight: FontWeight.bold,
            ),
            'h5': Style(
              display: Display.block,
              fontSize: FontSize(15),
              fontWeight: FontWeight.bold,
            ),
            'h6': Style(
              display: Display.block,
              fontSize: FontSize(14),
              fontWeight: FontWeight.bold,
            ),
        };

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

    final extensions = <HtmlExtension>[
      _RichTagExtension((ctx) => _dispatchTag(ctx, env)),
    ];

    final parsed = Html(
      data: localizeHtmlLabels(segment),
      onLinkTap: (url, attributes, element) {
        _handleLink(context, url, imageUrls,
            attributes: attributes, element: element);
      },
      shrinkWrap: false,
      style: styles,
      extensions: extensions,
    );

    // flutter_html 3.0 去掉了 `selectable` 参数（2.x 的 SelectableHtml
    // 分支整个删了），正文改成 Text.rich 渲染。要保住「长按拖选正文」，
    // 只能在外面套 SelectionArea —— 它把子树里的文字统一接管为可选中，
    // 且不会像 SelectableText.rich 那样抢掉行内 WidgetSpan 的点击。
    //
    // 选中文字后的「引用」入口：3.0 没有 selectionControls，改用
    // SelectionArea.onSelectionChanged 记下当前选中的文字，
    // 再在 contextMenuBuilder 里出一个「引用」按钮。
    if (!selectable) return parsed;
    return _QuoteSelectionArea(
      onQuote: widget.onQuoteText,
      child: parsed,
    );
  }

  /// 把当前节点的已渲染子内容取出来，给需要块级布局的标签（如 `<pre>`）用。
  ///
  /// 2.x 的 `customRender` 会直接给一个 `parsedChild`；3.0 里没有这个参数，
  /// 但 `inlineSpanChildren` 在 build 阶段可用，放进 `Text.rich` 就能得到
  /// 等价的、已经过样式计算的子内容。
  Widget _childOf(ExtensionContext context) {
    final children = context.inlineSpanChildren ?? const <InlineSpan>[];
    return Text.rich(TextSpan(children: children));
  }

  /// 按标签名分发到对应的自绘实现。
  Widget? _dispatchTag(ExtensionContext context, _RenderCtx env) {
    switch (context.elementName) {
      case 'hr':
        return _hr(env.buildCtx, env, context);
      case 'a':
        return _a(env.buildCtx, env, context);
      case 'pre':
        return _pre(env.buildCtx, env, context);
      case 'img':
        return _img(env.buildCtx, env, context);
      case 'span':
        return _span(env.buildCtx, env, context);
      case 'div':
        return _div(env.buildCtx, env, context);
    }
    return null;
  }

  Widget? _hr(BuildContext buildCtx, _RenderCtx env, ExtensionContext context) {

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Container(
        height: 1,
        width: double.infinity,
        color: env.scheme.onSurface.withOpacity(0.22),
      ),
    );
  }


  /// 拿不到用户名 / 板块 slug 时的降级渲染：当成普通链接文字画出来，
  /// 点击仍交给 [_handleLink]。旧代码这里 `return null` 退回默认渲染，
  /// 但 3.0 一旦接了这个标签就不能再退回，只能自己兜住。
  Widget _fallbackLink(String label, String href, _RenderCtx env) {
    final text = label.isNotEmpty ? label : href;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: href.isEmpty ? null : () => _handleLink(
            env.buildCtx,
            href,
            env.imageUrls,
          ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: env.baseFontSize,
          color: env.scheme.primary,
          decoration: href.isEmpty ? null : TextDecoration.underline,
          decorationColor: env.scheme.primary.withOpacity(0.4),
        ),
      ),
    );
  }

  Widget? _a(BuildContext buildCtx, _RenderCtx env, ExtensionContext context) {
    // build 阶段 styledElement 一定有值（3.0 文档保证），
    // 下面沿用旧代码的 tree.xxx 写法，改动面最小。
    final tree = context.styledElement!;
    final href = tree.attributes['href'] ?? '';
    // 列表里的外链仍显示预览卡，但不能由块级切块处理：必须在完整的
    // <ul>/<ol> 中渲染，否则项目符号与后续列表项都会错位。
    if (_isListPreviewLink(tree, href)) {
      final depth = _listDepth(tree.element);
      final label = (tree.element?.text ?? '').trim();
      return _LinkPreviewCard(
          info: LinkPreviewInfo(url: href, label: label),
          width: (MediaQuery.of(buildCtx).size.width -
                  64 -
                  depth * 20)
              .clamp(180.0, 520.0),
        );
    }

    // 用户提及（@某人）：class 是 UserMention，href 指到 /u/用户名。
    // 必须在这里拦成独立 WidgetSpan，不能放给 flutter_html 默认渲染成
    // 普通文字——外层是 SelectableText.rich，可选中文字上一点就弹
    // 文本选择框，onLinkTap 根本收不到，用户就卡在选择框里了。
    // 判据放宽成「href 指向站内 /u/」即可，不再要求特定 class：
    // 不同 Flarum 扩展输出的提及 class 不一（UserMention / Mention /
    // 甚至没有 class），只要还指到用户主页，就是 @提及。
    final isUserMention = tree.elementClasses.contains('UserMention') ||
        tree.elementClasses.contains('Mention') ||
        _userRe.hasMatch(href);
    if (isUserMention) {
      // href 里的用户名可能是 URL 编码（中文名、含空格），
      // 不解码拿去查接口必然查不到。
      final uname = Uri.decodeComponent(
          _userRe.firstMatch(href)?.group(1) ?? '').trim();
      final label = (tree.element?.text ?? '').trim();
      if (uname.isEmpty) {
        // 拿不到用户名就按普通文字渲染，别把内容吞掉。
        return _fallbackLink(label, '', env);
      }
      return GestureDetector(
          onTap: () => env.onUserLink?.call(uname),
          child: Text(
            label.isNotEmpty ? label : '@$uname',
            style: TextStyle(
              fontSize: env.baseFontSize,
              color: env.scheme.primary,
            ),
          ),
        );
    }

    // 板块提及（[#板块] / TagMention）：href 指到 /t/板块slug。
    // 不拦的话会被当成站外链接丢进应用内浏览器，而它其实是站内跳转。
    if (tree.elementClasses.contains('TagMention')) {
      final slug = _tagRe.firstMatch(href)?.group(1) ?? '';
      final label = (tree.element?.text ?? '').trim();
      if (slug.isEmpty || label.isEmpty) {
        return _fallbackLink(label, href, env);
      }
      // TagMention--colored 的内联色写在 style="--color:#xxx" 上。
      final style = tree.attributes['style'] ?? '';
      final colorHex = RegExp(r'--color:\s*(#[0-9a-fA-F]{3,8})')
              .firstMatch(style)
              ?.group(1) ??
          '';
      // 图标挂在里面的 <i class="icon fas fa-shower"> 上，
      // 名称在 <span class="TagMention-text"> 里（label 已取到整体文本）。
      // fromFaClass 自己会按 token 从后往前找 fa- 前缀，
      // 直接传整串 class（如 "icon fa-solid fa-globe"）即可。
      final iconEl = tree.element?.querySelector('i');
      final faClass = (iconEl?.attributes['class'] ?? '').trim();
      return TagMentionChip(
          name: label,
          icon: TagIcons.fromFaClass(faClass),
          color: colorFromHex(colorHex, fallback: env.scheme.primary),
          onTap: env.onTagTap == null
              ? null
              : () => env.onTagTap!(slug, label, colorHex),
        );
    }

    // 官网给的 class 有时会丢（不同 Flarum 扩展输出不一致），
    // 只要 href 指到 /d/x/y 且带 data-id，就当作楼层提及处理。
    final isMention = tree.elementClasses.contains('PostMention') ||
        (tree.attributes['data-id'] != null &&
            _floorRe.hasMatch(href));
    if (!isMention) {
      // 普通链接同样要拦。返回 null 会落回 flutter_html 默认渲染，
      // 在 SelectableText.rich 里被包成可选中文字——点一下先弹文本
      // 选择框，onLinkTap 收不到，链接就「点不动」了。
      final label = (tree.element?.text ?? '').trim();
      // 链接里可能只嵌了图片或其它元素，没有纯文本。这时把子内容
      // 原样渲染出来，别顺手丢掉整块。
      if (label.isEmpty) return _childOf(context);
      // 没 href 的锚点（例如「登录后可见」扩展的
      // `<a class="login2see_login">注册/登录</a>`）也要拦住。
      // 以前这里 return null，交回 flutter_html 变成可选中文字，
      // 点一下只弹文本选择框，看着就是「按钮点了没反应」。
      if (href.isEmpty) {
        final isLoginCue =
            tree.elementClasses.any((c) => c.toLowerCase().contains('login'));
        return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: isLoginCue ? () => env.onNeedLogin?.call() : null,
            child: Text(
              label,
              style: TextStyle(
                fontSize: env.baseFontSize,
                fontWeight:
                    isLoginCue ? FontWeight.w600 : FontWeight.normal,
                color: env.scheme.primary,
              ),
            ),
          );
      }
      return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _handleLink(
            buildCtx,
            href,
            env.imageUrls,
            attributes: tree.attributes,
            element: tree.element,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: env.baseFontSize,
              color: env.scheme.primary,
              decoration: TextDecoration.underline,
              decorationColor: env.scheme.primary.withOpacity(0.4),
            ),
          ),
        );
    }

    final name = (tree.element?.text ?? '').trim();
    // 被引用那条回复的帖子 ID，官网写在 data-id 上。
    final quoteId = (tree.attributes['data-id'] ?? '').trim();

    return _PostMentionInline(
        name: name.isNotEmpty ? name : '原回复',
        color: env.scheme.primary,
        onTap: () {
          // 点名字在上方弹窗看原文（官网行为）。
          if (quoteId.isNotEmpty) {
            _showQuoteDialog(
              buildCtx,
              name: name.isNotEmpty ? name : '原回复',
              postId: quoteId,
            );
            return;
          }
          // 没有 data-id 的旧数据退回跳转楼层。
          final m = _floorRe.firstMatch(href);
          if (m == null) return;
          final dId = m.group(1) ?? '';
          final num = int.tryParse(m.group(2) ?? '') ?? 0;
          if (dId.isNotEmpty) env.onFloorLink?.call(dId, num);
        },
      );
  }

  Widget? _pre(BuildContext buildCtx, _RenderCtx env, ExtensionContext context) {

    final height = MediaQuery.of(buildCtx).size.height;
    // max(50vh, 250)：小屏上 50vh 会低于 250，按 250 兜住。
    final maxHeight = (height * 0.5).clamp(250.0, double.infinity);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        // 横向仍交给 Style 里的默认行为；这里只限纵向。
        primary: false,
        // 3.0 不再把已解析子控件递进来，自己把 inlineSpanChildren
        // 组装成一段富文本。
        child: _childOf(context),
      ),
    );
  }

  Widget? _img(BuildContext buildCtx, _RenderCtx env, ExtensionContext context) {

    final attrs = context.attributes;
    // FoF Upload + FancyBox 会输出懒加载图片：真实地址在
    // data-lazy-src / data-src 里，src 为空。这里按优先级回退，
    // 否则图片会被渲染成空白。
    var src = attrs['src'] ?? '';
    if (src.isEmpty) src = attrs['data-lazy-src'] ?? '';
    if (src.isEmpty) src = attrs['data-src'] ?? '';
    final url = resolveAssetUrl(src);
    if (url.isEmpty) return _childOf(context);

    final lower = url.toLowerCase();
    // 数据 URI / SVG / asset 交给 flutter_html 默认渲染，避免误处理。
    if (lower.startsWith('data:') ||
        lower.endsWith('.svg') ||
        url.startsWith('asset:')) {
      // matches 已经把这类挡在扩展之外，这里只是兜底。
      return _childOf(context);
    }

    var idx = env.imageUrls.indexOf(url);
    if (idx < 0) idx = 0;
    return _HtmlImage(
        url: url,
        inline: true,
        onTap: () => env.onImageTap?.call(env.imageUrls, idx),
      );
  }

  Widget? _span(BuildContext buildCtx, _RenderCtx env, ExtensionContext context) {

    // 黑幕（s9e/bbcode 的 [spoiler]）：Web 端是 background:#444 +
    // 透明文字，点一下才显示。这里复刻成同样的黑条，点击展开。
    if (context.classes.contains('spoiler')) {
      final text = (context.element?.text ?? '').trim();
      if (text.isEmpty) return _childOf(context);
      return _SpoilerInline(text: text, dark: env.isDark);
    }
    if (!context.classes.contains('st-tagxb')) return _childOf(context);
    final name = context.attributes['data-name'] ?? '';
    if (name.isEmpty) return _childOf(context);
    final colorHex = context.attributes['data-color'] ?? '';
    final href = context.attributes['data-url'] ?? '';
    final slug = _tagRe.firstMatch(href)?.group(1) ?? '';
    return TagMentionChip(
        name: name,
        icon: TagIcons.fromFaClass(context.attributes['data-icon'] ?? ''),
        color: colorFromHex(colorHex, fallback: env.scheme.primary),
        onTap: slug.isEmpty || env.onTagTap == null
            ? null
            : () => env.onTagTap!(slug, name, colorHex),
      );
  }

  Widget? _div(BuildContext buildCtx, _RenderCtx env, ExtensionContext context) {

    final theme = _alertTheme(context.classes.toList());
    if (theme == null) return _childOf(context);
    final text = (context.element?.text ?? '').trim();
    if (text.isEmpty) return _childOf(context);
    final width = (MediaQuery.of(buildCtx).size.width - 64)
        .clamp(220.0, 560.0);
    return _AlertBox(
        text: text,
        color: theme.color,
        icon: theme.icon,
        width: width,
      );
  }


  void _handleLink(
    BuildContext context,
    String? url,
    List<String> imageUrls, {
    Map<String, String>? attributes,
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
      if (dId.isNotEmpty) {
        onFloorLink?.call(dId, num);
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

/// flutter_html 3.0 的自定义渲染入口。
///
/// 2.x 的 `customRender` 能拿到「已解析子控件」再包一层，3.0 换成了扩展：
/// `matches` 决定拦不拦，`build` 返回 `InlineSpan`。正文这六类标签
/// （hr / a / pre / img / span / div）都是靠属性自己画出来，或者整块接管，
/// 不依赖子控件，所以可以直接搬进 `build`。
class _RichTagExtension extends HtmlExtension {
  _RichTagExtension(this._render);

  final Widget? Function(ExtensionContext context) _render;

  @override
  Set<String> get supportedTags => const {'hr', 'a', 'pre', 'img', 'span', 'div'};

  /// 只在「这一层我们不处理」时返回 false，交回 flutter_html 内建的
  /// [StyledElementBuiltIn] 走默认渲染 —— 等价于 2.x 的 `return null`。
  ///
  /// 2.x 里 customRender 返回 null 是「交回默认渲染」；3.0 一旦在
  /// preparing 阶段接了某个标签，就由本扩展负责到底，build 里再返回空
  /// 内容会把正文吞掉。所以把所有「该退回默认」的条件都提前到这里。
  @override
  bool matches(ExtensionContext context) {
    switch (context.elementName) {
      case 'hr':
        return true;
      case 'a':
        return _matchesA(context);
      case 'pre':
        return true;
      case 'img':
        return _matchesImg(context);
      case 'span':
        return context.classes.contains('spoiler') ||
            context.classes.contains('st-tagxb');
      case 'div':
        return _alertTheme(context.classes.toList()) != null;
    }
    return false;
  }

  InlineSpan build(ExtensionContext context) {
    final built = _render(context);
    if (built == null) {
      // 不该发生：matches 已经把会返回 null 的情况挡掉了。
      // 兜底成空，避免整段正文错乱。
      return const TextSpan(text: '');
    }
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: built,
    );
  }

  /// `<a>` 只有这几种情况需要自绘：列表外链卡、@提及、板块提及、
  /// 楼层提及、无 href 的登录提示、普通链接。
  /// 旧代码在这些分支内部还会 `return null` 退回默认，这里把它
  /// 折进同一份判定，保证两阶段结论一致。
  static bool _matchesA(ExtensionContext context) {
    return true;
  }

  static bool _matchesImg(ExtensionContext context) {
    final attrs = context.attributes;
    var src = attrs['src'] ?? '';
    if (src.isEmpty) src = attrs['data-lazy-src'] ?? '';
    if (src.isEmpty) src = attrs['data-src'] ?? '';
    final url = resolveAssetUrl(src);
    if (url.isEmpty) return false;
    final lower = url.toLowerCase();
    // 数据 URI / SVG / asset 交给 flutter_html 默认渲染。
    if (lower.startsWith('data:') ||
        lower.endsWith('.svg') ||
        url.startsWith('asset:')) {
      return false;
    }
    return true;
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
      padding: const EdgeInsets.symmetric(vertical: 8),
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
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 6, 0),
            child: Row(
              children: [
                if (widget.info.language.isNotEmpty)
                  Flexible(
                    child: Text(
                      widget.info.language,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.white.withOpacity(0.55),
                      ),
                    ),
                  ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _copy,
                  style: TextButton.styleFrom(
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    _copied ? Icons.check_rounded : Icons.copy_rounded,
                    size: 14,
                    color: Colors.white.withOpacity(0.7),
                  ),
                  label: Text(
                    _copied ? '已复制' : '复制',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withOpacity(0.7),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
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
  const _GithubRepoCard({Key? key, required this.info, required this.width})
      : super(key: key);

  final GithubInfo info;
  final double width;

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
          onLongPress: () => launchUrl(
            Uri.parse(widget.info.url),
            mode: LaunchMode.externalApplication,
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
int _listDepth(dynamic element) {
  var depth = 0;
  dynamic node = element;
  while (node != null) {
    final name = node.localName?.toString().toLowerCase();
    if (name == 'li') depth++;
    node = node.parent;
  }
  return depth;
}

/// 只给列表中的普通外链使用行内卡片；站内跳转、图片、嵌入与特殊链接除外。
bool _isListPreviewLink(StyledElement tree, String href) {
  if (_listDepth(tree.element) == 0 || !href.startsWith('http')) return false;
  if (href.toLowerCase().contains('forum.smart-teach.cn')) return false;
  if (RegExp(r'\.(png|jpe?g|gif|webp|bmp|avif|svg)(\?|#|$)',
          caseSensitive: false)
      .hasMatch(href)) {
    return false;
  }
  return !tree.elementClasses.any((c) =>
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
  }) : super(key: key);

  final LinkPreviewInfo info;
  final double width;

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
        onLongPress: () => _openExternal(widget.info.url),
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
          onLongPress: () => _openExternal(data.url),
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

  void _openExternal(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    launchUrl(uri, mode: LaunchMode.externalApplication);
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
