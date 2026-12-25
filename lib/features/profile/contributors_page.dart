import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/logger.dart';

/// 贡献者信息。
class _Contributor {
  const _Contributor({
    required this.name,
    required this.role,
    required this.github,
    required this.avatarAsset,
  });

  final String name;
  final String role;
  final String github;
  final String avatarAsset;
}

const List<_Contributor> _kContributors = [
  _Contributor(
    name: '许愿上上签',
    role: '项目总开发者',
    github: 'https://github.com/Zenoblue-moon',
    avatarAsset: 'assets/contributors/xuyuan.jpg',
  ),
  _Contributor(
    name: 'hrc-090',
    role: '金主霸霸',
    github: 'https://github.com/hrc-090',
    avatarAsset: 'assets/contributors/hrc.jpg',
  ),
];

/// 「贡献者」二级界面。
class ContributorsPage extends StatelessWidget {
  const ContributorsPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('贡献者')),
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
            for (final c in _kContributors)
              Card(
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _openGithub(c),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 30,
                          backgroundColor: scheme.surfaceVariant,
                          backgroundImage: AssetImage(c.avatarAsset),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                c.name,
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                c.role,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  Icon(Icons.link,
                                      size: 14, color: scheme.primary),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Text(
                                      c.github.replaceFirst(
                                          'https://github.com/', ''),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: scheme.primary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.open_in_new,
                            size: 18, color: scheme.onSurfaceVariant),
                      ],
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '感谢每一位为应用开发、测试与运营提供帮助的朋友。',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.6,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openGithub(_Contributor c) async {
    final uri = Uri.parse(c.github);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e, s) {
      AppLogger.instance.swallow('contributors_page', '_openGithub', e, s);
    }
  }
}
