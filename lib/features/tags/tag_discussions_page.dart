import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/tag_subscription.dart';
import '../../widgets/discussion_list.dart';
import 'tag_subscription_sheet.dart';

/// 某个板块（标签）下的讨论列表。
class TagDiscussionsPage extends StatefulWidget {
  const TagDiscussionsPage({
    Key? key,
    required this.tag,
    this.testData = false,
  }) : super(key: key);

  final Tag tag;

  /// 功能测试模式：使用内置示例讨论，不请求接口。
  final bool testData;

  @override
  State<TagDiscussionsPage> createState() => _TagDiscussionsPageState();
}

class _TagDiscussionsPageState extends State<TagDiscussionsPage> {
  late Tag _tag;
  late TagSubscription _subscription;
  late final bool _testMode;

  @override
  void initState() {
    super.initState();
    var testMode = widget.testData;
    if (!testMode) {
      try {
        testMode = context.read<SettingsState>().testTags;
      } on ProviderNotFoundException {
        testMode = false;
      }
    }
    _testMode = testMode;
    _tag = widget.tag;
    _subscription = TagSubscription.fromApi(_tag.subscription);
  }

  /// 右上角入口：五档关注设置。选「隐藏」后这个板块会从「全部讨论」消失，
  /// 并出现在「我的 → 屏蔽列表」里。
  Future<void> _openSettings() async {
    if (_testMode) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('功能测试模式不提交操作')),
      );
      return;
    }
    if (!context.read<AuthState>().isLoggedIn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('登录后才能设置板块关注')),
      );
      return;
    }
    final result = await showTagSubscriptionSheet(context, _tag);
    if (!mounted || result == null) return;
    setState(() {
      _subscription = result;
      _tag = _tag.copyWithSubscription(result.apiValue);
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result == TagSubscription.hide
              ? '已隐藏「${_tag.name}」，可在「我的 → 屏蔽列表」里恢复'
              : '「${_tag.name}」的关注方式已设为「${result.label}」',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_tag.name),
        actions: [
          IconButton(
            tooltip:
                _subscription.isActive ? '关注设置：${_subscription.label}' : '关注设置',
            onPressed: _openSettings,
            icon: Icon(
              _subscription.isActive
                  ? _subscription.icon
                  : Icons.notifications_none_rounded,
            ),
          ),
        ],
      ),
      body: DiscussionList(tagSlug: _tag.slug, testData: _testMode),
    );
  }
}
