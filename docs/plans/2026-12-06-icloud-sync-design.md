# iCloud 同步收藏分类方案

## 1. 目标与范围

- 同一 Apple ID 的多台设备之间同步收藏分类：分类的名称、顺序和删除，以及各 NodeSeek 账号的帖子归属和分类内顺序。
- 本机文件 `Application Support/CollectionFolders/device.json` 仍是界面的唯一数据源。iCloud 只负责在设备之间搬运改动，没网或没登录 iCloud 时功能和现在完全一样。
- 不同步的内容：
  - `cachedTotalCount`：可以从站点重新取得，各设备自己维护。
  - 登录 Cookie、NodeImage Key 等凭证：仍只存本机 Keychain，与多账号方案的约定一致。
  - 浏览记录、签到统计、草稿等其他本地数据：本期不做，见第 10 节。

## 2. 方案对比

| 方案 | 做法 | 优点 | 问题 | 结论 |
| --- | --- | --- | --- | --- |
| A. `NSUbiquitousKeyValueStore` | 把整个 JSON 存成一个键值 | 接入最简单，不需要建表 | 总容量 1 MB、写入有频率限制；只能整块覆盖，冲突要自己读回再合并；收藏多了会超限 | 不选 |
| B. CloudKit 私有库 + `CKSyncEngine` | 每个分类、每条归属各存一条记录 | 按条合并，和现有的 `updatedAt`、`isDeleted` 设计对得上；系统负责调度、重试、推送和离线排队；部署目标 iOS 17 正好能用 | 要配 iCloud 容器，上线前要把表结构部署到生产环境 | **推荐** |
| C. iCloud Drive 文档 | 把 `device.json` 放进 ubiquity 容器 | 改动小 | 冲突时整份文件出多个版本，仍要整份合并；文件协调和下载状态处理麻烦 | 不选 |
| D. SwiftData / Core Data + CloudKit | 改用 Core Data 存储并打开 CloudKit 镜像 | 同步全自动 | 要重写存储层和迁移；合并规则不可控（比如删除分类时归属的级联） | 不选 |

## 3. CloudKit 数据结构

- 容器：`iCloud.com.mistj.nodeseek`，只用私有数据库，数据计入用户自己的 iCloud 空间（量很小）。
- 自定义 Zone：`CollectionFolders`（`CKSyncEngine` 需要自定义 Zone 才能增量拉取）。
- 记录类型：

| 记录类型 | recordName | 字段 |
| --- | --- | --- |
| `CollectionFolder` | `folder-<UUID>`（沿用本地 `id`） | `name`、`sortIndex`、`updatedAt`、`isDeleted` |
| `CollectionFolderEntry` | `entry-<uid>-<postID>` | `uid`、`postID`、`title`、`folderID`、`sortIndex`、`updatedAt`、`isDeleted` |

- 每篇帖子固定一个 recordName，「一篇帖子只属于一个分类」由记录本身保证，不会出现重复归属。
- 颜色按名称哈希算出（`CollectionFolderPalette`），不用同步，各设备显示一致。

## 4. 合并规则

- **按条以新覆盖旧**：比较 `updatedAt`，新的赢；相同时按设备无关的固定规则比较（比如字段内容的字典序），保证各设备得出相同结果。
- **删除用墓碑**：分类和归属都只打 `isDeleted`，墓碑记录照样同步，防止离线设备把已删除的数据传回来。
- **删除分类**：本地已有的 `apply()` 会把本机其他账号在该分类下的归属标为删除。收到远端的分类墓碑时走同一段逻辑。即使某条归属的墓碑还没到，`folderID(for:)` 发现分类不存在也会当成未分类，界面不会出错。
- **排序**：沿用 `Double` 排序值。两台设备同时把帖子插到最前，排序值可能相同，现有规则会按 `postID` 再排，顺序是确定的。重新编号会改动整组的 `updatedAt`，会整体胜出，可以接受。
- **同名分类**：两台设备离线各建了一个「工作」，同步后会出现两个同名分类。只在**首次开启同步**时按名称合并（帖子并到较早创建的那个，另一个打墓碑）；之后再出现同名就保留两个，由用户自己删。
- **时钟偏差**：`updatedAt` 用的是设备时钟。偏差通常在秒级，而同一篇帖子在两台设备上几秒内被改成不同结果的情况很少，不另做处理。
- **墓碑清理**：墓碑保留 90 天后本地清除，同时删掉 CloudKit 记录。超过 90 天没联网的设备可能把旧数据传回来，影响很小，不另做处理。

## 5. 代码结构

```
CollectionFolderStore（已有，本地 JSON，界面读写都走这里）
   │ update() 写入后算出变化的记录
   ▼
CollectionFolderSync（新增，持有 CKSyncEngine）
   ├─ 本地改动 → 写入 engine 的待上传队列
   ├─ 收到远端改动 → CollectionFolderStore.applyRemote(...) 按第 4 节合并
   └─ 保存 engine 状态 → CollectionFolders/sync-state.data
```

- `CollectionFolderStore`：
  - `update()` 写入成功后，对比新旧 `DeviceCollectionFolders`，把变化的分类和归属的 recordName 交给同步层。只传 ID，上传时再从本地读最新内容，避免排队期间数据过期。
  - 新增 `applyRemote(folders:entries:)`，在同一把锁里按 `updatedAt` 合并后原子写入。
  - 合并逻辑写成纯函数（`DeviceCollectionFolders.merge`），可以脱离 CloudKit 单测。
