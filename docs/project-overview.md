# NodeSeek iOS 项目介绍与开发约定

## 1. 项目定位

这是一个 iOS Swift 项目，主工程为 `nodeseek.xcodeproj`，业务代码在 `nodeseek/`，单元测试在 `nodeseekTests/`，UI 测试在 `nodeseekUITests/`。

当前主要技术栈包括：

- UIKit
- TextKit
- DTCoreText
- Kingfisher
- Kanna
- WebKit
- JXPhotoBrowser

处理任务时应优先理解现有 VIPER/分层结构，不要为了局部改动引入新的架构风格。

## 1.1 目录与模块边界

主 App 仍然由 `nodeseek.xcodeproj` 管理，SwiftPM 只作为纯逻辑快速测试入口，不替代 iOS App 工程。

文件放置规则：

- `nodeseek/SharedCore/`：App 与 SwiftPM tests 共享的纯逻辑。允许 Foundation、CoreGraphics、Kanna 等 macOS SwiftPM 可运行依赖；不得依赖 UIKit、WebKit、DTCoreText、Kingfisher、SwiftDraw、App 生命周期或模拟器。
- `nodeseek/SharedCore/Domain/`：纯数据模型、结果类型、跨 feature 共享的业务实体。
- `nodeseek/SharedCore/Parsing/`：HTML 解析协议、Kanna parser 和解析规则。解析规则优先放在 `XPathRules.swift` 或 parser 内，不要散落到 ViewController。
- `nodeseek/SharedCore/HTTP/`：网络协议、表单编码、challenge 检测、请求指纹等不依赖 App host 的 HTTP 辅助逻辑。
- `nodeseek/SharedCore/Composer/`：评论、发帖等内容构造和提交前的纯逻辑。
- `nodeseek/SharedCore/Layout/`：渲染输入/输出模型、尺寸计算和布局纯函数。
- `nodeseek/AppRuntime/`：需要 iOS App runtime 或第三方 UI/runtime 框架的基础设施。只走 Xcode 构建和 App-hosted 测试。
- `nodeseek/AppRuntime/Web/`：URLSession、WebKit、Cookie、网页登录、页面加载、发帖提交和 Web 宿主相关 runtime 网络实现。
- `nodeseek/AppRuntime/Rendering/`：依赖 UIKit、DTCoreText 等 App runtime 的渲染实现。
- `nodeseek/AppRuntime/Images/`：图片下载、预览、SVG/GIF、Kingfisher、SwiftDraw 等 runtime 相关图片能力。
- `nodeseek/AppRuntime/UI/`：UIKit 共享控件和 UI 基础设施。
- `nodeseek/AppRuntime/Services/`：依赖 App runtime、WebKit 或 Xcode App target 的服务实现。
- `nodeseek/Features/`：VIPER feature 层。Presenter/Interactor 可以用 Xcode 单测；ViewController、Router 走 App-hosted tests。
- `nodeseek/App/`：App 生命周期、根路由和模板 App 控制器。启动只用系统启动屏（Info.plist `UILaunchScreen` + `SplashLogo`/`SplashBackground` 资源），没有启动动画。
- `nodeseek/Resources/`：Info.plist、Assets.xcassets 等 App 资源。注意 Info.plist 由 Xcode build setting 管理，不是 SwiftPM 资源。
- `nodeseekTests/SharedCore/`：SharedCore 纯逻辑测试。能脱离 App host 的 Foundation/CoreGraphics/Kanna 测试优先纳入 SwiftPM。
- `nodeseekTests/AppRuntime/`：AppRuntime 测试。UIKit、WebKit、DTCoreText、图片预览和 runtime 服务测试只走 Xcode App-hosted tests。
- `nodeseekTests/Features/`：feature 层测试。默认走 Xcode，除非明确拆出纯逻辑模块。
- `nodeseekTests/App/`：App 生命周期、启动和根路由相关测试，只走 Xcode App-hosted tests。
- `nodeseekTests/Fixtures/`：测试 fixture。读取逻辑要同时兼容 `Bundle.module` 和 Xcode test bundle。

新增文件先按“能否脱离 App host 在 SwiftPM/macOS 测试进程运行”判断目录，不要因为名称像 Core 就放进共享路径。

新增 SwiftPM 覆盖文件时，先确认该文件能在 macOS 测试进程中运行：

```text
不能依赖 App 启动
不能依赖模拟器
不能依赖 UIKit 生命周期
不能依赖 WebKit 页面加载
```

## 2. 项目改动边界

- 证据优先：先看崩溃点、日志、调用栈、diff、相关代码，再决定修改。
- 最小修改：优先修根因，不顺手重构无关模块。
- 一次只处理一个主要问题，避免把 UI、网络、解析、缓存同时改动。
- 遇到复杂问题时先拆解计划，明确影响范围和验证方式。

## 3. 常用验证命令

