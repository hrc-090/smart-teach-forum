import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../widgets/editor_tools.dart';
import '../../widgets/markdown_editor.dart';
import '../../widgets/markdown_preview.dart';
import '../../widgets/compose_actions.dart';
import '../auth/web_login_page.dart';
import '../../core/logger.dart';

/// 回帖页。
class ReplyPage extends StatefulWidget {
  const ReplyPage({
    Key? key,
    required this.discussionId,
    this.quoteContent,
    this.quoteAuthor,
    this.postId,
    this.editingPost,
  }) : super(key: key);

  final String discussionId;

  /// 用户在楼层里选中一段文字后点「引用」带进来的原文。
  ///
  /// 只有这条路径会填它。普通点「回复」时为空，回复框里就只带楼层提及。
  final String? quoteContent;
  final String? quoteAuthor;

  /// 被回复楼层的帖子 id，用于生成帖子提及（@xxx#p{id}）。
  final String? postId;

  /// 非空时进入「编辑回复」模式：预填原文，提交走 PATCH，成功后把
  /// 服务端返回的新楼层 pop 回去，由列表就地替换。
  final Post? editingPost;

  @override
  State<ReplyPage> createState() => _ReplyPageState();
}

class _ReplyPageState extends State<ReplyPage> {
  late final TextEditingController _contentCtrl;
  final GlobalKey<MarkdownEditorState> _editorKey =
      GlobalKey<MarkdownEditorState>();
  bool _submitting = false;

  /// 预览开关：打开后正文区换成渲染结果。
  bool _previewing = false;

  /// 是否已保存过草稿。存在时才显示「删除草稿」。
  bool _hasDraft = false;
  Timer? _draftTimer;

  String get _draftKey =>
      '${AppConfig.kDraftReplyPrefix}${widget.discussionId}';

  bool get _isEditing => widget.editingPost != null;

  @override
  void initState() {
    super.initState();
    _contentCtrl = TextEditingController();
    if (_isEditing) {
      // 编辑模式用原文回填，不读草稿：草稿是「新回复」的，混进来会串内容。
      final raw = widget.editingPost!.rawContent ?? '';
      _contentCtrl.text = raw;
      _contentCtrl.selection =
          TextSelection.collapsed(offset: _contentCtrl.text.length);
    } else {
      _restoreDraft();
      _contentCtrl.addListener(_scheduleDraftSave);
    }
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _contentCtrl.dispose();
    super.dispose();
  }

  /// 恢复该讨论下未发送的回复草稿；无草稿则填入默认的楼层提及。
  Future<void> _restoreDraft() async {
    String draft = '';
    try {
      final prefs = await SharedPreferences.getInstance();
      draft = prefs.getString(_draftKey) ?? '';
    } catch (e, s) {
      AppLogger.instance.swallow('reply_page', '_restoreDraft', e, s);
      // 忽略。
    }
    if (!mounted) return;

    // 这次带进来的楼层提及（选中楼层点「引用」时生成）。
    final incoming = _buildContent();
    String text;
    if (draft.trim().isEmpty) {
      text = incoming;
    } else if (incoming.trim().isEmpty || draft.contains(incoming.trim())) {
      // 没有新提及，或草稿里已经有这同一段，直接用草稿，避免重复贴。
      text = draft;
    } else {
      // 已有草稿 + 这次又 @ 了别的楼层：追加到末尾。
      // 用户常常 @ 一层、返回、再 @ 另一层，攒着一起发。
      final tail = draft.endsWith('\n') ? '' : '\n\n';
      text = '$draft$tail$incoming';
    }
    setState(() {
      _contentCtrl.text = text;
      // 只有真正读到草稿才算「已有草稿」；默认的提及是自动生成的，不算。
      _hasDraft = draft.trim().isNotEmpty;
    });
    _contentCtrl.selection = TextSelection.collapsed(offset: text.length);
  }