- `CollectionFolderSync`（新文件，`SharedCore/Sync/`）：
  - 实现 `CKSyncEngineDelegate`，处理 `stateUpdate`、`fetchedRecordZoneChanges`、`sentRecordZoneChanges`、`accountChange`。
  - 上传冲突（`serverRecordChanged`）时，取服务器版本按第 4 节合并后重新排队。
  - 每条记录的 CloudKit 系统字段（change tag）存在 `CollectionFolders/sync-records.json`，用来避免无谓的冲突。
  - 用协议隔离 `CKSyncEngine`，单测里换成内存假实现。
- 界面刷新：远端改动写入后，进程内通知收藏页重新读 library（只在 App 内部使用，与之前「网页端取消收藏无法通知」的问题无关）。正在拖动排序或批量编辑时先缓存，结束后再刷新，避免打断用户操作。

## 6. 工程配置

- Capabilities：iCloud → CloudKit，容器 `iCloud.com.mistj.nodeseek`；Debug 和 Release 两份 entitlements 都要加。
- Background Modes：勾选 Remote notifications。`CKSyncEngine` 靠静默推送得知别的设备有改动。
- 静默推送不需要通知权限，但要调用 `registerForRemoteNotifications()`。现在只在用户打开推送设置时才注册，开启同步时也要注册一次。没有推送时，engine 在启动和回到前台时也会拉取，推送只影响实时性。
- 开发者后台：需要在 Apple Developer 账号下创建容器，并给 App ID 打开 iCloud。由 Xcode 自动签名创建即可，需要你本人登录开发者账号操作或确认。
- **上线前必须在 CloudKit Console 把表结构部署到生产环境**。TestFlight 和 App Store 都用生产环境，开发环境建好的表结构不会自动同步过去。
- 本地 `make` 构建带 `CODE_SIGNING_ALLOWED=NO`，没有 iCloud 权限。验证同步要用签名构建（AGENTS.md 里 Keychain 验证的做法），或者直接真机安装。

## 7. 开关与状态

- 设置页新增「iCloud 同步收藏分类」开关。默认开启还是关闭，见第 11 节待确认项。
- 未登录 iCloud 或 iCloud 不可用时，开关下方显示原因，本地功能照常使用。
- 关闭开关：停止同步并删除本地的 engine 状态，本机数据和云端数据都保留。再次打开时重新做一次完整合并。
- iCloud 账号切换（`accountChange`）：清空 engine 状态，本机数据保留，按新账号重新做首次合并。
- 「管理分类」底部显示上次同步时间，同步出错时显示一行简短说明，不弹窗打扰。

## 8. 首次开启的合并流程

1. 拉取云端 Zone 里的全部记录（第一次没有 Zone 就创建）。
2. 和本地 `device.json` 按第 4 节合并，同名分类在这一步合并一次。
3. 合并结果写回本地，把本地有而云端没有、或本地更新的记录排队上传。
4. 记下「已完成首次合并」，以后只做增量同步。

## 9. 测试与验证

- 单测（不依赖 CloudKit）：
  - 合并：新覆盖旧、时间相同的确定性、墓碑压过旧数据、旧墓碑不压新数据。
  - 删除分类时级联其他账号的归属；远端分类墓碑先到、归属后到时显示为未分类。
  - 首次合并时同名分类合并，帖子归属和顺序保留。
  - `update()` 只把真正变化的 recordName 交给同步层。
  - 上传冲突时合并服务器版本后重新排队。
- 双设备实测：iPhone Air 加一台登录同一 Apple ID 的设备或模拟器，签名构建。逐项检查：
  - 新建、改名、拖动排序、删除分类；
  - 移动帖子、移出分类、清理已取消的收藏；
  - 一台离线时改动，联网后两边一致；
  - 两台同时改同一篇帖子，结果一致；
  - 切换 NodeSeek 账号后各账号归属互不串号。
- 发布前：确认生产环境表结构已部署，用 TestFlight 包再走一遍双设备流程。

## 10. 以后可以接入的其他数据

| 数据 | 现状 | 建议 |
| --- | --- | --- |
| 浏览记录（`SQLiteVisitedPostPersistence`） | 本地 SQLite，数据量大 | 价值一般，暂不同步 |
| 签到统计（`CheckInStatisticsModel`） | 本地增量缓存，可从站点重新取 | 不同步 |
| 发帖草稿、App 设置 | 本地 | 如有需要可以复用同一套 `CKSyncEngine`，每类数据单独一个 Zone |

## 11. 待确认

1. 同步开关默认开启还是关闭？建议**默认开启**：数据只在用户自己的私有 iCloud 里，不登录 iCloud 时自动不同步。
2. 同步范围只做收藏分类，还是这次把 App 设置也一起做？建议先只做收藏分类，跑稳后再扩展。
3. 帖子标题要不要同步？不同步的话另一台设备的自建分类要等站点列表补标题，离线时显示不出来。建议同步，数据只在用户自己的 iCloud 里。

## 12. 分阶段计划

| 阶段 | 内容 | 产出 |
| --- | --- | --- |
| P0 | 开 iCloud / CloudKit 能力和后台推送，建容器 | entitlements、工程配置；签名构建能拿到 `CKContainer` 账号状态 |
| P1 | 合并纯函数、`update()` 变化检测、`applyRemote` | 单测全部通过，不涉及网络 |
| P2 | `CollectionFolderSync` 接入 `CKSyncEngine`，首次合并，冲突处理 | 双设备能互相看到改动 |
| P3 | 设置开关、同步状态、界面刷新时机 | 多语言文案、暗黑模式和大字号检查 |
| P4 | 双设备完整实测，部署生产表结构，TestFlight 验证 | 测试记录、更新 `collection-folders.md` |
