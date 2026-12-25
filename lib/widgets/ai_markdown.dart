import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:markdown/markdown.dart' as md;

/// 把 AI 返回的 Markdown 规范化，保证块与块之间有明确分段。
///
/// 模型经常把 `**核心主题**` 这种小标题单独成行、紧跟着正文而不空行，
/// 标准 Markdown 会把它们并进同一个段落，看起来就没有分段、标题也不突出。
/// 这里把「整行只有加粗文字」的行改写成三级标题，并在标题、列表前后补空行。
String normalizeAiMarkdown(String raw) {
  final lines = raw
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');

  final out = <String>[];
  bool isHeadingLine(String line) =>
      RegExp(r'^\s{0,3}#{1,6}\s+').hasMatch(line);
  bool isListLine(String line) =>
      RegExp(r'^\s*(?:[-*+]|\d+[.)])\s+').hasMatch(line);

  void ensureBlank() {
    if (out.isNotEmpty && out.last.trim().isNotEmpty) out.add('');
  }

  for (final rawLine in lines) {
    final line = rawLine.trimRight();
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      out.add('');
      continue;
    }

    final boldOnly =
        RegExp(r'^\*\*([^*]+)\*\*[:：]?\s*$').firstMatch(trimmed);
    if (boldOnly != null) {
      final title = boldOnly.group(1)?.trim() ?? '';
      if (title.isNotEmpty) {
        ensureBlank();
        out.add('### $title');
        out.add('');
        continue;
      }
    }

    if (isHeadingLine(line)) {
      ensureBlank();
      out.add(line.trimLeft());
      out.add('');
      continue;
    }

    if (isListLine(line)) {
      if (out.isNotEmpty &&
          out.last.trim().isNotEmpty &&
          !isListLine(out.last) &&
          !isHeadingLine(out.last)) {
        out.add('');
      }
      out.add(line);
      continue;
    }

    out.add(line);
  }

  final cleaned = <String>[];
  for (final line in out) {
    if (line.trim().isEmpty &&
        (cleaned.isEmpty || cleaned.last.trim().isEmpty)) {
      continue;
    }
    cleaned.add(line);
  }
  return cleaned.join('\n').trim();
}

/// AI 总结专用 Markdown 渲染：标题加粗、块间留白、列表与引用完整排版。
class AiMarkdown extends StatelessWidget {
  const AiMarkdown({
    Key? key,
    required this.data,
    this.baseFontSize = 14.5,
  }) : super(key: key);

  final String data;
  final double baseFontSize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final normalized = normalizeAiMarkdown(data);
    if (normalized.isEmpty) return const SizedBox.shrink();

    String html;
    try {
      html = md.markdownToHtml(
        normalized,
        extensionSet: md.ExtensionSet.gitHubFlavored,
        encodeHtml: false,
      );
    } catch (_) {
      html = '<p>${_escapeHtml(normalized).replaceAll('\n', '<br>')}</p>';
    }

    final fragment = html_parser.parseFragment(html);
    final base = TextStyle(
      fontSize: baseFontSize,
      height: 1.7,
      color: scheme.onSurface,
    );

