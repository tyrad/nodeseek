# NS Connect Privacy Policy

NS Connect is an open-source, unofficial third-party iOS client for NodeSeek.

## Data Collection

NS Connect uses Google Firebase Crashlytics to automatically collect crash reports and diagnostic information to identify crashes and improve app stability. Reports may include stack traces, app version and state, device and operating system information, and installation identifiers used to process crash reports. Reports are normally sent when the app is next launched after a crash. Firebase components also collect technical diagnostics to monitor SDK quality.

This information is processed by Google Firebase. NS Connect does not attach your NodeSeek account, email address, session cookies, or ordinary local log files to Crashlytics reports. It does not use this information for advertising or cross-app tracking, and does not integrate Google Analytics. For Google's processing and retention practices, see [Firebase Privacy and Security](https://firebase.google.com/support/privacy).

When you sign in or interact with forum content, NS Connect connects to NodeSeek using your own NodeSeek account session. Those interactions are handled by NodeSeek and are subject to NodeSeek's own terms and privacy practices.

When you are signed in and tap the moderation record icon next to a user's status badge in a post, NS Connect sends only that user's public NodeSeek UID to the project's moderation record lookup service (ns-ruling.mistj.dev) to fetch their public moderation records from the last 90 days. The request does not include your NodeSeek account, session cookies, or device identifiers. The app only requests moderation records when you tap the icon.

“Show Join Dates” is off by default. When you enable it, NS Connect checks for updates to a public registration index at ns-ruling.mistj.dev and caches the index on your device. The app checks when you enable the feature or return to the foreground, at most once every 24 hours after a successful check. After a failed check, it may retry after one hour. The app works out join dates from user IDs on your device. Index requests do not include the UID of anyone you view, your NodeSeek account, or session cookies. Turning the feature off cancels any pending request and stops future checks.

## Local Data

NS Connect may store local app data on your device, such as session cookies, cache files, logs when file logging is enabled, and app preferences. This data is used to operate the app and is not sold by NS Connect.

## Open Source

The source code is available at:

https://github.com/tyrad/nodeseek

## Contact

For support or privacy questions, use GitHub Issues:

https://github.com/tyrad/nodeseek/issues

---

# NS Connect 隐私政策

NS Connect 是一个开源、非官方的 NodeSeek iOS 第三方客户端。

## 数据收集

NS Connect 使用 Google Firebase Crashlytics 自动收集崩溃报告和诊断信息，以定位崩溃并改善应用稳定性。报告可能包含调用堆栈、应用版本和运行状态、设备及操作系统信息，以及用于处理崩溃报告的安装标识符。报告通常在崩溃后的下一次启动时发送。Firebase 组件还会收集技术诊断信息以监测 SDK 质量。

这些信息由 Google Firebase 处理。NS Connect 不会将你的 NodeSeek 账号、邮箱、会话 Cookie 或普通本地日志文件附加到 Crashlytics 报告中，不将这些信息用于广告或跨应用跟踪，也未接入 Google Analytics。Google 的数据处理和保留规则详见 [Firebase 隐私与安全说明](https://firebase.google.com/support/privacy)。

当你登录或与论坛内容互动时，NS Connect 会使用你自己的 NodeSeek 账号会话连接 NodeSeek。这些互动由 NodeSeek 处理，并受 NodeSeek 自身条款和隐私实践约束。

登录后，在帖子里点按用户状态标签旁的管理记录图标时，NS Connect 只会把该用户公开的 NodeSeek UID 发送到本项目的管理记录查询服务（ns-ruling.mistj.dev），用于获取其近 90 天的公开管理记录。请求不包含你的 NodeSeek 账号、会话 Cookie 或设备标识。只有点按图标才会发起管理记录查询。

「显示账号加入时间」默认关闭。开启后，NS Connect 会从 ns-ruling.mistj.dev 获取公开注册索引，缓存在设备上，并在本地根据 UID 推算加入时间。App 在开启此功能或回到前台时检查更新。检查成功后 24 小时内不会重复请求，失败后至少间隔 1 小时再试。索引请求不包含你所查看用户的 UID、你的 NodeSeek 账号或会话 Cookie。关闭功能会取消进行中的请求并停止后续检查。

## 本地数据

NS Connect 可能会在你的设备本地保存应用数据，例如会话 Cookie、缓存文件、开启文件日志后的日志，以及应用偏好设置。这些数据用于应用正常运行，NS Connect 不会出售这些数据。

## 开源

源代码地址：

https://github.com/tyrad/nodeseek

## 联系方式

如需支持或咨询隐私问题，请使用 GitHub Issues：

https://github.com/tyrad/nodeseek/issues
