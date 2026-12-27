# 哪吒探针接入与验证方案

2026-12-27 · 修订版已通过复核。本文更新[原探针方案](2026-11-10-server-probe-widget-design.md)中哪吒的范围、传输和在线判定。已有 Komari、CF-Server-Monitor 和极简探针的行为保持不变。

## 1. 用户路径与验收范围

添加探针时选择「哪吒」，输入 HTTPS 面板地址。公开站点可直接保存，私有站点提示填写 V2 API Token（PAT）。测试连接展示本次凭据下实际可见的节点数量。地址、类型或凭据变化后取消上次验证并清空旧结果。保留实例自定义名称、节点别名、排序和隐藏设置，支持详情、桌面组件和深链。

| 面板 | 列表与详情状态 | 延迟 | 资源历史 |
| --- | --- | --- | --- |
| V1 公开，基准 v1.14.14 | WSS | 按服务器取近 24 小时 | 面板无对应 V2 指标接口，显示无历史 |
| V2 公开，基准 v2.15.0 | WSS，遵守游客可见范围 | 仅可见线路，1d | TSDB 有数据时支持 1d |
| V2 PAT，含强制登录站点 | HTTPS REST | 另需服务读取权限 | 另需服务器读取权限与 TSDB |

首版不收集面板账号密码，不接入 V1 私有登录、V0、远程命令或管理操作。前端主题不参与解析。优先验证两个基准版本，其他版本以实际能力为准。

## 2. 连接与权限

### 2.1 公开站与握手诊断

所有路径均相对用户填写的 HTTPS 面板同源 /api/v1。仅显式公开模式走 WSS /ws/server。首个文本帧须包含合法毫秒 now，拒绝业务错误、错误字段类型和网页。基准版本允许空面板省略 servers，只在符合哪吒状态帧结构时接受。握手成功、空列表与全部离线是三件不同的事。

- V1/V2 强制登录站可能用 HTTP 200 返回 ApiErrorUnauthorized。URLSessionWebSocketTask 升级失败时不能依赖取得响应体。仅在 App 测试公开连接遇到握手拒绝或无法识别的升级错误时，额外发一次无凭据、无 Cookie 的 HTTPS GET /server-group。该普通 JSON 路由与 /ws/server 在两个版本共用 optionalAuth；不向升级端点发送畸形握手，不保留探测返回的分组。
- 业务 success=false 且 error 为 ApiErrorUnauthorized（可带原因）或已确认哪吒源的 401，判为 privateSite。V2 提示 PAT，已知 V1 提示不支持私有登录，版本未知时提示仅 V2 支持 PAT。普通路由返回合法 success=true 而 WSS 升级失败，提示检查 WebSocket 转发。HTML、登录跳转、非哪吒 401 或通用 403 不能证明需要 PAT，分别提示地址、网关或访问限制。DNS、TLS、超时、取消和升级后的坏帧各走原错误，不补探测。小组件失败直接回退，不增加诊断请求。
- GET /setting 仅辅助识别。游客可能没有 version。结合明确版本、tsdb_enabled 字段是否存在及路由结果按配置代次缓存能力。版本未知优先 V2，只有明确路由不支持且其他信号一致才试 V1 公开延迟接口。401、403、业务拒绝、空数据和网络错误均不触发降级。不能确定时保留基础状态并隐藏未证实能力。
- WSS 仅发送规范化同源 HTTPS Origin（保留非默认端口），禁止跨源、协议降级及未经检查的重定向。首版拒绝 WSS 重定向，REST 只放行同源 HTTPS。保留系统 TLS 验证。单帧上限初定 App 4 MiB、扩展 1 MiB，超限关闭并提示，不提高限制绕过失败。HTTP 也限制响应体。

### 2.2 私有访问、撤销和清空

