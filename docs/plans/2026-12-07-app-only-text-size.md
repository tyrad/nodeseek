# 全 App 文字只跟随 App 字号

## 目标

- 所有页面的文字只由「设置 → 字号」决定，不随系统文字大小（Dynamic Type）变化。
- App 字号为「标准」时，所有页面与改动前像素一致，默认用户无感。
- App 字号调大后，各页正文、标题、数值、按钮标题同步变大，不截断、不重叠，图标与点击区域保持原尺寸。

## 已完成的基础

| 提交 | 内容 |
| --- | --- |
| `a119091` | 首页列表、详情页头、热榜信息行只跟随 App 字号 |
| `93f5be2` | 窗口固定系统默认字号档（iOS 17+，即 App 最低版本）；`UIFont.preferredFont` / `UIFontMetrics` 全部改为按默认档取值 |
| `defcd7e` | 补齐跨行写法遗漏的 9 处 |

上述完成后，没有页面再随系统字号变化，但很多页面的字号是写死的：`systemFont(ofSize:)`、`AppTypography.preferredFont(...)`、系统列表单元格默认字体，调 App 字号时它们不变。本计划逐页把这些改成跟随 App 字号。

## 改法约定

- 固定字号 `systemFont(ofSize: n)` → `AppTypography.font(basePointSize: n)`；等宽数字用 `AppTypography.monospacedDigitFont`。
- 语义字体 `AppTypography.preferredFont(forTextStyle: s)` → `AppTypography.font(s)`（默认档字号 + App 偏移）。
- 系统样式列表（`UITableViewCell` 默认样式、`UIListContentConfiguration`）在 `cellForRowAt` 返回前调用 `AppTypography.applyTextSize(to:)`，按系统字体自带的语义样式换成 App 字号，页面自定义的字体不受影响。
- 字体集中在页面或视图的 `updateTextSize()`，首次布局调用一次。常驻页面（Tab 根页、侧栏、详情等设置页打开时仍在导航栈里的页面）再监听 `AppTextSizeSettings.didChangeNotification` 实时刷新；推入后才创建的页面下次打开即生效，不额外监听。
- 按钮配置在 `titleTextAttributesTransformer` 里读字号，刷新时调用 `setNeedsUpdateConfiguration()`。
- 按文字宽度写死的列宽按字号等比换算（如 `64 * size / 15`），默认档结果不变。
- 迁移处删除已无作用的 `adjustsFontForContentSizeCategory = true`。

## 不在范围

- 系统控件自身的文字：导航栏标题、底部 Tab 栏、系统弹窗、上下文菜单、搜索框占位文字、分段控件，以及 `titleForHeader/FooterInSection` 的分组标题和说明（系统在显示前才套字体，提前改字号会让多行说明与下一组重叠；自绘又无法与各系统版本的间距一致）。它们由系统绘制，保持系统默认档。
- 与上述系统控件同类的自绘导航：首页顶部分类栏、底部栏自定义页里的 Tab 栏预览。
- 「字体大小」调节行（标题、当前档位、滑块）：拖动时该行若跟着变高，滑块会在手指下移位；同页的预览已实时跟随。
- 新功能介绍页（WhatsNew）：一次性展示的插画式排版，按设计稿固定字号。
- 小组件：独立进程，按系统小组件规范显示。

## 页面顺序与影响范围

每页一个提交。步骤：改前截图（标准、+8）→ 修改 → 构建安装 → 改后截图 → 标准档逐像素比对为 0 → 查看 +8 无截断 → 相关单测 → 提交。

