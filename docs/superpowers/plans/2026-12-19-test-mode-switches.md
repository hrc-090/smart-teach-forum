# 功能测试开关 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在论坛官网不可用时，用三个持久化开关让首页、个人主页和帖子详情改用内置示例数据。

**Architecture:** 新增纯本地 `TestFixtures` 数据源；`SettingsState` 持久化三个开关；首页、个人主页、帖子详情及其复用列表组件通过显式 `testData` 参数/设置读取切换数据源，并在测试模式阻断写请求。

**Tech Stack:** Flutter、Provider、SharedPreferences、flutter_test。

**Spec:** `docs/superpowers/specs/2026-12-19-test-mode-switches-design.md`

## Global Constraints

- 不引入新依赖。
- 测试模式不得发出网络请求或依赖网络图片。
- 开关默认关闭，键名保存在 `AppConfig`。
- 不改变非测试模式行为。

## Review Focus

- 关闭开关后恢复真实接口路径与原有交互。
- 测试首页点卡片在「测试帖子详情」关闭时仍进入测试详情。
- 未登录时也能从「我的」页功能测试卡片进入测试个人主页。
- 测试详情内的滚动、跳转、切换页签不触发网络；写操作有明确提示。
- 三个开关的重启持久化与默认值。

---

### Task 1: 设置持久化与内置示例数据

**Files:**
- Modify: `lib/core/config.dart`
- Modify: `lib/core/services/app_state.dart`
- Create: `lib/core/test_fixtures.dart`

**Interfaces:**
- Produces: `AppConfig.kTestHome` / `kTestUserProfile` / `kTestPostDetail`
- Produces: `SettingsState.testHome`, `testUserProfile`, `testPostDetail`, `testNotifications`, `testTags`; 对应 `setTestX(bool)`
- Produces: `TestFixtures.user`, `TestFixtures.posts`, `TestFixtures.reactions`, `TestFixtures.badges`, `TestFixtures.discussion`, `TestFixtures.discussions({String? author, String sort, bool commentsOnly = false, String? mentionedUserId, String? votedUserId})`

- [ ] **Step 1: 写设置持久化失败测试**

在 `test/test_mode_settings_test.dart` 中断言五个开关默认全为 false，分别置 true 后重新 `load()` 仍为 true。

- [ ] **Step 2: 实现配置键与 `SettingsState` 字段/读写**

在 `AppConfig` 增加三个键；`SettingsState.load()` 读取 `getBool(...) ?? false`；getter/setter 更新后 `notifyListeners()` 并写入 SharedPreferences。

- [ ] **Step 3: 创建本地示例数据**

`TestFixtures` 用 JSON:API `ApiDocument` 构造 `ForumUser`、`Tag`、`Discussion`、`Post`。示例包含：带身份组/简介/统计的测试用户、父子板块、多条不同排序属性的讨论、含标题/列表/引用/代码块的富文本首帖与多条回复、徽章与表情。所有头像、封面、徽章图片 URL 留空。

- [ ] **Step 4: 验证设置单元测试（本地不可运行，提交前并入 CI）**

Expected: 默认值、写入、重载均通过。

---

### Task 2: 功能测试卡片与入口

**Files:**
- Modify: `lib/features/profile/profile_page.dart`
- Modify: `lib/features/home/home_page.dart`

**Interfaces:**
- Consumes: `SettingsState` 测试字段、`TestFixtures.user`
- Produces: `ProfilePage` 的「功能测试」卡片及条件入口「打开测试个人主页」

- [ ] **Step 1: 在 `ProfilePage` 新增 `_buildTestModeCard()`**

卡片标题「功能测试」，三个 `SwitchListTile` 分别绑定三个开关并调用对应 setter；`testUserProfile` 为 true 时追加 `ListTile('打开测试个人主页')`，push `UserPage(user: TestFixtures.user, testData: true)`。

- [ ] **Step 2: 首页在 `testHome` 时隐藏签到横幅并给三个 `DiscussionList` 传 `testData: settings.testHome`**

顶部头像在 `testUserProfile` 为 true 时直接进入 `UserPage(user: TestFixtures.user, testData: true)`。

- [ ] **Step 3: 编写卡片测试**

`test/test_mode_widget_test.dart` 中渲染 `ProfilePage`（游客态），断言三个开关存在且默认关闭，点击后 `SettingsState` 值变化，开启测试个人主页后出现入口。

---

### Task 3: 列表与个人主页接入示例数据

**Files:**
- Modify: `lib/widgets/discussion_list.dart`
- Modify: `lib/widgets/post_list.dart`
- Modify: `lib/features/profile/user_page.dart`

**Interfaces:**
- `DiscussionList({..., bool testData = false})`
- `PostList({..., bool testData = false})`
- `UserPage({..., bool testData = false})`
- Consumes: `TestFixtures.discussions(...)`、`TestFixtures.posts`、`TestFixtures.badges`、`TestFixtures.user`

- [ ] **Step 1: `DiscussionList` 支持 `testData`**

`_refresh` 在 `testData` 时读取 `TestFixtures.discussions(author: widget.author, sort: widget.sort)`，不调用 `ForumService`；`_loadMore` 在 `testData` 时结束分页。`didUpdateWidget` 检测 `testData` 变化并刷新。卡片 `onTap` 在测试模式给 `DiscussionPage` 传 `testData: true`；作者点击给 `UserPage` 传 `testData: true`。

- [ ] **Step 2: `PostList` 支持 `testData`**