- ProbeInstance 新增可选 authMode 和独立配置代次。旧 Komari 沿用原规则，哪吒只接受已确定的公开或 PAT 模式，缺失模式要求重新确认。ProbeKeychain 的 Credential 绑定实例、adapterID、规范化源及代次。老记录缺少适配器时只允许原 Komari 同源实例读取。PAT 模式取不到匹配凭据（含设备迁移、钥匙串锁定）返回 credentialUnavailable，禁止发送无令牌请求。App Group 只保存访问方式、代次、失败标记和脱敏快照，不保存令牌、IP、原始响应或管理备注。
- 同步调整 ProbeInstanceStore 的读取、保存、删除，ProbeInstanceEditorViewController 的输入、验证、保存，以及 ProbeService 的凭据选择。哪吒输入令牌、打开已保存的编辑页都不自动试 PAT。点测试连接才发送，先剔除首尾空白并检查前缀 nzp_、非空后缀、长度和字符（v2.15.0 为 32 位 ASCII 字母数字后缀）。验证成功绑定当前输入版本，旧响应不能启用保存。改地址或适配器立即移除自动带入的旧令牌。
- PAT 用 Authorization Bearer 头先请求 GET /server，只有通过才允许附加请求。一次响应同时得到节点和状态。只需 nezha:inventory:read，可限制 server_ids。延迟另需 nezha:service:read。历史另需 nezha:server:read，该权限包含文件读取，默认不要求。检查 HTTP 状态和 JSON success/error，含 HTTP 200 业务错误。
- 主请求 401 / ApiErrorUnauthorized 或主请求 403 / ApiErrorForbidden 分别提示凭据无效或缺少清单权限。附加接口 403 只禁用对应能力并清掉其旧数据，不影响资源状态；附加接口 401 按令牌失效处理。对明确的凭据失败和主请求无权，取消该代次在途请求，App、扩展与快捷指令共享暂停标记，禁止自动重试和游客回退。仅用户显式重新验证成功后恢复。对 429 尊重 Retry-After，并对临时网络错误退避。避免持续发送已失效的令牌触发面板防护。
- 撤销时原快照仅按不可用缓存处理，禁止据此判在线或展示旧私有线路选项。哪吒清空 PAT 不走 Komari 的 canClearSavedAPIKey；明确切回公开并验证通过后才保存。换源、换适配器、换令牌、切换模式时生成新代次，旧凭据及其状态、目录、历史、选择绑定和在途回包均不得进入新范围。验证失败不改变已保存配置。凭据写入失败不得激活新模式，删除实例时清理对应凭据及缓存。

## 3. App、组件与快照

- 在 ProbeAdapterRegistry 注册哪吒，App 和扩展共同打包适配资源。沿用 ProbeFetching 的连接、快照、历史、清理接口。将 WSS 收帧、REST 业务错误及哪吒响应归一化放在专属实现里，通用 JSON 配置只描述字段和固定请求。复用 ProbeSnapshot、ProbeListEntry 和现有卡片，避免其他适配器进入哪吒分支。
- ProbeService 内部的 actor 按实例、规范化源及配置代次维护公开面板的 WSS、最新帧与退避。ProbeMonitorViewModel 在现有前台订阅计数从 0 到 1、从 1 到 0 时通知服务，切换配置或销毁也撤销订阅。每个活跃实例至多一条流。保留现有刷新偏好，定时 snapshot 读取最新有效帧，手动刷新限时等待下一帧，不重复建连。约每 2 秒收帧，不因消费缓存帧而重置 fetchedAt。断流或长时间无新帧标为失败，取消底层任务并有限退避重连。离开最后一个页面或进后台断开，回前台立即恢复。PAT 使用原 HTTP 轮询及 2.2 的暂停规则。
- 组件保留 20 分钟刷新申请，由 iOS 决定唤醒。PAT 走一次 REST，公开站用 URLSessionWebSocketTask 读首个有效快照即关。无活跃流的连接测试及快捷指令也只取一帧。扩展初定最多 2 个并行面板，首帧 5 秒、整轮 10 秒，预算含可选历史。优先取主状态，截止时取消底层任务，逐面板回退。首帧不可用时回退共享缓存并标明时间，无缓存明确提示。预览与快捷指令保留现有缓存策略。时间预算是待测参数。
- 复用现有采样时间、请求成功时间、过期缓存三者分离规则。WSS 用面板 now（毫秒）和 last_active 判断在线，按官方默认前端 30 秒阈值，REST 优先可信同源响应时间，缺失时使用本机时间。零日期、未来异常值及缺少状态单独覆盖。顶部 online 是网页连接数，禁止拿来计数在线服务器。空/全隐藏面板不参与多面板时间统计。
- 请求开始记录配置代次、发起时间和接收时间。共享快照按实例及代次隔离，读写都核对当前配置，拒绝晚到旧代次。相同代次写前比较已存请求起点和 fetchedAt，防止迟到覆盖，权限收窄和节点删除按最新有效完整列表替换。App Group 偏好读写允许同代次极端并发最终一致，不把 UserDefaults 当事务锁。只在首次成功、手动刷新、恢复和配置变化时通知 WidgetKit。
- 映射 id、name、host、state、last_active 和地区。节点 ID 无损转字符串。原始响应顺序按数组下标写入升序 weight，保留服务端 display_index 降序及同权重顺序，用户自定义排序优先。host.cpu 是型号字符串数组，cpuCores 保持 nil。首版不请求分组用于展示，group 为 nil，按面板默认分组。兼容流的 country_code 与 REST 的 geoip。已上报状态内明确有零值语义的指标允许 Go omitempty，整块状态缺失、未知容量和未启用的传感器保持未知。

