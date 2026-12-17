---
name: nodeseek-crashlytics
description: 通过官方 Firebase MCP 查询 NodeSeek 的 Crashlytics 报告，按 Issue ID 追踪修复提交，核对发布版本与堆栈，按授权添加备注或关闭已修复的 issue，排查和补传缺失的 dSYM。
---

# NodeSeek Crashlytics

从仓库根目录执行以下命令。当前 Firebase 项目为 `nodeseek-887f4`，主 App 为 `com.mistj.nodeseek`；以 `nodeseek/Resources/GoogleService-Info.plist` 为配置依据。初始化、收集行为与验证记录见 `docs/crash-reporting.md`。

## 查询与分析

使用官方 [Firebase Crashlytics MCP](https://firebase.google.com/docs/crashlytics/ai-assistance-mcp)。先发现当前会话可用的工具。查询、分析和判断能否关闭均为只读操作。缺少工具时核对项目根目录的 `.codex/config.toml` 和 `codex mcp get firebase`，配置变更后新开 Codex 会话。若未登录，在交互终端运行 `npx -y firebase-tools@15.39.0 login --interactive`，由用户在 Google 页面完成授权。CLI 版本跟随项目 MCP 配置。授权失败或缺少项目权限时报告具体原因，不切换到浏览器自动化。

使用 `plutil -extract GOOGLE_APP_ID raw nodeseek/Resources/GoogleService-Info.plist` 获取 Firebase App ID，按用户指定的时间、版本、事件类型和问题状态查询。用 `crashlytics_get_report` 汇总影响，再用 `crashlytics_get_issue`、`crashlytics_list_events` 或 `crashlytics_batch_get_events` 检查各变体的构建和异常栈。参数与支持的过滤条件以当前工具定义为准。只引用必要的脱敏信息。

## 追踪修复记录

1. 排查时从 Firebase 复制完整 Issue ID，赋给 `issue_id`，用 `git log --all --oneline --fixed-strings --grep="Crashlytics-Issue: $issue_id"` 查历史修复。早期提交可能缺少标记，查不到时再按崩溃函数、文件和发布版本核对历史。
2. 修复提交保留中文标题，正文末尾空一行后写入 `Crashlytics-Issue: <完整 Issue ID>`。每个问题写一行，使用问题级 ID，避免误填短前缀、Variant ID 或 Event ID。合并到 `main` 时核对最终提交，尤其是 squash 后的正文。
3. 用户授权回填 Firebase 备注后，逐个 Issue 用 `crashlytics_list_notes` 查重，再用 `crashlytics_create_note` 记录修复提交 SHA、根因、验证结果和已确认包含修复的版本及构建号。尚未发布时注明「待发布」。写入后回读核对。

同一修复覆盖两个 Issue 时，提交信息示例为

```text
fix(detail): 修复点开楼层通知后立即切走时偶发闪退

Crashlytics-Issue: da3b866304ba13d41c5e990592bd2a92
Crashlytics-Issue: 71e7e6162834389d9dfa38cfa95c9121
```

## 核验修复和关闭

1. 对照出错构建的 Git SHA、异常和调用栈。用 `gh release list` 核对发布标签，用 `git merge-base --is-ancestor "$fix_sha" "$release_sha"` 或对照发布源码确认修复已包含。只合入本地、修复后仍有同一崩溃、关键变体无法归因或仅有防御性改动时，保留开放并说明缺少的证据。
2. 仅在用户授权修改状态后操作。逐项核对项目、App、完整 issue ID、崩溃签名和当前状态。通过 `crashlytics_update_issue` 修改目标问题。只关闭已确认修复的问题。
3. 使用 `crashlytics_get_issue` 回读并确认状态为 `CLOSED`。结果不明确时先重新查询，避免重复提交。报告链接、修复版本和未关闭原因。

## GitHub Actions 自动上传

`.github/workflows/testflight.yml` 通过 Fastlane 生成 `build/*.dSYM.zip`，随后执行 **Upload symbols to Firebase Crashlytics**。Fastlane 把 SPM checkout 固定在 `.build/SourcePackages`。独立步骤同步调用官方 `upload-symbols`，上传失败使工作流失败；TestFlight 已经上传成功的包不会因此撤回。

Xcode 归档还有 `scripts/upload-crashlytics-symbols.sh` 调用官方 `run`，其实际上传在后台执行，不能仅凭归档成功认定上传成功。Actions 的独立步骤用于检查同步上传结果。

Actions 构建步骤设置 `CRASHLYTICS_SKIP_BUILD_PHASE_UPLOAD=1`，跳过归档内的后台上传，避免 Xcode 沙盒阻止读取仓库内的 SDK 工具；符号统一在归档完成后的独立步骤上传。本地归档不设置该变量。

上传使用仓库中的 GoogleService 配置，无需额外 Firebase CLI 登录 token。不要把服务账号私钥写进 skill 或仓库。既有 Actions `dSYM` artifact 和成功发布的 Release 附件保留符号；下载时确认对应 run、版本和构建号。artifact 有保留期限。

### 核验与排错

- 用 `gh run view RUN_ID --json status,conclusion,jobs` 分别检查 TestFlight、Firebase 符号上传及产物保存步骤。任务完成后用 `gh run view RUN_ID --log` 核对版本、构建号、符号 UUID 与上传成功信息。构建步骤合并了编译、上传和部分 Apple 处理等待，仅凭步骤运行中无法判断当前阶段。
- TestFlight 上传成功后，再检查 App Store Connect 中对应构建的处理状态；`VALID` 表示构建处理成功，不等于已经分发给外部测试者或通过 Beta App Review。项目默认保留手动外部提测流程。
- 若出现 `Sandbox ... deny ... firebase-ios-sdk/Crashlytics/run`，检查 CI 的跳过变量是否传入构建步骤，以及后续同步上传步骤是否保留。不能仅跳过全部符号上传后就认定修复完成。本地归档若遇到同类错误，需要另查脚本输入路径；CI 跳过方案不证明本地归档已验证。
- `latest-stable` 选择的是当前 runner 镜像可用的 Xcode，不保证是 Apple 最新版本。收到 SDK 版本警告时，核对实际 `xcodebuild -version`、邮件中的 SDK 与生效日期，再决定升级 runner 和 Xcode；打包 SDK 与 App 最低系统版本是不同设置。

已完成的 CI 实测和构建标识维护在 `docs/crash-reporting.md`，不要把历史成功记录当成新一次构建的结果。

## 自动崩溃上报验证

符号上传成功不代表运行时崩溃上报已验证。主 App 自动收集，崩溃报告通常在下次启动时发送；日志页没有手动上传按钮。单测宿主不初始化 Firebase。

需要端到端验证时，按 `docs/crash-reporting.md` 的步骤在脱离调试器的测试构建中触发崩溃并重启，核对后台对应版本的事件及可读堆栈。临时触发代码不得进入正式发布包；无法观察后台结果时明确报告未验证。

## 补传缺失符号

官方 MCP 当前没有直接上传 dSYM 的工具，使用 SDK 自带的命令。优先取原始 Actions 产物或原始 `.xcarchive/dSYMs`；不要用重新编译的新包代替旧包符号。

解压 dSYM 压缩包后核对 Firebase 所缺 UUID：

```sh
xcrun dwarfdump --uuid /path/to/nodeseek.app.dSYM
```

UUID 必须对应；仅版本号相同不够。Debug 构建可能还有 `.debug.dylib` 的 UUID。上传可直接接受 dSYM、包含 dSYM 的目录或 zip：

```sh
.build/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/upload-symbols \
  -gsp nodeseek/Resources/GoogleService-Info.plist \
  -p ios /path/to/nodeseek.app.dSYM.zip
```

自定义依赖目录时使用该次构建实际 checkout 内的工具。缺失工具先解析项目锁定的依赖，不另下载未知版本的上传程序。上传失败保留错误和产物，修正原因后重试，避免无限重试或为补传而触发整个发版流程。

分别报告：命令上传成功、后台缺符号状态消失、报告出现可读函数及源码行。这三项不等价；没有后台证据时不能声称符号化完成。

官方参考：[Apple 平台 dSYM 上传](https://firebase.google.com/docs/crashlytics/ios/get-deobfuscated-reports)。
