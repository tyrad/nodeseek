# SeekMail 邮箱管理接口核实

2026-11-27 在 Chrome 打开管理台，通过 NodeSeek Connect 登录。网页显示的账号名与本机测试环境中的 `E2E_MEMBER_USERNAME` 一致。打开邮箱管理、现有邮箱的转让表单及 OpenAPI 文档，选择账号已有地址作可用性检查，页面返回「该邮箱地址已被使用」。测试没有发起扣费、创建新地址或转移归属。

## 入口与授权

管理侧栏实际提供账号设置、邮箱管理、邮件管理、知识林、数据统计、操作日志、开发者 API、帮助与支持。邮箱管理页分「我的邮箱」「联系人」「邮箱共享」「邮箱转让」，单个邮箱还有锁定、转发、置顶及更多操作。共享与转让是两个入口，转发是独立的投递设置。[管理台](https://seek.li/manage/account) · [邮箱管理](https://seek.li/manage/mailbox)

进入管理台时，未认证会话跳到登录页；页面提供用户名密码和 NodeSeek 登录。后者打开 NodeSeek Connect 子窗口；点 Connect 后，原窗口取得会话并返回管理页。登录页提示首次登录会创建邮箱账号。App 在系统 WebKit 中完成登录及官方 Key 签发。邮箱首页、侧栏、八个系统文件夹、自定义文件夹与标签、新建及转让表单使用 UIKit。持有 Key 时，常规邮件、文件夹、新建与写信使用公开 API；星标列表、草稿、已发送、归档、稍后提醒以及转让使用登录会话。仅有登录会话也可以进入收件箱。带邮箱筛选切换到会话接口时按完整地址核对归属，服务端凭据留在各自的请求通道中。[登录页](https://seek.li/login) · [开发者控制台](https://seek.li/manage/support?tab=developer)

### 首次授权与一键创建 Key

2026-11-28 在开发者页的前端代码中核实：登录会话可以调用 `GET /api/api-keys` 列出 Key，`POST /api/api-keys` 创建 Key，请求体为 `{name, scopes, expiresAt?}`，响应里的 `key` 是完整密钥（只返回这一次），`DELETE /api/api-keys/{id}` 删除。网页可选的权限分组有邮件、邮箱、联系人、文件夹、标签、过滤规则、签名、存储和附件。

App 首次进入邮箱时显示两步引导：先用 NodeSeek 登录 SeekMail，再用登录会话创建名为「NodeSeek iOS」的 Key。默认勾选 `mail:read`、`mail:manage`、`mailbox:read`、`folder:read`、`folder:write`、`tag:read`、`tag:write`、`attachment:read`、`storage:read` 和 `mail:send`；`mailbox:write` 可能产生星辰费用，默认关闭。新 Key 先请求一次邮箱列表验证，再写入钥匙串；保存失败时删除刚创建的 Key。用户可以改为粘贴已有 Key，或跳过 Key 只用网页授权。

2026-11-28 在 iPhone Duo 模拟器实测：未签名构建无法写钥匙串，显示「Key 已创建，但没能保存到本机钥匙串，请重试」，服务端列表中没有残留新 Key；签名构建一键创建后直接进入原生收件箱。

### 首页布局

布局对照 seek.li 手机网页版。首页只有导航栏和邮件列表，标题是当前文件夹名，☰ 打开侧栏。侧栏从上到下是：头像和用户名（齿轮进邮箱设置）、邮箱下拉（全部邮箱或单个地址）、写邮件按钮、「邮件」八个系统文件夹（选中项浅灰圆角底，带未读数）、可折叠的「文件夹」和「标签」（右侧 + 新建，标签用网站颜色圆点），最后是全部标为已读和邮箱管理。早先的首页邮箱标签行和常用文件夹行已移除。

## 新建和列表

下表公开接口的前缀是 `/openapi/v1`。网页自身使用 `/api` 和登录会话；两套地址检查的 HTTP 方法不同。[官方 OpenAPI](https://seek.li/api/openapi.json) · [此前的账号实测](2026-11-16-seekli-mail-design.md)

| 能力 | 公开 API、权限和结果 | 网页证据或客户端处理 |
| --- | --- | --- |
| 地址检查 | `POST /mailboxes/check?address=完整地址`，需要 `mailbox:write`；200，`data.available` | 网页发 `GET /api/mailboxes/check?address=…`，已用地址显示占用。原生禁止沿用上一次地址的检查结果。 |
| 新建 | `POST /mailboxes`，JSON 必填 `address`，需要 `mailbox:write`；201，`data` 是 Mailbox（含 id、address）；文档列出 400、401 | 网页调用 `POST /api/mailboxes`，同样传完整地址。页面当前列出 seek.li 和 nodeseek.org；前缀支持小写字母、数字、点、连字符和下划线，禁止连续点。 |
| 查询归属 | `GET /mailboxes`、`GET /mailboxes/{id}`，需要 `mailbox:read`；列表为 `data: Mailbox[]` | 新建先加入本地并选中，再重新取邮箱、文件夹、邮件与未读数。网页管理返回后使列表、详情、附件缓存失效，再按当前 Key 重取。 |
| 额度 | 网页读取 `GET /api/mailboxes/weekly-limit` | 本次账号页面显示每周 30 个，短邮箱或单词邮箱需要星辰；额度随账号等级和策略变化。网页对 `mailbox_cooldown` 展示 `daysLeft`、`mailboxCount`、`weeklyLimit`。原生提交前展示完整地址、配额和费用提示。 |

错误处理应保留服务端消息。Key 失效回绑定页，缺少写权限提示所需 scope，地址占用可修改重查，429 等待后手动重试。创建请求结果不明确时应先重新查询归属，避免重复创建。[网页请求实现](https://seek.li/assets/index-BHM75CyZ.js) · [网页表单实现](https://seek.li/assets/MailboxManage-C1SQrSiE.js)

## 转让

公开 OpenAPI 的 paths 没有转让操作。下表是该版本网页的会话接口。读取列表的路径出现在浏览器请求记录中；写操作及字段根据当前页面加载的前端代码核对，没有提交真实写请求。App 用原生表单选择邮箱、搜索并选中接收方、设置邮件处置、冷静期与原因，并在确认后提交。[转让页面](https://seek.li/manage/mailbox?tab=transfers) · [网页请求实现](https://seek.li/assets/index-BHM75CyZ.js) · [表单和状态处理](https://seek.li/assets/MailboxManage-C1SQrSiE.js)

| 操作 | 方法、路径和字段 | 响应或影响 |
| --- | --- | --- |
| 查找接收方 | `GET /api/transfers/search-users?keyword=…` | 输入用户名或 ID，至少 2 个字符；需从结果中选中用户，表单采用其 id。 |
| 发起 | `POST /api/transfers/request`，JSON 含 `mailboxId`、`toUserId`、`transferType`、`coolingHours`、`reason`（可留空） | 已锁定邮箱要先解锁。成功后等待接收方确认。前端将失败消息展示给用户，并重新加载可选邮箱。 |
| 查询 | `GET /api/transfers/pending`、`/pending-count`（同一 transfers 前缀）、`GET /api/transfers/my-requests?page=…&pageSize=…`、`GET /api/transfers/{id}` | 待处理列表为数组；我的记录使用 `requests` 和 `total`。当前账号展示空记录。 |
| 接受 / 拒绝 | `POST /api/transfers/{id}/accept`；`POST /api/transfers/{id}/reject` 带 `reason` | 接受后才开始冷静期；拒绝原因可留空。网页重新取待处理及记录。 |
| 撤回 / 完成 | `POST /api/transfers/{id}/cancel` 带 `reason`；`POST /api/transfers/{id}/complete` | 冷静期内可撤回。完成有不可撤销确认，成功后刷新记录、邮箱，并发出 `mailbox-updated`。 |

`with_mails` 表示邮件随邮箱一起转让，`without_mails` 表示转让前删除所有邮件。`coolingHours` 这个字段在当前前端按**分钟**构造和显示，默认传 60，页面显示 1 小时。不要依字段名换算。发起和接受均不代表所有权已变更；完成后应更新双方邮箱列表、当前选中项、邮件、未读数和详情。若原邮箱已移出，回到全部邮箱。本机只能刷新当前已绑定账号。

## 待确认

- 转让页未展示转让收费标准。是否有服务端费用、限制或例外，仍需服务方说明。
- 公开文档未列出转让 scope。网页接口的写响应、HTTP 状态、重复提交、双方无权操作、锁定并发、到期自动完成与手动完成的边界，仍需专用双账号验证。
- 短地址和单词地址的具体报价及扣费时机，以实际购买页为准。地址检查只表示可用性。测试账号本次没有触发扣费、冷却或超限。
- 真实转出后双方的列表、旧邮件访问权及删除时机未做破坏性实测。客户端按服务端列表校正选中邮箱，网页与 Key 可以各自登录不同账号。

## 待办（暂缓）

本轮先停在这里，以下是与网页端的差距，后续按需补齐。

**日常收信**

- 收件箱（Key 接口）已支持已读、星标、移动、删除、归档；缺少稍后提醒、移入垃圾邮件、打标签。打标签公开 API 有 `POST/DELETE /mails/{id}/tags`，可直接用 Key；稍后提醒和垃圾邮件与归档一样只能走网页登录。
- 归档没有撤销，删除有 4 秒撤销。
- 星标、已发送、草稿、已归档、稍后提醒、垃圾邮件、已删除走网页会话列表：详情只显示纯文本、操作是按钮列表、列表无左滑和长按，和收件箱体验不一致。
- 只绑 Key 未登录网页时，上述 7 个文件夹需要再登录一次，引导里还没解释原因。

**管理功能**（网页「管理」有、原生没有）

- 邮件规则、隔离区、清理与待清理、签名、操作日志、工单。
- API Key 管理：原生只能新建或更换当前 Key，不能查看和吊销其他 Key。
- `PUT /mailboxes/{id}/settings`：原生只做了别名和转发，其余设置项未核对。
- 已完成：新建、转让、共享、联系人、分组、转发、释放与恢复。

**未验证**

- 转让的双账号实测（权限不足、目标无效、重复提交、转出后双方列表）。
- Duo 开合、大字号和暗黑模式下的新侧栏；未登录网页时归档的「去登录」提示；详情页归档按钮的实际点击。

## 客户端验证

2026-11-28 从 App 的邮箱入口，在 iPhone Duo 上复用 NodeSeek Connect 授权。将原生抽屉的账号名与本机环境文件中的测试用户名比对，结果一致。

| 路径 | 观察结果 |
| --- | --- |
| 收件箱 → 侧栏 → 全部邮箱 | 原生侧栏显示八个系统文件夹，点开选择器可见测试账号的六个地址。 |
| 侧栏 → 已发送 → 邮件详情 | 服务器返回真实发件记录。原生列表可打开邮件并读取收发地址。展开 Duo 再合回时仍选中「已发送」。 |
| 账号 → 邮箱管理 → 新建邮箱 | 页面从服务器读取两个域名及该账号的每周上限 30 个。查询一个已有地址返回「该邮箱地址已被使用」，禁止创建。 |
| 邮箱管理 → 邮箱转让 → 发起转让 | 待处理与历史记录为空时正常显示。表单能选择邮箱和邮件处置，默认冷静期 60 分钟，用户名搜索可返回空结果。未向其他用户提交请求。 |

[第 40 楼参考](https://www.nodeseek.com/post-1047721-4#40) · [网页收件箱](https://seek.li/) · [邮箱管理](https://seek.li/manage/mailbox) · [官方 OpenAPI](https://seek.li/api/openapi.json)

### 邮件与管理接口

下表路径以网页的 `/api` 为前缀。网页前端是会话层的证据，空字段和状态要以实际响应为准。

| 页面 | 请求与结果 |
| --- | --- |
| 收件、星标、归档、稍后提醒、已删除、垃圾邮件 | `GET /mails` 的 `folder` 分别是 `inbox`、`flagged`、`archived`、`snoozed`、`trash`、`spam`。支持 `mailbox_id`、`search`、`limit`、`offset`，返回 `mails` 和 `total`。 |
| 草稿、已发送 | `GET /drafts`、`GET /sent`，详情走 `GET /sent/{id}`。保存草稿走 `POST /drafts` 或 `PUT /drafts/{id}`，发送走 `POST /send`。发件与收件的 ID 属于不同资源。 |
| 自定义文件夹、标签 | `GET/POST /folders`、`GET/POST /tags`，邮件列表分别传 `folder_id` 或 `tag_id`。绑定 Key 时走同名公开接口和对应的读写 scope。 |
| 邮箱归属与整理 | `GET /mailboxes` 返回 `owned`，`GET /mailbox-groups` 返回 `groups`。顺序分别用 `PUT /mailboxes/reorder` 的 `mailboxIds` 和 `PUT /mailbox-groups/reorder` 的 `groupIds`。共享、转发与转让为三个独立入口。 |

[网页请求封装](https://seek.li/assets/index-BHM75CyZ.js) · [网页列表与查询参数](https://seek.li/assets/mail-DWc3Rpte.js) · [官网邮箱管理实现](https://seek.li/assets/MailboxManage-C1SQrSiE.js)

### 刷新与失败处理

- 新建先检查完整地址，改前缀或域名即作废旧结果。成功后重取有权访问的邮箱并选择新地址。公开 API 写入超时、返回无法解码或服务端错误时先查邮箱归属，再允许重新检查地址。
- 发起、接受、拒绝、撤回和完成后刷新待处理与历史记录。管理页重新读取邮箱；主列表校正选中项，转出的地址消失时回到全部邮箱。绑定 Key 的列表与详情缓存失效，并重新取邮件和未读数。
- 会话失效或站点要求安全检查时提供官方登录入口。403、429 或其他失败显示服务端消息。转让只在用户确认之后提交，客户端不会在连接中断后自动重发。
- 实机核对覆盖启动，真实账号读操作覆盖模拟器。真实扣费或归属变更、接收方的设备刷新及高级写操作仍需要可处置的双账号数据验收。

普通 iPhone 模拟器上检查了默认字号和暗色辅助功能大字号，点击星标后再次打开抽屉，选中项与页面一致。iPhone Air 已安装并启动签名构建。邮箱专项回归共 88 项通过。扩展导航回归中，游客「每日签到」的无障碍标签断言失败，和邮箱入口有关的导航断言通过。[普通 iPhone 的原生侧栏截图](../assets/seekmail-native-sidebar.png)