## 4. 延迟与趋势

### 4.1 选线目录

- App 首次成功刷新且 includePingTasks=true 时按面板请求一次 GET /service。读取 data.services 的字典键作为服务 ID，service_name 作为候选名，按 display_index 降序、数值 ID 升序排列，V1 缺排序值时按 ID。手动刷新或目录过期再请求，合并并发，不逐帧请求。目录接口可能包含非 Ping 服务，且没有逐节点归属或协议，不能把站点统计当作节点延迟。
- 在 ProbeSnapshot 中用向后兼容的可选目录保存服务候选、已确认的节点关联和更新时间。与 Komari 的 pingTasks 分开。先按面板可见候选提供选择，未确认的只标服务名称，不标 ICMP/TCP。App 可见行或详情拿到服务器历史后，以 server_id、monitor_id 确认覆盖及补充目录；单台有完整覆盖记录时仅列适用项，未知时提供面板候选。目录成功返回空则清空，暂时失败只保留同代次目录，权限拒绝移除受限内容。
- 调整 ProbeTaskQuery 的适配器过滤和 ProbeWidgetTask.options，哪吒分支独立合并目录与已确认关联，不能因已有少量 latencies 而漏掉其他选项。选择标识包含实例、配置代次、服务 ID 以及单台的节点 ID，恢复时重新校验可见范围。编辑组件只读缓存，首次选择不要求用户预先进入详情。把选择传入时间线加载器，组件只刷新状态时保留同代次目录，不复用上轮延迟。关闭选线时组件零延迟历史请求。
- 单台按节点查询后严格匹配服务 ID。汇总组件先得到要展示的节点，V2 仅在已确认该线路为节点延迟任务时可用 GET /service/{serviceID}/history?period=1d 合并查询，并与当前可见节点取交集。未确认的候选和 V1 只对组件实际显示的节点按需请求，限制并发、总量及截止时间。未覆盖、已删或无匹配显示横线，不将其他类型的服务统计补作延迟。App 列表只按可见行懒加载，详情按当前节点取数，合并相同请求并短时缓存。

### 4.2 数据与界面口径

- V1 用 GET /service/{serverID}，V2 用 GET /server/{serverID}/service?period=1d。按 monitor_id、monitor_name、server_id 识别，created_at（毫秒）和 avg_delay 按原下标配对，丢弃无配对、非法、过期及重复点，排序后取最近有效区间。缺测、零值和无权限不推断成超时。显示最近 24 小时内的有效区间均值时明确为样本均值，不宣称是逐包加权平均。
- ProbeLatency 增加兼容旧缓存的来源或统计口径。ProbeLatencyViews 为哪吒展示「近 24 小时 · ms」「最近区间」「样本均值」，无协议则省略；不沿用 Komari 一小时或 CF 本轮文案，不画空失败率列。V2 按服务查到的 status=0 只表示该区间失败，不能推断本轮超时或 100% 丢包。up_percent 是可用率，不能当丢包率。组件按同一口径显示最近区间或无数据。
- V2 资源历史使用 GET /server/{serverID}/metrics?metric=cpu&period=1d 等，按已选指标读取 data.data_points 的 ts（Unix 毫秒）和 value，裁剪到显示范围。用真实 TSDB 返回复核时间轴。未开启、空序列或缺额外权限不造曲线。单台组件仅在有能力且预算允许时拉 CPU 历史。
- 新文案沿用项目多语言资源，校验长文本、暗黑模式、App 最大字号、安全区和键盘。API Token 使用安全输入，权限提示只在需要时出现。