| # | 页面 | 主要文件 | 影响 |
| --- | --- | --- | --- |
| 1 | 我的 ✅ `c8ee2b2` | `Me/MeViewController.swift`，共享的 `UserProfileStatView`、`UserProfileProgressRow`、`AccountSwitchIconButton` | 资料卡、统计、等级进度、今日进度展开行、分组标题、列表行数值 |
| 2 | 通知 ✅ `8214917` | `Notification/NotificationViewController.swift` | 空态、加载中、未登录提示（单元格已跟随） |
| 3 | 侧栏与首页外框 ✅ `aa6d2b5` | `SideMenu/`、`PostList/Views/PostListSortToggleButton.swift`、`PostListComposeButton.swift`、`PostList/List/PostListView.swift` | 侧栏账号区与菜单、排序切换、发帖按钮、列表空态与错误态 |
| 4 | 设置及子页 ✅ `3e9367f` | `Settings/*`、`Layout/*`、`HotList/HotListSettingsViewController.swift`、`AutoCheckIn/AutoCheckInSettingsViewController.swift`、`Mail/SeekMailSettingsViewController.swift` | 设置列表行、外观、排序、分类、关注词、推送、存储分析、日志、布局选择、Tab 自定义 |
| 5 | 详情辅助 ✅ `20c9e56` | `PostDetail/` 下回复栏、分页、跳页、复制、链接选择、投票、星辰、楼中楼、入口提示、只看楼主横幅、导航作者标题 | 正文以外的详情页文字；跳页面板的格子、快捷按钮和标题区高度随字号增减，分页条按 App 字号判断是否重建按钮 |
| 6 | 私信 ✅ `c08857d` | `DirectMessages/*` | 气泡、时间、骨架、输入区原已按 App 字号，补上顶部对方名字与调试刷新条，去掉恒等的 UIFontMetrics 与系统字号档监听 |
| 7 | 用户空间 ✅ `fcbee6d` `567508e` `ce5dcb5` `adc26b3` | `UserContent/*` | 主页、README、关注/粉丝、鸡腿、星辰、收藏与收藏夹、屏蔽列表、评论分组；共用错误态随通知页一起刷新 |
| 8 | 最近浏览、搜索、热榜状态 ✅ `bd07cfb` | `RecentVisited/*`、`Search/*`、`HotList/HotListStateView.swift`、`HotListCell.swift` | 列表外的状态文字与用户搜索结果 |
| 9 | 发帖 ✅ `69059d3` | `NewDiscussion/*` | 标题、正文编辑、格式面板、链接栏、草稿条、发帖设置；导航栏的板块胶囊、发布按钮和编辑工具栏的「预览」保持系统默认字号 |
| 10 | 邮箱 ✅ `3ef7d81` | `Mail/SeekMailBindViewController.swift` | 绑定页与「获取 API Key」说明页；收件箱、详情、写信原已通过 `SeekMailFont` 跟随 |
| 11 | 账号与签到 ✅ `f063cc0` `f686dde` `eb862b1` | `Accounts/*`、`AutoCheckIn/AutoCheckInCoordinator.swift`、`CheckInStatistics/CheckInStatisticsViewController.swift`（SwiftUI） | 切换账号面板、添加账号提示、自动签到完成提示；签到统计原已按 App 字号，去掉恒等的 `@ScaledMetric` 与无障碍档两列分支，补上未登录提示；折线图坐标文字属于图形，保持固定 |
| 12 | 探针 ✅ `8c19c50` | `Probe/*` | 空态、无结果与出错提示、搜索栏、地球国家列表、添加与编辑探针页跟随 App 字号；监控卡片、概览卡、服务器详情属于仪表盘，数字与标签排得很密，+8 档会截断成「…」，保持固定 |
| 13 | 运行时公共视图与收尾 ✅ `dc45abc` `f8c8969` `66ccedc` | `AppRuntime/UI/BottomToast.swift`、`AppRuntime/Web/*`、`Me/ProfileEdit/ProfileEditViewController.swift`、`PostList/List/PostListView.swift` | 底部提示、网页验证页与登录页提示、资料编辑页出错态跟随 App 字号；首页列表去掉系统文字大小监听；图片加载失败占位高度参与正文测高，保持固定；`AppTypography` 现有接口都仍在使用，未删减；AGENTS.md 改为新的用法约定 |
| 14 | iOS 15/16 同样锁定系统字号 | `App/main.swift`、`App/AppDelegate.swift`、`App/SceneDelegate.swift` | 用 `UIApplication` 子类把 App 的系统字号档固定为默认档，替代仅 iOS 17+ 生效的窗口 traitOverrides；窗口的字号上下限对窗口自身无效，已实测排除 |
| 15 | 清理与检查 | 全局 | 删除系统超大字号专用的排版分支与字号档监听；固定字号统一改用 `AppTypography.font(exactPointSize:)` 等具名接口；新增 `AppTypographyGuardTests` 扫描源码，出现直接写的系统字体或系统字号档接口即失败 |
| 16 | 统一写法 | 按钮、SwiftUI | 按钮标题字体统一为 `configuration.setTitleFont(_:)`（替换 40 余处转换器闭包）；SwiftUI 增加 `Font.app` / `Font.fixed`，签到统计与新功能介绍页改用；检查测试覆盖按钮与 SwiftUI 写法 |

## 换算注意

- 旧写法 `UIFontMetrics.scaledFont` 会把 x.5 字号进位（13.5→14、16.5→17），换成 AppTypography 时基准取进位后的整数，标准档才和原来一致。
- `UIButton.Configuration` 未指定字体时：`.small` 为 15（副标题），`.medium`/`.large` 为 17（正文），转换器里按对应样式换成 App 字号。
- iOS 27 上普通系统字体（等宽、指定字重）的 `textStyle` 属性也有值，是 `CTFontRegularUsage` 一类字重用途，不是语义样式；`appFont(matching:)` 只认语义样式（`3c5b08e`）。

## 验证

- 截图存放在 `.build/text-size-shots/<页面>-compare.png`，四栏依次为：改前·标准、改后·标准、改前·+8、改后·+8。
- 标准档差异比例须为 0（忽略状态栏）；+8 档逐项检查截断、重叠、按钮可点。
- 只用测试账号浏览，不发帖、不评论、不改资料。