不要频繁启动或重启模拟器；这会拖慢本机开发效率。能用 SwiftPM 或窄范围单元测试验证时，不要默认跑完整模拟器流程。

真机运行规则：

- 普通 UI 验证及用户要求真机运行时，默认执行 `./run-local-device-fast.sh`。
- 只有在用户明确要求“非 fast/用普通脚本/需要完整流程”时，才改用 `./run-local-device.sh`。

测试选择规则：

- 改 `SharedCore` 下可独立运行的纯逻辑：先跑 `make spm-test`。
- 改 `AppRuntime`、UIKit、WebKit、DTCoreText、图片预览、App 生命周期：跑对应 Xcode 窄范围测试。
- 改 `Features` presenter/interactor 或仍依赖 App target 的单测：跑 `make xcode-test-class TEST=测试类名`。
- 提交前如果改动跨 SharedCore 和 UI/runtime，至少跑一次 `make xcode-build-tests`，必要时再跑 `make xcode-test-full`。

纯 SharedCore 逻辑优先使用 SwiftPM：

```bash
make spm-test
```

App-hosted 单测先复用构建产物，多个测试类用空格分隔：

```bash
make xcode-test-class TEST=NodeSeekServiceTests
make xcode-test-class TEST="NodeSeekServiceTests CookieBridgeTests"
```

本地运行 `xcode-test-class` 时，若有唯一可用的 `NodeSeek Dev Slim` 模拟器，构建与单测会自动选用它。显式指定的设备、CI、完整测试和 E2E 继续使用原有的选机规则。

在新的开发机上，创建同名普通 iPhone 后，对它运行一次 `simslim on <UDID> --profile scripts/simslim-dev.json`。日常配置保留商店与推送、Web、照片三组服务；小组件和系统集成回归使用完整配置的专用机。重启后可用 `simslim verify <UDID> --profile scripts/simslim-dev.json` 核对，`simslim off <UDID>` 可恢复完整服务。

不要手写 `xcodebuild test` / `test-without-building`。make 目标带了 `-collect-test-diagnostics never`；手写命令缺这个参数时，测试跑完后 xcodebuild 会一直等模拟器诊断收集，常卡到 600 秒超时才退出。

本地 Xcode 构建默认最多并发两个构建任务。传 `SIMULATOR_ID` 时，构建和测试使用同一个模拟器目标。需要调整并发时传 `XCODE_JOBS=4`，传空值则恢复 Xcode 默认值。

Xcode 27 及以上可以在多个 worktree 间共享编译缓存。每个 worktree 继续使用各自的 `DERIVED_DATA`，临时路径通过 Swift 和 Clang 的前缀映射归一化。命令行启用缓存时关闭构建索引，适合本地验证。

```bash
make xcode-test-class TEST=NodeSeekServiceTests SIMULATOR_ID="$SIMULATOR_ID" XCODE_CACHE=1
```

缓存默认写入 `~/Library/Developer/Xcode/DerivedData/CompilationCache.noindex`，可用 `XCODE_CACHE_PATH` 覆盖。排查命中时加 `XCODE_CACHE_REMARKS=YES`。冷构建先填充缓存，后续相同输入才会受益。

需要刷新 Xcode 测试构建产物：

```bash
make xcode-build-tests
```

完整 App 单测：

```bash
make xcode-test-full
```

发布前的 iOS 端到端冒烟测试使用 `make e2e-smoke`。账号准备、覆盖范围与失败报告见 [NodeSeek E2E 技能](../.agents/skills/nodeseek-e2e/SKILL.md)。

如果 simulator id 失效，先运行：

```bash
xcodebuild -showdestinations -project nodeseek.xcodeproj -scheme nodeseek
```

涉及 Swift 编译、测试、接口或 UI 节点生命周期时，应尽量跑对应的验证命令并记录结果。

## 3.1 SwiftPM 快速测试维护规则

`Package.swift` 是测试加速入口，不是 App 工程迁移入口。维护时遵守以下规则：

- 新增到 `NodeSeekCore` target 的源码必须能脱离 App host 编译。
- 如果某个文件 import 了 UIKit、WebKit、DTCoreText、Kingfisher、SwiftDraw，默认不要加入 `NodeSeekCore`。
- 如果测试因为缺少 UIKit/WebKit 类型失败，优先把该测试留在 Xcode 路径，不要为了让 `swift test` 通过而扩大 SwiftPM target。
- fixture 放在 `nodeseekTests/Fixtures/`，测试读取要同时兼容 `Bundle.module` 和 Xcode test bundle。
- SharedCore 测试文件如需同时支持 SwiftPM 和 Xcode，使用：

```swift
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif
```

- SwiftPM 快速测试不替代最终 App 验证。涉及 UI、WebView、DTCoreText 布局、图片加载和 App 导航时，仍需跑 Xcode 测试。

## 4. 详情页相关约定

详情页核心文件：

