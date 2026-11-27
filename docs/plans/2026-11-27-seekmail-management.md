# SeekMail 邮箱管理接口核实

2026-11-27 在 Chrome 打开管理台，通过 NodeSeek Connect 登录。网页显示的账号名与本机测试环境中的 `E2E_MEMBER_USERNAME` 一致。打开邮箱管理、现有邮箱的转让表单及 OpenAPI 文档，选择账号已有地址作可用性检查，页面返回「该邮箱地址已被使用」。测试没有发起扣费、创建新地址或转移归属。

## 入口与授权

管理侧栏实际提供账号设置、邮箱管理、邮件管理、知识林、数据统计、操作日志、开发者 API、帮助与支持。邮箱管理页分「我的邮箱」「联系人」「邮箱共享」「邮箱转让」，单个邮箱还有锁定、转发、置顶及更多操作。共享与转让是两个入口，转发是独立的投递设置。[管理台](https://seek.li/manage/account) · [邮箱管理](https://seek.li/manage/mailbox)

进入管理台时，未认证会话跳到登录页；页面提供用户名密码和 NodeSeek 登录。后者打开 NodeSeek Connect 子窗口；点 Connect 后，原窗口取得会话并返回管理页。登录页提示首次登录会创建邮箱账号。App 从当前会话的侧栏读取菜单标题、同源链接及导航按钮，执行时点选原页面元素。网页收件箱的收件、星标、草稿、已发送、归档、稍后提醒、已删除、垃圾邮件与自定义导航也可从原生菜单打开。头像、邮箱切换等额外操作可进入完整网页菜单。管理操作由当前网页账号执行；原生邮件列表、新建与写信继续使用钥匙串中的 Bearer Key。两种凭据独立，刷新时只采用当前 Key 有权读取的邮箱。[登录页](https://seek.li/login) · [开发者控制台](https://seek.li/manage/support?tab=developer)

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

公开 OpenAPI 的 paths 没有转让操作。下表是该版本网页的会话接口。读取列表的路径出现在浏览器请求记录中；写操作及字段根据当前页面加载的前端代码核对，没有提交真实写请求。客户端保留官方表单完成交互。[转让页面](https://seek.li/manage/mailbox?tab=transfers) · [网页请求实现](https://seek.li/assets/index-BHM75CyZ.js) · [表单和状态处理](https://seek.li/assets/MailboxManage-C1SQrSiE.js)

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

## 客户端验证

- iPhone 18 Pro 模拟器从邮箱绑定页进入管理台并打开真实 Connect 子窗口。未登录的 Connect 返回 `USER NOT FOUND`。子窗口提供项目的「登录 NodeSeek」入口，结束登录后重新加载 Connect。
- iPhone Duo 模拟器用已有测试会话完成 Connect，账号设置显示与 Chrome 一致的账号。测试了从原生菜单进入邮箱管理、打开转让表单、展开与合屏、返回网页邮箱、打开「已发送」。重启后管理台复用了已授权会话。默认字号、较大字号、辅助功能字号及暗色下检查了入口。网页内容使用站点自身的主题设置。
- 在登录后的 Chrome 中执行客户端同一份 DOM 解析脚本，管理台读出 8 个管理入口及「返回邮件」，收件箱读出 14 个导航项（含该账号的自定义项）。分别点选邮箱管理和已发送，确认网页切换。
- 邮箱模块回归覆盖地址检查与创建、Key 绑定、邮箱切换、转出后丢弃旧邮件与选中项、列表和详情。本轮 API 写请求使用测试传输层，真实账号验证覆盖网页授权、菜单及地址占用。