`_refresh` 在 `testData` 时使用 `TestFixtures.posts` 并按 `commentsOnly`、`mentionedUserId`、`votedUserId` 过滤，不请求接口；`_open` 给 `DiscussionPage` 传 `testData: true`。

- [ ] **Step 3: `UserPage` 支持测试模式**

`_testMode = widget.testData || context.read<SettingsState>().testUserProfile`；为 true 时 `_user = TestFixtures.user`，跳过 `_loadFullUser`，三个 Tab 的 `PostList`、`_BadgesTab` 与主题 `DiscussionList` 传 `testData: true`。`_BadgesTab` 增加 `testData` 并本地返回 `TestFixtures.badges`。

- [ ] **Step 4: 编写 `test/test_mode_widget_test.dart` 个人主页用例**

断言显示「测试用户」、简介与统计，切换「徽章」「主题」Tab 能看到示例徽章和示例讨论，全程 MockClient 请求数为 0。

---

### Task 4: 帖子详情接入示例数据与写操作拦截

**Files:**
- Modify: `lib/features/discussion/discussion_page.dart`
- Modify: `lib/features/profile/user_page.dart`（`UserPage(testData: true)` 调用链）

**Interfaces:**
- `DiscussionPage({..., bool testData = false})`
- Consumes: `SettingsState.testPostDetail`、`TestFixtures.discussion/posts/reactions`

- [ ] **Step 1: 增加 `testData` 字段与 `_testMode`**

`initState` 中 `_testMode = widget.testData || context.read<SettingsState>().testPostDetail`。测试模式下 `_bootstrap` 用 `TestFixtures.discussion` 与 `TestFixtures.posts`，`_loadReactions` 用 `TestFixtures.reactions`，`_loadTags` 直接返回。

- [ ] **Step 2: 屏蔽测试模式网络读路径**

`_refresh` 在测试模式重新应用示例数据；`_loadMore`、`_loadEarlier`、`_syncServerProgress` 在测试模式直接返回；`_jumpTo`、`_jumpToFloor` 的换页保留测试标志；`_openUser` 在测试模式进入测试个人主页。

- [ ] **Step 3: 拦截写操作**

新增提示辅助方法，测试模式下回复、投票、表情、编辑、删除、举报、关注设置显示「功能测试模式不提交操作」且不发请求。

- [ ] **Step 4: 编写首页到详情与详情直连测试**

- 开启 `testHome` 且关闭 `testPostDetail`，渲染 `HomePage`：显示示例讨论，MockClient 请求数为 0；点第一张卡片后进入 `DiscussionPage`，显示示例详情标题与正文/回复，仍为 0 请求。
- 开启 `testPostDetail` 直接渲染 `DiscussionPage(discussionId: 'real-id')`：显示示例详情，0 请求，底部楼层与第二个回复可见。

---

### Task 5: 全量验证

**Files:** 无新增。

- [ ] **Step 1:** 提交并推送 `upgrade/v1.8`，等待 GitHub Actions `Analyze` 与 `Build APK`。
- [ ] **Step 2:** 若测试/分析失败，修复后重新推送，直至两项全绿并回报链接。

### Task 6: 通知与板块测试开关

- `NotificationsPage` 读取 `testNotifications`：使用 `TestFixtures.notifications`，游客也能查看分类与示例列表；点通知进入 `testData: true` 的详情/个人主页；已读操作为本地状态。
- `TagsPage` 读取 `testTags`：使用 `TestFixtures.tags`，点击主/子板进入 `TagDiscussionsPage(testData: true)`，讨论列表使用示例数据。
- `TagDiscussionsPage` 增加 `testData` 并在测试模式禁用关注设置网络写操作。
- 在 `test_mode_widget_test.dart` 覆盖通知筛选、通知跳转、板块列表与子版讨论列表。


### Task 7: 阅读进度记忆与测试帖富内容

- `DiscussionPage` 测试模式不再忽略本地 `read_progress_{discussionId}`：滚动时照常写入 `SharedPreferences`，重新进入按 `saved + 1` 落位，`_syncServerProgress` 仍跳过测试模式。
- `TestFixtures` 主帖补充 BBCode 渲染结果（粗细斜体下划线删除线、引用、列表、警告框、折叠块、行内黑幕、代码块）以及 s9e 形态的哔哩哔哩视频和网易云音乐 iframe 嵌入。
- 新增 `test/test_mode_post_content_test.dart` 验证嵌入解析为 bilibili/netease 占位块、BBCode 块切分与页面渲染。
- 新增 `test/test_mode_read_progress_test.dart` 验证测试详情滚到底后保存本地进度、退出重进定位到上次楼层、全程 0 网络请求。


### Task 8: 首页三种置顶样式与测试帖提及

- `TestFixtures.discussions` 的示例数据覆盖 `isStickiest`（超级置顶，两枚针）、`isSticky`（普通置顶，一枚针）、`isTagSticky`（板块置顶，一枚针），并让三种样式在首页各排序页签的前三张卡片内出现。
- 测试帖正文加入 `UserMention`（@示例作者）与 `PostMention`（@回复用户 #2）s9e 渲染结果；测试模式点用户提及进入测试个人主页，点带 `data-id` 的楼层提及弹出原文预览弹窗并离线读取 fixture 目标楼层。
- 在 `test_mode_widget_test.dart` 断言首页三种置顶 Tooltip 均出现；在 `test_mode_post_content_test.dart` 断言提及渲染与点击回调。