## 5. 审核通过后的实施与部署

1. 先保留工作区中现有探针改动和测试基线。在 HK、SG 只读核对系统架构、可用资源、已有服务与端口、可用域名和 TLS 条件。按资源选一台运行隔离的 V2 Dashboard，另一台按需作为第二个 Agent。优先用隔离测试环境模拟上报，避免公开真实主机详情。V1 使用本机或隔离的临时实例验证。
2. 变更前说明主机、占用、网络可见范围和回滚办法。使用官方固定版本、隔离目录与独立数据卷，不替换现有探针，不改动现有面板数据。管理入口和注册凭据仅在受控网络可用，完成初始化和修改默认凭据后再接入外部测试。优先使用 SSH 隧道或已有受控 TLS 入口。公开模式指允许访客读取测试数据，无需把管理端或真实节点暴露到公网。没有合适的真机 TLS 路径时，先完成服务器与签名模拟器验证，单列真机限制。
3. 使用独立测试 Agent 和可控的 TCP/ICMP 目标，记录面板与 App 相同采样时间的读数。验证公开、隐藏、强制认证、受限 PAT、撤销、恢复和停报。仅停本次创建的测试进程。结束后撤销测试令牌、移除一次性资源，按创建清单核对原有服务，保留脱敏证据。部署地址、凭据、主机标识不进仓库。
4. 按下表逐项 TDD，每次先写一个可观察的失败用例，再做最小实现、回跑及整理。先验证 WSS 首帧能否在签名组件中完成，再扩展接入面。服务端实测与本地固定样例分别记录，不用模拟数据替代真实联调。

## 6. 测试与交付

| 验证入口 | 重点断言 | 另需验证 |
| --- | --- | --- |
| 适配器解码与 ProbeFetching | V1/V2 首帧、PAT 快照、30 秒边界、空列表、零值、鉴权错误、历史和延迟缺测 | 真实反代升级与服务端返回 |
| ProbeMonitorViewModel 与共享存储 | 订阅复用、断线恢复、改址换 Key、迟到回包、隐藏节点、缓存时间 | 跨进程并发写入 |
| ProbeWidgetLoader 与时间线 | 首帧后关闭、超时取消、旧快照回退、选线、历史失败不影响主状态 | 退出 App 后由签名扩展独立发起请求 |
| 原生界面与系统桌面 | 添加编辑删除、错误与恢复、筛选、详情、深链、单台与汇总、浅色和深色 | 真机锁屏、实际唤醒间隔及 Duo 开合条件 |

先按项目内存检查规则串行运行 make spm-test、make xcode-test-class。新增本机 HTTPS/WSS 可控面板和哪吒 E2E，区分 App 与组件的响应，核对请求来源、截图及 JUnit。用 make e2e-list 和 make e2e-case 回归 CF 延迟、Komari 私有与告警、Safari 到探针深链。真机用 ./run-local-device-fast.sh。报告分别列出通过、失败、跳过、未测项及清理结果。未经另行要求不发布 TestFlight。

### 重点回归条件

- 本地 HTTPS/WSS 面板使用现有 Node 测试工具和标准库提供握手、文本帧、Ping、断流及 HTTP 200 拒绝场景，计数不记录凭据。分别验证强制登录、代理返回 HTML、正常空面板、超限帧与取消关闭。无有效帧不得写成功快照。
- 模拟令牌输入、钥匙串缺失、同源换适配器、清空验证失败、附加接口 401/403、跨进程暂停和权限收窄。断言半截令牌零请求，撤销后连续刷新不会追加鉴权请求。无效凭据反复尝试只在本地模拟，不在真实站点上触发防护。
- 首次添加后不进详情就能选线。检查跨面板同名服务、未覆盖节点、目录更新、无历史、仅区间均值、V1 缺排序值、V2 毫秒轴、用户重排以及旧代次晚到回包。保留 Komari 清空旧 Key 的原行为。

