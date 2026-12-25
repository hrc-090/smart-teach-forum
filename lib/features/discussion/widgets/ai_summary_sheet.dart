import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../core/logger.dart';
import '../../../core/services/ai_service.dart';
import '../../../core/services/app_state.dart';
import '../../../widgets/ai_markdown.dart';
import '../../profile/ai_settings_page.dart';

/// 打开 AI 总结面板；未配置 API 时引导用户前往设置。
Future<void> showAiSummarySheet(
  BuildContext context, {
  required String title,
  required String content,
}) async {
  final settings = context.read<SettingsState>();
  if (!settings.aiConfigured) {
    final navigator = Navigator.of(context);
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('尚未配置 AI 总结'),
        content: const Text(
          'AI 总结需要先填写 API Key、Base URL 并选择模型，配置会保存在本机。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('去配置'),
          ),
        ],
      ),
    );
    if (go != true) return;
    await navigator.push(
      MaterialPageRoute(builder: (_) => const AiSettingsPage()),
    );
    if (!navigator.mounted) return;
    if (settings.aiConfigured) {
      // 配置完成后直接继续总结。
      showModalBottomSheet<void>(
        context: navigator.context,
        isScrollControlled: true,
        constraints: const BoxConstraints(maxWidth: 760),
        backgroundColor: Colors.transparent,
        builder: (_) => AiSummarySheet(title: title, content: content),
      );
    }
    return;
  }

  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 760),
    backgroundColor: Colors.transparent,
    builder: (_) => AiSummarySheet(title: title, content: content),
  );
}

/// AI 总结底部面板。
class AiSummarySheet extends StatefulWidget {
  const AiSummarySheet({
    Key? key,
    required this.title,
    required this.content,
  }) : super(key: key);

  final String title;
  final String content;

  @override
  State<AiSummarySheet> createState() => _AiSummarySheetState();
}

class _AiSummarySheetState extends State<AiSummarySheet> {
  bool _loading = false;
  bool _streaming = false;
  bool _started = false;
  String? _summary;
  String? _error;
  StreamSubscription<String>? _streamSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  @override
  void dispose() {
    _streamSub?.cancel();
    super.dispose();
  }

  Future<void> _run() async {
    if (_loading || _streaming) return;
    final settings = context.read<SettingsState>();
    if (!settings.aiConfigured) {
      setState(() {
        _started = true;
        _error = '请先配置 API Key、Base URL 与模型';
      });
      return;
    }
    await _streamSub?.cancel();
    _streamSub = null;
    final useStream = settings.aiStream;
    setState(() {
      _started = true;
      _loading = true;
      _streaming = useStream;
      _error = null;
      _summary = null;
    });
    if (useStream) {
      _startStream(settings);
      return;
    }
    try {
      final result = await AiService.instance.summarize(
        title: widget.title,
        content: widget.content,
        baseUrl: settings.aiBaseUrl,
        apiKey: settings.aiApiKey,
        model: settings.aiModel,
      );
      if (!mounted) return;
      setState(() {
        _summary = result;
        _loading = false;
        _streaming = false;
      });
    } catch (e, s) {
      AppLogger.instance.swallow('ai_summary_sheet', '_run', e, s);
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
        _streaming = false;
      });
    }
  }

  void _startStream(SettingsState settings) {
    final buffer = StringBuffer();
    _streamSub = AiService.instance
        .summarizeStream(
      title: widget.title,
      content: widget.content,
      baseUrl: settings.aiBaseUrl,
      apiKey: settings.aiApiKey,
      model: settings.aiModel,
    )
        .listen(
      (delta) {
        if (!mounted) return;
        buffer.write(delta);
        setState(() {
          _summary = buffer.toString();
          _loading = false;
        });
      },
      onError: (Object e, StackTrace s) {
        AppLogger.instance.swallow('ai_summary_sheet', '_run', e, s);
        if (!mounted) return;
        setState(() {
          _loading = false;
          _streaming = false;
          _error = (_summary ?? '').trim().isEmpty ? '$e' : '输出中断：$e';
        });
      },
      onDone: () {
        if (!mounted) return;
        final text = (_summary ?? '').trim();
        setState(() {
          _loading = false;
          _streaming = false;
          if (text.isEmpty && _error == null) {
            _error = '模型没有返回总结内容，请更换模型后重试';
          }
        });
      },
      cancelOnError: true,
    );
  }

  Future<void> _copy() async {
    final text = _summary;
    if (text == null || text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('总结已复制')));
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const AiSettingsPage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxHeight = MediaQuery.of(context).size.height * 0.78;
    final bottomInset = MediaQuery.of(context).padding.bottom;

    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.onSurfaceVariant.withOpacity(0.3),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(
                children: [
                  Icon(Icons.auto_awesome, size: 20, color: scheme.primary),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'AI 总结',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (_summary != null && _summary!.isNotEmpty && !_streaming)
                    IconButton(
                      icon: const Icon(Icons.copy, size: 20),
                      tooltip: '复制总结',
                      onPressed: _copy,
                    ),
                  if (_started && !_loading && !_streaming)
                    IconButton(
                      icon: const Icon(Icons.refresh, size: 20),
                      tooltip: '重新生成',
                      onPressed: _run,
                    ),
                  IconButton(
                    icon: const Icon(Icons.settings_outlined, size: 20),
                    tooltip: 'AI 设置',
                    onPressed: _openSettings,
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottomInset),
                child: _buildContent(scheme),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(ColorScheme scheme) {
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Column(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              '正在阅读帖子并生成总结…',
              style: TextStyle(
                fontSize: 13,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    if (_error != null && (_summary == null || _summary!.isEmpty)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Column(
          children: [
            Icon(Icons.error_outline, size: 36, color: scheme.error),
            const SizedBox(height: 12),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: scheme.error, height: 1.5),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: _run,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('重试'),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: _openSettings,
                  icon: const Icon(Icons.settings_outlined, size: 18),
                  label: const Text('AI 设置'),
                ),
              ],
            ),
          ],
        ),
      );
    }
    if (_summary != null && _summary!.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.title.isEmpty ? '帖子总结' : widget.title,
            style: TextStyle(
              fontSize: 12,
              color: scheme.onSurfaceVariant,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 10),
          // 模型返回的总结是 Markdown，用专用渲染器保证标题加粗、段落间
          // 有空行，列表与引用块排版清晰。
          AiMarkdown(
            data: _summary!,
            baseFontSize: 14.5,
          ),
          if (_streaming) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '正在输出…',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, size: 16, color: scheme.error),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _error!,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: scheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      );
    }
    return const SizedBox(height: 80);
  }
}