    final blocks = <Widget>[];
    for (final node in fragment.nodes) {
      final block = _buildBlock(node, scheme, base);
      if (block != null) blocks.add(block);
    }
    if (blocks.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0) const SizedBox(height: 14),
          blocks[i],
        ],
      ],
    );
  }

  Widget? _buildBlock(
    dom.Node node,
    ColorScheme scheme,
    TextStyle base,
  ) {
    if (node is dom.Text) {
      final text = node.text.trim();
      if (text.isEmpty) return null;
      return Text(text, style: base);
    }
    if (node is! dom.Element) return null;

    final tag = node.localName;
    switch (tag) {
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final size = tag == 'h1'
            ? base.fontSize! + 5
            : tag == 'h2'
                ? base.fontSize! + 4
                : tag == 'h3'
                    ? base.fontSize! + 2.5
                    : base.fontSize! + 1;
        final style = base.copyWith(
          fontSize: size,
          fontWeight: FontWeight.bold,
          height: 1.4,
        );
        return Text.rich(
          TextSpan(
            style: style,
            children: node.nodes
                .map((c) => _inlineSpan(c, style, scheme))
                .toList(),
          ),
        );
      case 'p':
        return Text.rich(
          TextSpan(
            style: base,
            children: node.nodes
                .map((c) => _inlineSpan(c, base, scheme))
                .toList(),
          ),
        );
      case 'ul':
        return _buildList(node, false, scheme, base);
      case 'ol':
        return _buildList(node, true, scheme, base);
      case 'blockquote':
        return Container(
          padding: const EdgeInsets.only(left: 12),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: scheme.primary.withOpacity(0.55), width: 3),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final child in node.nodes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _buildBlock(child, scheme, base) ??
                      const SizedBox.shrink(),
                ),
            ],
          ),
        );
      case 'pre':
        final code = node.text.trimRight();
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.onSurface.withOpacity(
              scheme.brightness == Brightness.dark ? 0.10 : 0.06,
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text(
              code,
              style: TextStyle(
                fontSize: base.fontSize! - 1.5,
                height: 1.5,
                fontFamily: 'monospace',
                color: scheme.onSurface,
              ),
            ),
          ),
        );
      case 'hr':
        return Divider(
          height: 1,
          color: scheme.onSurface.withOpacity(0.14),
        );
      case 'table':
        // 总结里极少出现表格，退化为逐行文本，避免窄屏溢出。
        return Text(
          node.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
          style: base,
        );
      default:
        // div / section 等容器：如果内部是块级内容就逐个渲染，否则按行内文本处理。
        final hasBlock = node.nodes.any((n) =>
            n is dom.Element &&
            const {
              'p',
              'ul',
              'ol',
              'h1',
              'h2',
              'h3',
              'h4',
              'h5',
              'h6',
              'blockquote',
              'pre',
            }.contains(n.localName));
        if (hasBlock) {
          final children = <Widget>[];
          for (final child in node.nodes) {
            final w = _buildBlock(child, scheme, base);
            if (w != null) children.add(w);
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const SizedBox(height: 12),
                children[i],
              ],
            ],
          );
        }
        final spans = node.nodes
            .map((c) => _inlineSpan(c, base, scheme))
            .toList();
        if (spans.isEmpty) return null;
        return Text.rich(TextSpan(style: base, children: spans));
    }
  }

  Widget _buildList(
    dom.Element element,
    bool ordered,
    ColorScheme scheme,
    TextStyle base,
  ) {
    final items =
        element.children.where((c) => c.localName == 'li').toList();
    final rows = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      final li = items[i];
      final inlineNodes = <dom.Node>[];
      final nestedLists = <dom.Element>[];
      for (final child in li.nodes) {
        if (child is dom.Element &&
            (child.localName == 'ul' || child.localName == 'ol')) {
          nestedLists.add(child);
        } else {
          inlineNodes.add(child);
        }
      }
      final marker = ordered ? '${i + 1}.' : '•';
      final spans = inlineNodes
          .map((c) => _inlineSpan(c, base, scheme))
          .toList();
      rows.add(
        Padding(
          padding: EdgeInsets.only(bottom: i == items.length - 1 ? 0 : 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 22,
                child: Text(
                  marker,
                  style: base.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (spans.isNotEmpty)
                      Text.rich(TextSpan(style: base, children: spans)),
                    for (final nested in nestedLists)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: _buildList(
                          nested,
                          nested.localName == 'ol',
                          scheme,
                          base,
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: rows,
    );
  }

  InlineSpan _inlineSpan(
    dom.Node node,
    TextStyle style,
    ColorScheme scheme,
  ) {
    if (node is dom.Text) {
      return TextSpan(text: node.text, style: style);
    }
    if (node is! dom.Element) return const TextSpan();

    final tag = node.localName;
    var childStyle = style;
    switch (tag) {
      case 'strong':
      case 'b':
        childStyle = style.copyWith(fontWeight: FontWeight.bold);
        break;
      case 'em':
      case 'i':
        childStyle = style.copyWith(fontStyle: FontStyle.italic);
        break;
      case 'del':
      case 's':
      case 'strike':
        childStyle = style.copyWith(decoration: TextDecoration.lineThrough);
        break;
      case 'code':
        childStyle = style.copyWith(
          fontFamily: 'monospace',
          fontSize: (style.fontSize ?? baseFontSize) - 1,
          backgroundColor: scheme.onSurface.withOpacity(
            scheme.brightness == Brightness.dark ? 0.12 : 0.08,
          ),
        );
        break;
      case 'a':
        childStyle = style.copyWith(
          color: scheme.primary,
          decoration: TextDecoration.underline,
          decorationColor: scheme.primary.withOpacity(0.6),
        );
        break;
      case 'br':
        return const TextSpan(text: '\n');
    }

    final children = node.nodes
        .map((c) => _inlineSpan(c, childStyle, scheme))
        .toList();
    return TextSpan(style: childStyle, children: children);
  }

  static String _escapeHtml(String text) => text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}