  void _scheduleDraftSave() {
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 600), _saveDraft);
  }

  Future<void> _saveDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final text = _contentCtrl.text;
      if (text.trim().isEmpty) {
        await prefs.remove(_draftKey);
      } else {
        await prefs.setString(_draftKey, text);
      }
      final has = text.trim().isNotEmpty;
      if (mounted && has != _hasDraft) {
        setState(() => _hasDraft = has);
      }
    } catch (e, s) {
      AppLogger.instance.swallow('reply_page', '_saveDraft', e, s);
      // 忽略。
    }
  }

  Future<void> _clearDraft() async {
    _draftTimer?.cancel();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_draftKey);
      if (mounted) setState(() => _hasDraft = false);
    } catch (e, s) {
      AppLogger.instance.swallow('reply_page', '_clearDraft', e, s);
      // 忽略。
    }
  }

  /// 删除草稿前二次确认。确认后清空草稿并重置为默认的楼层提及。
  Future<void> _confirmClearDraft() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除草稿？'),
        content: const Text('已自动保存的回复内容会被清空，且无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(ctx).colorScheme.error,
            ),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _clearDraft();
    if (!mounted) return;
    // 回到默认的提及模板，而不是留一个空输入框。
    final text = _buildContent();
    setState(() {
      _contentCtrl.text = text;
      _contentCtrl.selection = TextSelection.collapsed(offset: text.length);
    });
  }

  /// 楼层提及（如 @"rsy"#p46054）。
  String get _mention {
    final author = widget.quoteAuthor;
    if (widget.postId == null || widget.postId!.isEmpty) return '';
    final name = (author != null && author.isNotEmpty) ? author : '楼层';
    // 显示名可能带引号，会把 `@"..."#p` 的语法截断。
    return '@"${name.replaceAll('"', "'")}"#p${widget.postId}';
  }

  /// 引用块（`> ` 前缀的 Markdown 引用）。
  ///
  /// 只有 `quoteContent` 有值时才生成，也就是「选中一段文字再点引用」
  /// 这一条路径。普通回复不会带引用块。
  String get _quote {
    final q = widget.quoteContent;
    if (q == null || q.isEmpty) return '';
    return q.split('\n').map((l) => '> $l').join('\n');
  }

  /// 自动填进正文的内容：楼层提及 + 选中的引用块。
  String _buildContent() {
    final parts = <String>[];
    if (_mention.isNotEmpty) parts.add(_mention);
    if (_quote.isNotEmpty) parts.add(_quote);
    return parts.isEmpty ? '' : '${parts.join('\n\n')}\n\n';
  }

  Future<void> _submit() async {
    if (!context.read<AuthState>().isLoggedIn) {
      final ok = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (_) => const WebLoginPage()),
      );
      if (ok != true) return;
      if (!mounted) return;
    }

    final content = _contentCtrl.text.trim();
    if (content.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_isEditing ? '内容不能为空' : '请输入回复内容')));
      return;
    }

    setState(() => _submitting = true);
    try {
      if (_isEditing) {
        final updated = await ForumService.instance
            .updatePost(widget.editingPost!.id, content);
        if (!mounted) return;
        // 服务端返回 204 时 updated 为 null，用本地内容兜底：保存确实成功，
        // 不能因为拿不到新楼层就报「保存失败」。
        Navigator.of(context)
            .pop(updated ?? widget.editingPost!.copyWithContent(content));
        return;
      }
      await ForumService.instance.createPost(
        discussionId: widget.discussionId,
        content: content,
      );
      await _clearDraft();
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${_isEditing ? '保存' : '回复'}失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: '关闭',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(_isEditing ? '编辑回复' : '回复'),
        actions: [
          // 编辑模式没草稿（直接读原文），不显示删除入口。
          if (_hasDraft && !_isEditing) ...[
            ComposeBarButton(
              label: '删除草稿',
              icon: Icons.delete_outline,
              danger: true,
              onPressed: _confirmClearDraft,
            ),
            const SizedBox(width: 8),
          ],
          ComposeBarButton(
            label: _previewing ? '继续编辑' : '预览',
            onPressed: () => setState(() => _previewing = !_previewing),
          ),
          const SizedBox(width: 8),
          ComposeBarButton(
            label: _isEditing ? '保存' : '回复',
            filled: true,
            busy: _submitting,
            onPressed: _submitting ? null : _submit,
          ),
          const SizedBox(width: 12),
        ],
      ),
      // 与发帖页统一的版式：正文占满剩余高度，工具条贴底。
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            // 整页可点：回复页正文区留白很大，正文短的时候下面一大片
            // 空白点下去没反应，得精准戳到文字才进得了输入框。这里整块
            // 铺一层点击，点哪都能开始打字。
            //
            // 用 behavior: translucent 是为了不挡掉里面已有的手势
            // （长按选中文字、滚动、预览里的链接点击都要照常）。
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () {
                if (_previewing) return;
                _editorKey.currentState?.focus();
              },
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_previewing)
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _contentCtrl,
                        builder: (context, value, _) {
                          if (value.text.trim().isEmpty) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Text(
                                '还没有内容可预览',
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 14,
                                ),
                              ),
                            );
                          }
                          return MarkdownPreview(controller: _contentCtrl);
                        },
                      )
                    else
                      MarkdownEditor(
                        key: _editorKey,
                        controller: _contentCtrl,
                        hint: _isEditing ? '修改回复内容…' : '输入回复内容…',
                        showToolbar: false,
                        borderless: true,
                        // 和发帖页一致：默认 6 行，内容变长自动增高。
                        minLines: 6,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      // bottomNavigationBar 不随键盘上移：Scaffold 里 resizeToAvoidBottomInset
      // 只压缩 body，底栏坐标始终按 size.height 算，键盘会直接盖住工具栏。
      // 这里按键盘高度补足底部内边距，把工具栏顶到键盘上方。
      bottomNavigationBar: AnimatedPadding(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: _buildToolbar(scheme),
      ),
    );
  }

  /// 底部工具栏：与发帖页保持同一套按钮和顺序。
  Widget _buildToolbar(ColorScheme scheme) {
    // 键盘弹起时底部空间已经由外层 AnimatedPadding 让出，这里再让 SafeArea
    // 加一遍手势区就会多出一截空白。
    final kb = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      top: false,
      bottom: kb == 0,
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surface,
          border: Border(
            top: BorderSide(color: scheme.onSurface.withOpacity(0.12)),
          ),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            children: [
              _toolItem(Icons.title, '标题',
                  () => _editorKey.currentState?.insertLinePrefix('# ')),
              _toolItem(Icons.format_bold, '粗体', () => _wrap('**')),
              _toolItem(Icons.format_italic, '斜体', () => _wrap('_')),
              _toolItem(Icons.format_strikethrough, '删除线', () => _wrap('~~')),
              _toolItem(Icons.format_quote, '引用',
                  () => _editorKey.currentState?.insertBlockPrefix('> ')),
              _toolItem(Icons.visibility_off_outlined, '黑幕',
                  () => _editorKey.currentState?.insertSpoiler()),
              _toolItem(Icons.code, '行内代码', () => _wrap('`')),
              _toolItem(Icons.link, '链接',
                  () => _editorKey.currentState?.insertLink()),
              _toolItem(Icons.image_outlined, '图片',
                  () => _editorKey.currentState?.pickAndUploadImage()),
              _toolItem(Icons.format_list_bulleted, '无序列表',
                  () => _editorKey.currentState?.insertBlockPrefix('- ')),
              _toolItem(
                  Icons.format_list_numbered,
                  '有序列表',
                  () => _editorKey.currentState
                      ?.insertBlockPrefix('', numbered: true)),
              _toolItem(Icons.alternate_email, '提及',
                  () => _editorKey.currentState?.insertAtCursor('@')),
              _toolItem(Icons.emoji_emotions_outlined, '表情', _insertEmoji),
              _toolItem(Icons.more_horiz, '更多', _showMoreTools),
            ],
          ),
        ),
      ),
    );
  }

  void _wrap(String marker, {String placeholder = '文字'}) {
    _editorKey.currentState
        ?.wrapSelection(marker, marker, placeholder: placeholder);
  }

  Future<void> _insertEmoji() async {
    final picked = await showEmojiPicker(context);
    if (picked == null || !mounted) return;
    // 前后缀为空就等同于在光标处插入文字。
    _editorKey.currentState?.wrapSelection('', '', placeholder: picked);
  }

  Future<void> _showMoreTools() async {
    final action = await showMoreTools(context);
    if (action == null || !mounted) return;
    final editor = _editorKey.currentState;
    if (editor == null) return;
    // 代码块和分隔线要独占一行，否则会粘在上一段末尾。
    if (action == '```' || action == '---') {
      editor.wrapSelection('\n$action\n', '\n',
          placeholder: action == '```' ? '代码' : '');
      return;
    }
    if (action == 'sub') {
      editor.wrapSelection('[sub]', '[/sub]', placeholder: '文字');
      return;
    }
    // 折叠块是站点的 BBcode 语法 `[details=标题]内容[/details]`。
    // 早先直接把 `details` 交给 _wrap，会插成 `detailsdetails`。
    if (action == 'details') {
      editor.wrapSelection('[details=标题]', '[/details]', placeholder: '内容');
      return;
    }
    _wrap(action);
  }

  Widget _toolItem(IconData icon, String label, VoidCallback onTap) {
    // 图标下面的功能名，和发帖页共用 设置 → 外观 里的同一个开关。
    //
    // 这里原本是纯图标 + Tooltip：工具栏一排方块，不熟悉的按钮（「黑幕」
    // 「剧透」这些站点特有的）只能长按看提示，设置里那个开关对回复页
    // 也不起作用。两边工具栏本来就是同一套按钮，样式必须跟着设置走。
    final showLabels = context.watch<SettingsState>().toolbarLabels;
    return Tooltip(
      message: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: showLabels ? 8 : 10,
            vertical: showLabels ? 6 : 8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 21),
              if (showLabels) ...[
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10, height: 1.1),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
