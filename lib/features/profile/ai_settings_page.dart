import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/config.dart';
import '../../core/logger.dart';
import '../../core/services/ai_service.dart';
import '../../core/services/app_state.dart';

/// AI 总结配置页：API Key、Base URL 与模型选择。
class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({Key? key}) : super(key: key);

  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _modelCtrl;

  bool _obscureKey = true;
  bool _saving = false;
  bool _loadingModels = false;
  bool _testing = false;
  bool _streamEnabled = true;
  String? _testResult;
  bool _testOk = false;
  List<String> _models = const [];

  static const List<String> _presetModels = [
    'gpt-4o-mini',
    'gpt-4o',
    'deepseek-chat',
    'deepseek-reasoner',
    'qwen-plus',
    'glm-4-flash',
  ];

  @override
  void initState() {
    super.initState();
    final settings = context.read<SettingsState>();
    _baseUrlCtrl = TextEditingController(text: settings.aiBaseUrl);
    _apiKeyCtrl = TextEditingController(text: settings.aiApiKey);
    _modelCtrl = TextEditingController(text: settings.aiModel);
    _streamEnabled = settings.aiStream;
  }

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final base = _baseUrlCtrl.text.trim();
    if (base.isNotEmpty) {
      final uri = Uri.tryParse(base);
      if (uri == null ||
          uri.host.isEmpty ||
          (uri.scheme != 'http' && uri.scheme != 'https')) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Base URL 需要以 http:// 或 https:// 开头')),
        );
        return;
      }
    }
    setState(() => _saving = true);
    try {
      await context.read<SettingsState>().setAiConfig(
            apiKey: _apiKeyCtrl.text,
            baseUrl: base,
            model: _modelCtrl.text,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('AI 设置已保存')),
      );
    } catch (e, s) {
      AppLogger.instance.swallow('ai_settings', '_save', e, s);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _setStream(bool value) async {
    setState(() => _streamEnabled = value);
    try {
      await context.read<SettingsState>().setAiStream(value);
    } catch (e, s) {
      AppLogger.instance.swallow('ai_settings', '_setStream', e, s);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存失败：$e')),
      );
    }
  }

  Future<void> _fetchModels() async {
    if (_loadingModels) return;
    final base = _baseUrlCtrl.text.trim();
    final key = _apiKeyCtrl.text.trim();
    if (base.isEmpty || key.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先填写 Base URL 和 API Key')),
      );
      return;
    }
    setState(() => _loadingModels = true);
    try {
      final list =
          await AiService.instance.listModels(baseUrl: base, apiKey: key);
      if (!mounted) return;
      setState(() => _models = list);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已获取 ${list.length} 个模型，可点击选择')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e')),
      );
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final msg = await AiService.instance.testConnection(
        baseUrl: _baseUrlCtrl.text,
        apiKey: _apiKeyCtrl.text,
        model: _modelCtrl.text,
      );
      if (!mounted) return;
      setState(() {
        _testOk = true;
        _testResult = msg;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testOk = false;
        _testResult = '$e';
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  List<String> _chipModels() {
    final seen = <String>{};
    final out = <String>[];
    for (final m in [..._models, ..._presetModels]) {
      if (seen.add(m)) out.add(m);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chips = _chipModels();
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 总结设置'),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: const Text('保存'),
          ),
        ],
      ),
      body: Theme(
        data: Theme.of(context).copyWith(
          // 与「编辑资料」页保持一致：卡片左右留白交给列表本身，不再叠一层
          // 全局 cardTheme 的 16 横向 margin，圆角 12、无描边。
          cardTheme: Theme.of(context).cardTheme.copyWith(
                margin: const EdgeInsets.symmetric(vertical: 6),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
        ),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: _baseUrlCtrl,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Base URL',
                        hintText: 'https://api.openai.com/v1',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _apiKeyCtrl,
                      obscureText: _obscureKey,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: 'API Key',
                        hintText: 'sk-...',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(_obscureKey
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined),
                          tooltip: _obscureKey ? '显示' : '隐藏',
                          onPressed: () =>
                              setState(() => _obscureKey = !_obscureKey),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _modelCtrl,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: '模型',
                        hintText: AppConfig.defaultAiModel,
                        border: const OutlineInputBorder(),
                        suffixIcon: _loadingModels
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(
                                  width: 18,
                                  height: 18,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                ),
                              )
                            : IconButton(
                                icon: const Icon(Icons.sync),
                                tooltip: '从接口获取模型列表',
                                onPressed: _fetchModels,
                              ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '选择模型',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final m in chips)
                          ChoiceChip(
                            label: Text(
                              m,
                              style: const TextStyle(fontSize: 12),
                            ),
                            selected: _modelCtrl.text.trim() == m,
                            onSelected: (_) {
                              setState(() => _modelCtrl.text = m);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Divider(height: 1),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: Icon(Icons.bolt, color: scheme.primary),
                      title: const Text(
                        '流式输出',
                        style: TextStyle(fontSize: 14),
                      ),
                      value: _streamEnabled,
                      onChanged: _setStream,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ElevatedButton.icon(
                      onPressed: _testing ? null : _testConnection,
                      icon: _testing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.wifi_tethering),
                      label: Text(_testing ? '测试中…' : '测试连接'),
                    ),
                    if (_testResult != null) ...[
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            _testOk
                                ? Icons.check_circle_outline
                                : Icons.error_outline,
                            size: 16,
                            color: _testOk ? Colors.green : scheme.error,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _testResult!,
                              style: TextStyle(
                                fontSize: 12,
                                color: _testOk ? Colors.green : scheme.error,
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
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving ? '保存中…' : '保存设置'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