- `nodeseek/Features/PostDetail/PostDetailViewController.swift`
- `nodeseek/Features/PostDetail/Markdown/PostDetailCollectionList.swift`
- `nodeseek/Features/PostDetail/Markdown/DetailFloorListCell.swift`

详情页包含富文本、图片附件、头像加载、评论列表和图片预览。修改时注意：

- DTCoreText 的布局和图片附件尺寸变更会影响 cell 高度。
- 图片加载完成后刷新布局要节流，避免频繁 `reloadData()` 造成抖动。
- 正文解析与排版在后台执行，UIKit 视图在主线程创建和更新。
- 修详情页崩溃时，优先补覆盖 楼层复用、布局、富文本配置的测试。

## 5. 网络与解析

核心网络与解析文件：

- `nodeseek/AppRuntime/Services/NodeSeekService.swift`
- `nodeseek/AppRuntime/Web/`
- `nodeseek/SharedCore/HTTP/`
- `nodeseek/SharedCore/Parsing/KannaNodeSeekParser.swift`
- `nodeseek/AppRuntime/Rendering/`

约定：

- 解析规则优先集中在 parser 或 `XPathRules`，不要把 HTML 细节散落到 ViewController。
- 网络请求头、Cookie、Cloudflare/challenge 相关逻辑优先复用已有 helper。
- 修改解析时优先增加 fixture 测试，不要只靠真实网络页面验证。

## 6. 测试习惯

- 新增 bugfix 时优先先写失败用例，再改生产代码。
- UI/节点生命周期问题可以用窄范围测试覆盖构造、布局、渲染入口。
- 解析问题优先使用 `nodeseekTests/Fixtures/` 中的 HTML fixture。
- 测试失败时先读完整错误，不要直接猜测修改。

## 7. 列表页视觉风格

首页帖子列表优先采用“极简高密度 iOS 社区阅读流”的方向：

- 保持 iOS 原生感：白底、黑字、浅灰辅助信息、细分割线，避免大面积色块、渐变和装饰性背景。
- 保持论坛/社区信息流效率：重点服务快速扫标题、作者、浏览数、回复数和时间，不把列表项做成卡片。
- 保留 NodeSeek 原站气质：信息密度可以高，但头像、标题、元信息和分割线需要对齐稳定、层级清楚。
- 标题使用较强黑色字重，元信息使用浅灰弱化；颜色主要控制在黑、白、灰，锁等状态图标可少量点缀。
- 顶部分类导航保持轻量横向 tab，选中态用黑色字重和短下划线表达，避免胶囊化或过度品牌化。
- 右侧排序入口可以使用贴边工具柄风格：实色高对比、右侧贴屏、只保留左上/左下圆角，像快捷操作抽屉而不是页面内容。
- 浮动工具入口应克制，不遮挡关键标题和元信息；文案要具体，例如“按发帖时间排序”“按回复时间排序”。

## 8. 新功能介绍页

升级后展示的新版本功能介绍页基于 WhatsNewKit，入口代码在 `nodeseek/Features/WhatsNew/WhatsNewModule.swift`。框架已就绪，内容按版本单独填写。

展示规则：

- 内容写在 `WhatsNewModule.catalog`，用 `release("x.y.z", features: [...])` 新增一个版本，新版本插在最前面。
- 弹出的是「不高于当前 `MARKETING_VERSION` 的最新一条」，每条只弹一次；小版本（如 1.2.1）没有单独条目时沿用上一条（1.2.0），已看过的用户不会重复弹出。
- 只修 bug、没有用户可感知变化的版本不加条目；`catalog` 为空时不弹出，设置 › 关于 里的「新功能」入口也隐藏。
- 开屏动画结束后自动弹出，每个版本只弹一次；推送冷启动、或当前已有其他弹窗时不弹。
- 新安装用户目前也会弹出，暂不区分。
- 用户可在 设置 › 关于 › 新功能 中重新查看。

内容约束：

- 每个版本 2～4 条。
- 标题不超过 8 个字；说明一句话，不超过 20 个字。
- 写用户感知到的效果，不写实现细节（如主线程、缓存、解析器），口径与提交信息一致。

视觉约束：

- 整页保持 App 黑白主题：标题「NS Connect／新功能」和「继续」按钮由 `release` 固定，不要单独改色或改文案。
- 只有功能图标使用彩色：`feature(systemName:tint:...)` 生成彩色圆角底 + 白色符号。
- 图标用 SF Symbols，优先 `.fill` 实心变体，且必须是 iOS 15 可用的符号。
- `tint` 只用系统彩色（如 `.systemBlue`、`.systemIndigo`、`.systemPink`、`.systemOrange`、`.systemTeal`、`.systemPurple`），相邻两条不要同色；避免用绿色，以免与站点绿混淆。

发版前验证：

- 在模拟器分别截浅色、深色两张图确认排版与配色。
- 跑 `make xcode-test-class TEST=WhatsNewModuleTests`。
