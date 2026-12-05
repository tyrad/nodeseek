# NodeSeek 原生私信聊天调研与实施计划

2026-12-04 · App 代码基线 `9d34043`

[#32](https://github.com/tyrad/nodeseek/issues/32) 要求从通知的私信列表、用户主页和头像菜单进入同一个原生页面，支持一对一文本聊天。首版验收包含发起首次会话、读取历史、接收更新、发送失败重试、按服务端结果刷新未读状态，以及普通 iPhone 和 Duo 上的输入体验。本轮交付为调研和实施计划。

## 可行性结论

原生一对一文本聊天可沿用通知模块及 App 登录态。12 月 5 日已使用 Swift `URLSession` 直接发送纯文本与 Markdown，POST 需携带站点同源的 `Origin`。网页使用会话接口整批读取，首版可在响应覆盖的记录内分批展示较早消息，靠前台刷新发现新消息，并按网页的规则提交已读。服务端决定发送资格，本轮已观察到账号等级不足时即使有既有会话也会被拒绝。服务器单次返回的历史上限仍待确认。 [官网私信脚本](https://www.nodeseek.com/static/js/notification.12b48cfc3f5f38b8fc9d.js)

## 网站请求与行为

调研使用获准的两个测试账号，以下以虚构 UID `10001`、`10002` 与消息编号表示请求和记录。网页入口为 `/notification#/message?mode=talk&to=<对方 UID>`。软件行为来自 2026-12-04 站点实际下发的通知脚本和浏览器会话观测。 [官网通知页](https://www.nodeseek.com/notification) · [官网私信脚本](https://www.nodeseek.com/static/js/notification.12b48cfc3f5f38b8fc9d.js)

| 操作 | 请求与触发 | 证据 |
| --- | --- | --- |
| 打开会话 | `GET /api/notification/message/with/10002`，路径参数为对方 UID，无查询参数。成功返回 `success`、`msgArray`、`talkTo`。 | 已登录浏览器读取，官网脚本吻合。 |
| 加载更早消息 | 官网在会话响应内展示消息，滚到顶端没有即刻发出历史请求。以两条记录测试，分别加 `?page=2&limit=1` 和 `?before=7002&limit=1`，响应均为 HTTP 200，返回的 ID 序列与无参数一致。 | 官网脚本、浏览器动作和请求对比。尚未找到可用的服务器分页，历史上限未知。 |
| 发现新消息 | 进入会话即读取，打开期间以 `requestAnimationFrame` 驱动约每 10 秒重新读取，返回列表或退出停止该会话轮询。发送后也重新读取。 | 官网脚本。乙一直停留在原网页会话，甲再次发送后约 7 秒，乙的下一次无参数 GET 读到新消息。 |
| 发送文本 | `POST /api/notification/message/send`，请求 JSON 示例为 `{"receiverUid":10002,"content":"测试 & + 🙂\n第二行","markdown":false}`。成功回 HTTP 200 `{"success":true}`，然后从会话读取新消息 ID。 | 甲发给乙成功，中文、换行、`&`、`+` 和表情按原文往返，记录出现一次。乙向甲回复收到 HTTP 200 `{"success":false,"message":"用户等级过低，无法发起私信"}`，输入保留，甲的历史无该条消息。 |
| 标记已读 | 会话读取后，官网筛选 `viewed === 0` 且接收者为当前账号的消息，发送 `POST /api/notification/message/markViewed`，请求 JSON 示例为 `{"messages":[7001,7002]}`。 | 第一条测试消息在收件方单独请求历史后仍未读，打开网页会话才变为已读。第二条由轮询读到时为 `viewed:0`，网页随后携该 ID 提交一次，HTTP 200；回读会话和摘要均为 `viewed:1`。 |
| 登录失效 | 会话读取在无账号 Cookie 时返回 HTTP 500，响应 JSON 为 `{"message":"USER NOT FOUND","status":404,"success":false}`。 | 隔离会话实测。解析该业务错误后再处理通用 HTTP 错误。 |

`msgArray` 中每条消息的 `id`、`receiver_id`、`sender_id`、`viewed`、`is_markdown` 为数字，`content` 为字符串，`created_at` 为带小数秒的 ISO 8601 UTC 时间。最终实测的三条记录按数字 `id` 严格递增且互不重复。`talkTo.member_id` 与 `talkTo.member_name` 可用于核对会话对象和显示名。发送后的摘要 `max_id` 与对应新消息的 `id` 一致。下面是替换过账号、编号和正文的最小成功响应。

```json
{
  "success": true,
  "msgArray": [
    {
      "id": 7002,
      "receiver_id": 10001,
      "sender_id": 10002,
      "viewed": 0,
      "is_markdown": 0,
      "content": "测试回复",
      "created_at": "2026-12-04T02:30:00.123Z"
    }
  ],
  "talkTo": { "member_id": 10002, "member_name": "示例用户乙" }
}
```

12 月 4 日在这两个账号的既有会话写入两条甲发给乙的测试消息。乙重新打开会话后，新的测试消息各出现一次。乙的反向发送请求被等级规则拒绝，甲的历史中无对应记录。首次联系时的空历史响应、双方都有资格时的双向成功发送仍待验证。样例的账号、消息编号和正文均为虚构。 [#32](https://github.com/tyrad/nodeseek/issues/32)

## 12 月 5 日补充验证

### 原生 HTTP 直发

用 macOS 上的 Swift `URLSession` 探针，复用两个专用测试设备中已登录的会话 Cookie，并发往同一个测试会话。按 App 的 JSON 请求头发送时，站点返回 HTTP 403，回读历史未写入测试消息。补上与官网同源请求一致的 `Origin: https://www.nodeseek.com` 后，甲分别发送一条纯文本和一条 Markdown，两次均收到 HTTP 200 `{"success":true}`，回读历史各出现一次，`is_markdown` 分别为 `0` 和 `1`。测试请求使用普通 JSON 和登录 Cookie，未启动 WebView 或注入 JS。App 集成后仍需从 iOS 测试设备验证 Cookie 同步与实际发送。

### 已读触发与跨端

| 状态 | 网页行为与实测结果 |
| --- | --- |
| 收到新消息时停在会话列表 | 两个浏览器客户端以同一个收件账号停在私信列表。发送后读取摘要和历史，测试消息均为 `viewed:0`，两端均未提交标记请求。 |
| 点击进入该会话 | 网页成功拉取历史时，从返回记录中选取发给当前用户且 `viewed:0` 的 ID，提交 `POST /api/notification/message/markViewed`。实测捕获到该请求，另一客户端随后刷新列表时看到 `viewed:1`。 |
| 当前会话打开时收到新消息 | 新消息在下一轮 HTTP 轮询中以 `viewed:0` 返回，网页立即针对该 ID 提交已读，响应 HTTP 200。关闭聊天的另一客户端没有写入，刷新摘要后同样看到 `viewed:1`。 |

网页的触发点是已打开会话读到未读记录，按返回的记录 ID 批量提交，无需逐条滚到消息位置。两浏览器客户端证实同一账号刷新后共享服务端已读状态。iOS 系统推送到达和另一设备界面自动刷新的时机需单独验证。原生页可在可见会话首次读取或轮询成功后同步已读；停在列表、其他会话或后台时，收到推送只作为刷新信号。 [官网私信脚本](https://www.nodeseek.com/static/js/notification.12b48cfc3f5f38b8fc9d.js)

### Markdown 与图片

| 内容 | 网页与接口行为 |
| --- | --- |
| 多行纯文本 | `markdown:false` 按原文存储，收件方网页把正文中的图片语法显示为普通文本。 |
| Markdown | 网页有 Markdown 开关。`markdown:true` 会把正文源文本和 `is_markdown:1` 一起返回。实测网页渲染了粗体、行内代码和 `![说明](https://example.com/image.png)` 图片语法。实际探针使用 NodeSeek 自己的公开图标，确认网页解码出真实图片。 |
| 图片文件与附件 | 点网页 Markdown 工具栏的「图片」会直接在编辑器插入图片语法。纯文本和 Markdown 两种模式均未出现文件选择控件。已验证的 POST 只提交 `receiverUid`、`content` 和 `markdown`，内嵌图通过正文中的 URL 读取。私信附件上传及收件人访问权限仍未验证。 |

原生私信统一发送 `markdown:true`，读取历史时按 `is_markdown` 区分两种格式。输入区复用 NodeImage 上传，也支持粘贴已有的 HTTPS 图片链接。图片放在输入框上方，可预览或移除，发送时再把对应的 Markdown 图片语法加入正文。缩略图和大图共用无账号 Cookie 的下载路径，下载期间检查字节上限，展示前按目标尺寸解码。 [原生 Markdown 解析](../../nodeseek/SharedCore/Markdown/CommentReplyRelationParser.swift#L110) · [NodeImage 上传](../../nodeseek/Features/PostDetail/NodeImage/NodeImageUploadClient.swift#L104)

## App 现状与接入点

| 位置 | 当前行为与接入要点 |
| --- | --- |
| 通知 → 私信 | `NodeSeekNotificationClient` 读取 `GET /api/notification/message/list` 的 `msgArray`。摘要含最后一条消息的正文、收发方、时间、`max_id` 和 `viewed`。点击未读行先提交 `max_id` 已读，再打开 `/notification#/message?mode=talk&to=<UID>`。当前 UID 异步读入，缺失时 `participantID` 默认返回发送方。改为原生入口时，先取得当前登录 UID、确认摘要属于该账号，再解析对方 UID。 [请求](../../nodeseek/Features/Notification/NodeSeekNotificationClient.swift#L94) · [摘要模型](../../nodeseek/Features/Notification/NodeSeekNotificationRecords.swift#L195) · [列表入口](../../nodeseek/Features/Notification/NotificationViewController.swift#L741) |
| 用户主页与头像菜单 | 用户主页的「私信」调用 `UserAvatarMenu.openMessage`；头像菜单把长按时捕获的目标 UID 传给同一方法。头像菜单已要求登录且目标为他人。两处可直接转到统一会话入口，在真正点击和发请求时再次确认活动会话。 [用户主页](../../nodeseek/Features/UserContent/UserProfileViewController.swift#L603) · [头像菜单](../../nodeseek/Features/UserContent/UserAvatarMenu.swift#L23) · [共同入口](../../nodeseek/Features/UserContent/UserAvatarMenu.swift#L89) |
| 登录与切换账号 | `NodeSeekCookieSession` 可将当前 WebView Cookie 同步到 URLSession，已有通知列表和 WebView 写入各有调用先例。切号先轮换 `CurrentAccountStore.sessionID`、清理现有 WebView 和会话缓存，再替换 Cookie 和根界面。在途请求绑定活动 `sessionID`、当前 UID 和对方 UID。会话变化时作废旧结果，过渡期间禁止写入。草稿在 App 进程内按当前 UID 和对方 UID 保存，同一账号重新登录后可以恢复。登录交互可复用 `LoginWebViewController`。 [Cookie 会话](../../nodeseek/AppRuntime/Web/NodeSeekCookieSession.swift#L51) · [切号流程](../../nodeseek/Features/Accounts/AccountSwitchCoordinator.swift#L408) · [通知登录入口](../../nodeseek/Features/Notification/NotificationViewController.swift#L385) |
| 已读与计数 | 原生通知已支持私信 `POST /api/notification/message/markViewed`，通过 `messages` 数组提交记录编号，另有 `?all=true` 的显式批量操作。列表返回时重读摘要和未读数，前台推送也能触发刷新。聊天内按网站实测规则更新已读后，摘要、数量与角标继续由服务端刷新；已有 `confirmedReadIDs` 用于挡住迟到的列表响应。 [请求编码](../../nodeseek/Features/Notification/NodeSeekNotificationClient.swift#L373) · [页面返回刷新](../../nodeseek/Features/Notification/NotificationViewController.swift#L92) · [迟到响应处理](../../nodeseek/Features/Notification/NotificationViewController.swift#L305) |
| 系统推送与网页入口 | 私信推送的现有 `mode=talk` 路由仍走网页，涉及新旧推送类型。#32 首版有三个明确入口，实施时保留通知页网页按钮和目前的推送路径，将现有推送回归列入验收。App 前台推送通知可作为可见会话的一次刷新信号，仍需从服务端读取该会话。 [推送解析](../../nodeseek/SharedCore/Domain/PushNotificationRoute.swift#L43) · [推送导航](../../nodeseek/App/PushNotificationDeepLink.swift#L77) · [前台通知](../../nodeseek/App/AppDelegate.swift#L61) |

## 聊天页概念图

![原生私信的历史阅读和发送失败状态](assets/32-native-direct-message-concept.png)

- **左图 · 阅读历史。** 顶栏只显示返回和对方昵称，用气泡对齐区分收发方。向上补入较早消息时保持第一条可见消息的位置。读历史期间收到新消息时保留滚动位置，点「最新消息」回到底部。
- **右图 · 编辑与重试。** 多行输入栏贴着系统键盘上沿，保留输入文字、选字和换行空间。可重试的发送失败保留正文，原提交按钮切换为「重试」。站点明确拒绝时展示具体原因。
- 首次联系沿用同一个输入栏。Duo 开合沿用当前会话、草稿和滚动位置；图中键盘是示意，实际使用系统键盘。 [Apple 多行输入指引](https://developer.apple.com/design/human-interface-guidelines/text-views) · [Apple 暗色模式指引](https://developer.apple.com/design/human-interface-guidelines/dark-mode)

<details>
<summary>内置图像生成工具的提示词</summary>

生成稿

```text
Use case: ui-mockup. Generate a high-fidelity, front-on product design study for the NodeSeek iOS client's proposed native one-to-one private chat page. One landscape 3:2 image on a solid neutral warm-gray canvas, with two flat, equally sized iPhone app screenshots presented side by side, vertically aligned, with restrained margins and a narrow gutter. Full screens unclipped with softly rounded screen corners and a thin graphite outline, no perspective, no 3D props. Use an ordinary iPhone screen proportion for both. The image is a design mockup and should be easy to read at normal width. No outer annotations, diagrams, labels or background illustrations.

Build a compact original UIKit-like forum UI, distinct from Apple's Messages. Natural Chinese iOS typography, a simple one-line compact native nav bar with back chevron and centered “林舟” in semibold, hairline separators, and standard iOS safe areas. No avatars, no redundant labels, no tab bar, no profile controls, no stickers, no attachments, no read receipts. Outgoing bubbles are right aligned in a muted light-blue fill with dark text (deep desaturated navy with white text in dark mode); incoming bubbles are leading aligned in neutral gray; use modest continuous corners, no comic tails; same UI structure in both. Light appearance on the left, dark appearance on the right. Blue accent only for tap targets. Use fictional text; ensure these short Simplified Chinese strings are rendered verbatim and legibly.

Left screen: white system background. User is reading earlier messages. Place a small blue text-only “加载更早消息” centered at the top of the scroll area, then a subdued centered date separator “昨天 19:42”. Show a realistic vertically spaced transcript of six compact bubbles with alternating alignment, each one or two lines. In chronological order, incoming “你试过新的备份脚本吗？”, outgoing “试过了，昨晚跑完了。”, incoming “日志里有跳过的文件吗？”, outgoing “有两个临时文件，预期内。”, incoming “好，我明天也跑一遍。” outgoing “有问题就发我。” Align the low-emphasis “↓ 最新消息” capsule near the trailing edge above the composer, with room around it, implying newer messages arrived while reading history. Composer pinned to bottom with a subtle top divider, plain light filled editable area placeholder “输入私信”, and a separate small round disabled send button with an SF-like up arrow. Keyboard hidden. Use tight but comfortably legible layout, transcript takes most of the screen.

Right screen: near-black system background, muted dark neutral separator, body text with comfortable contrast. Show just the last four bubbles of the same transcript, correctly aligned, with calm spacing. At bottom show a focused multiline composer, fully visible immediately above an iOS-style dark system Pinyin QWERTY keyboard. Composer contains exactly two lines of draft, “我再跑一遍” and “结果发你”, with a blue caret on the second line. A small, plain inline status “发送失败” in subdued warm red sits directly above composer at leading edge, paired with a blue “重试” action on the same row at the far right. Separate clearly visible blue circle with white up arrow on right of the composer. Keyboard has a compact Chinese candidate strip, credible gray QWERTY keys in normal rows, space and return; allow safe-area home indicator. The draft, failure status, retry and send control are all above and never overlapped by the keyboard.

Take special care to typeset every Chinese UI label cleanly. Design-review quality from a real product team, well-proportioned screens, compact UI with no extra text, smart watch, brand logo, marketing tagline, gradients, glow, gradients or watermark.
```

定稿调整

```text
Use case: precise-object-edit. Make one localized correction to this existing NodeSeek native chat concept board. Preserve the two screens, all transcript content, canvas, typography, margins, colors, left screen, keyboard, input draft and every detail except the alternate send actions on the right screen. On the right dark screen retain the red “发送失败” label at its exact location. Remove the small blue text “重试” at the far right of that status row. Replace the blue circle with a white up arrow to the right of the text composer with one small solid blue rounded button with large legible white Simplified Chinese text “重试”. Position this button centered vertically at the right edge of the composer; slightly reduce the composer width if needed to fit the button, keeping the full two draft lines “我再跑一遍” and “结果发你” and caret visible. The right screen must show exactly ONE retry action, on the blue button immediately to the right of the composer, and have no other send arrow, retry link, or extra text. Preserve the left disabled send button unchanged. Maintain the original landscape aspect and faithful original framing, full device screen height, readable Chinese.
```

</details>

## 实施顺序

1. **先接通请求和会话状态。** 在通知模块增加可注入的会话客户端，区分摘要与逐条消息；核对 `talkTo` 和消息收发方，保留服务端消息 ID。沿用 `NodeSeekCookieSession` 和项目请求头配置，由原生 `URLSession` 拉取历史与发送。在发送请求设置同源 `Origin`，再以 App 内实际登录会话做端到端验证。标记已读复用现有提交器。按已观测的 HTTP 500 + `USER NOT FOUND` 识别过期登录，另外处理服务端拒绝、暂时限流和结果未确认。日志只记录操作、状态和耗时等元信息。 [现有通知读取](../../nodeseek/Features/Notification/NodeSeekNotificationClient.swift#L146) · [现有 WebView 写入](../../nodeseek/Features/Notification/NodeSeekNotificationMarkViewedSubmitter.swift#L24) · [项目分层与网络约定](../project-overview.md#11-目录与模块边界)
2. **正确合并首屏、较早历史和新消息。** 首次进入有历史的会话定位到最新消息，空历史进入可输入空态。消息按观测到的数字 ID 递增顺序归一，对同一 ID 去重，时间戳用于显示。先渲染最近约 30 条，向前加载从同一响应内补入较早记录，插入后按第一条可见消息 ID 和偏移恢复位置。用尽本地记录后收起加载入口。出现新消息时，用户正在底部才跟随滚动，阅读历史时保留位置并提供返回最新消息的入口。会话可见且 App 在前台时采用约 10 秒的刷新间隔，返回前台、发送完成或用户手动刷新时合并触发，等待当前读取结束再安排下一次，遇限流则退避。离开页面取消轮询和在途读取，丢弃已过期的账号、路由及刷新结果。 [官网私信脚本](https://www.nodeseek.com/static/js/notification.12b48cfc3f5f38b8fc9d.js)
3. **发送只提交一次并用服务端确认。** 多行输入保留真实换行，发送按钮要识别中文输入法的组合区，防止组合中的文字被误发。提交中禁用重复点击，保留送出的正文快照。收到 `success:true` 后拉取会话，按服务端消息 ID 加入列表；刷新失败时提示发送已确认、会话待刷新。若用户在等待期间改写输入，只清空已成功提交的草稿版本。HTTP 200 仍需判断 `success`，服务端拒绝时保留原文并展示对应原因，允许手动重试。若请求已发出但响应超时或连接中断，先拉取会话核对，结果仍未确认时显示状态，避免自动重发。两条内容相同的消息可合法存在，正文匹配不足以认定已送达。
4. **统一三个入口及未读回流。** 用同一套会话路由进入原生页，传当前账号下的对方 UID 与可选的已知显示名。当前会话在前台可见且读取成功后，仅提交收件人是当前账号且服务端仍标为未读的消息 ID。列表点按和推送到达本身只触发导航或刷新。合并同一批在途及已确认的编号，列表点击对原生路径停止重复写入；返回后重读摘要、未读数与角标。账号失效停发并提示重新登录，同一账号恢复后可继续使用草稿；切号或退出后旧页面和在途请求不能影响新账号。 [官网私信脚本](https://www.nodeseek.com/static/js/notification.12b48cfc3f5f38b8fc9d.js) · [现有列表已读时机](../../nodeseek/Features/Notification/NotificationViewController.swift#L741) · [会话代次](../../nodeseek/SharedCore/Domain/CurrentAccountStore.swift#L48)
5. **完成原生输入及 Duo 布局。** 用自适应高度的列表和多行 `UITextView`，列表与输入栏两端约束到安全区，输入栏底部使用 `keyboardLayoutGuide`，宽度变化后按当前容器重新布局。展开或合上时复用同一会话和草稿，保持当前阅读位置；列表留出输入栏实际占用高度。空白点击收键盘由页面的 `KeyboardDismissCoordinator` 显式登记背景及空态，交互控件仍响应自身手势。气泡和按钮采用动态系统颜色，字体结合 `AppTypography` 和系统字号，用户文案及无障碍标签补齐简体中文、繁体中文和英文。 [键盘协调器](../../nodeseek/AppRuntime/UI/KeyboardDismissCoordinator.swift#L11) · [项目字号](../../nodeseek/AppRuntime/UI/AppTextSizeSettings.swift#L76) · [Duo 操作](iphone-duo-adaptation.md) · [语言配置](../../nodeseek.xcodeproj/project.pbxproj#L288)

## 实施后的验证

| 层级 | 验收 |
| --- | --- |
| 客户端与状态 | 脱敏 fixture 覆盖空会话首发、收件方具备权限时回复成功、同时间消息、本地窗口边界与用尽、刷新去重、交叠或迟到的响应、无效会话、限流及异常响应。验证发送成功、明确失败、结果未确认、连续同文、提交时切号以及旧账号结果丢弃。纯逻辑符合共享层规则才放入 SwiftPM，用 `make spm-test`。 [项目验证约定](../project-overview.md#3-常用验证命令) |
| UIKit 与现有通知 | 使用 `make xcode-test-class` 跑新增会话测试及 `NodeSeekNotificationClientTests`、`NotificationViewControllerTests`、`UserProfileViewControllerTests`。检查三个入口传相同目标与最新实际登录身份、标记已读在会话页统一触发、迟到响应不会恢复红点；将旧的「点击私信先标已读再进网页」断言更新为原生流程。验证 @我、回复和系统推送的旧流程。 [原通知测试](../../nodeseekTests/Features/Notification/NotificationViewControllerTests.swift#L532) · [项目验证约定](../project-overview.md#3-常用验证命令) |
| 授权测试账号 | 用当前这对账号核对甲发送、乙在打开的会话收到新消息、乙因等级被拒绝时原文保留、重新进入后已送达消息只出现一次。返回通知核对摘要和未读，并覆盖登录失效。通过空会话 fixture 验证首发流程，通过较长会话 fixture 验证本地分批展示和滚动位置。双向成功发送及首次联系的站点验收留待具备权限且符合会话条件的获准测试账号。 [#32](https://github.com/tyrad/nodeseek/issues/32) |
| 普通 iPhone 与 Duo | 普通 iPhone 和 Duo 外屏各走三个入口、读消息并发一次文本。键盘弹出时验证选字、换行、输入文字和发送按钮可见；会话打开时展开再合上，确认入口和键盘交互正常、位置和草稿保留。切换深色、应用内大字号、系统辅助功能字号及项目三种语言，检查长文案和发送按钮可达性。按仓库要求先检查内存和模拟器占用，使用 `make xcode-build-tests` 和 `make e2e-list` 选择适用的回归。 [Duo 操作](iphone-duo-adaptation.md) · [本地构建技能](../../.agents/skills/nodeseek-build-performance/SKILL.md) · [E2E 技能](../../.agents/skills/nodeseek-e2e/SKILL.md) |

## 实现后验收记录

- 定向 Xcode 测试报告通过 49 项。覆盖同源 POST、登录失效、空会话响应、账号切换后拒绝旧请求、重复发送保护、阅读布局与多 Tab 列表入口、仅标记收到的未读记录、45 条样例的历史分批与滚动锚点。
- 普通 iPhone 用授权测试会话验证了私信列表、用户主页和帖子头像菜单。拼音选字和换行后真实发送一条两行私信，服务器和重开后的原生会话各查到一条。检查了暗色、系统辅助功能大字号及英文输入和发送标签，并检查了三种语言资源的格式。
- Duo 外屏从用户主页进入现有私信会话。系统键盘弹出后，输入和发送按钮位于侧栏外的安全区。两行草稿返回再进入后逐字相同，点击发送后服务端查到一条。当前环境无法操作 Device Hub 的折叠控件，真实开合时的草稿和阅读位置待验收。
- 收件方在多 Tab 的通知列表能看到未读，打开原生会话后消息和摘要都变为已读。停留在会话时，下一条测试消息经轮询在约 9 秒内出现一次，服务端确认已读。副号因站点等级规则发送失败，重试后仍保留原文，服务端没有产生这条消息。返回列表后显示最新消息摘要，私信未读数为零。
- 自聊沿用相同会话接口，列表的 `sender_id` 和 `receiver_id` 都是当前账号 UID。Duo 外屏从原生列表打开授权测试账号的自聊，读取已有消息并发送一条测试文本。服务端只保存了一条，返回列表后摘要已更新，再次打开时消息仍在，服务端显示已读。
- 已授权的两个账号已有会话，首次联系通过空会话样例验证。首次联系和双向成功发送的实站验证仍需要符合条件的授权测试对象。

## 审查后回归

- 普通 iPhone 模拟器通过 88 项定向测试。覆盖异账号重新登录后隐藏旧草稿和历史、同账号恢复草稿、发送已确认但历史刷新失败、发送前已在途的历史响应、核对期间禁止重试、图片流式限长和从自己的主页进入自聊。
- 在 iPhone 17e 暗色模式和 Duo 外屏的英文、大字号环境验证了外链图片的缩略图、大图预览和移除，键盘出现时输入栏和发送按钮均可见。Duo 外屏退出会话再进入后，草稿内容一致。本轮环境未能操作 Device Hub 开合控件，模拟器也尚未授权 NodeImage 图床，实际开合及相册图片上传仍待验收。