## 实施记录

- HK 以独立网络命名空间运行两个固定版本的 Dashboard 和 Agent。公开站收到连续状态帧，间隔均为 2 秒。隐藏唯一节点后只剩 now、online，停报后 last_active 不变。开启强制登录后，两个版本的升级路径和 server-group 都返回 HTTP 200 与 ApiErrorUnauthorized，可能省略 success。
- V1 需开启服务展示开关才会出现在服务目录中。按节点查询仍能得到未列入目录的线路，因此将已验证关联补入该节点的选项。两版延迟时间戳和 V2 TSDB 指标时间戳均为毫秒。脱敏样本回放核对了原始 CPU 值、节点状态、延迟和趋势。
- V2 将临时令牌限制在一台测试节点。只保留清单读取权限后，节点返回 200，服务与指标返回 403。已撤销两枚令牌，并移除测试服务和状态目录。真实服务器不重复请求失效令牌，撤销重试由本机样例覆盖。
- 首版两版组件统一按实际显示节点顺序请求延迟，长条最多四台，单台最多一台。这样只用带节点归属的区间数据，不把全服务可用性映射成节点延迟。在总预算内未完成的读数显示横线。App 和组件只画已有界面使用的 CPU 趋势。
- 访问私有站时，先验证清单，确认为本轮可见的节点才允许查历史。配置代次只绑定地址、访问方式和凭据，不因别名或排序调整而重置。

## 官方依据

- [V2 API 与令牌](https://nezha.wiki/guide/api.html) · [V2.15.0 路由和权限](https://github.com/nezhahq/nezha/blob/v2.15.0/cmd/dashboard/controller/controller.go#L96-L153) · [游客设置响应](https://github.com/nezhahq/nezha/blob/v2.15.0/cmd/dashboard/controller/setting.go#L35-L65)
- [状态流](https://github.com/nezhahq/nezha/blob/v2.15.0/cmd/dashboard/controller/ws.go#L175-L223) · [默认前端在线判定](https://github.com/hamster1963/nezha-dash-v2/blob/v2.8.0/src/features/servers/selectors.ts#L16-L22)
- [V1.14.14 路由](https://github.com/nezhahq/nezha/blob/v1.14.14/cmd/dashboard/controller/controller.go#L69-L79) · [V1 延迟](https://github.com/nezhahq/nezha/blob/v1.14.14/cmd/dashboard/controller/service.go#L79-L128) · [V2 延迟](https://github.com/nezhahq/nezha/blob/v2.15.0/cmd/dashboard/controller/service.go#L362-L449) · [V2 历史指标](https://github.com/nezhahq/nezha/blob/v2.15.0/cmd/dashboard/controller/server.go#L612-L659)
- [Apple 小组件联网限制](https://developer.apple.com/documentation/widgetkit/making-network-requests-in-a-widget-extension)
- [标准 HTTP 与 WSS 共用鉴权](https://github.com/nezhahq/nezha/blob/v2.15.0/cmd/dashboard/controller/controller.go#L104-L111) · [未认证的 HTTP 200](https://github.com/nezhahq/nezha/blob/v2.15.0/cmd/dashboard/controller/jwt.go#L276-L287) · [PAT 校验与失败处理](https://github.com/nezhahq/nezha/blob/v2.15.0/cmd/dashboard/controller/api_token.go#L218-L316) · [权限不足的 403](https://github.com/nezhahq/nezha/blob/v2.15.0/cmd/dashboard/controller/api_token_scope.go#L74-L84)
- [服务目录字段](https://github.com/nezhahq/nezha/blob/v2.15.0/model/service_api.go#L25-L59) · [历史与延迟字段](https://github.com/nezhahq/nezha/blob/v2.15.0/model/service_history_api.go) · [时间桶单位与状态](https://github.com/nezhahq/nezha/blob/v2.15.0/pkg/tsdb/query.go#L365-L454)
