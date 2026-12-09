# 用户头像采用 Kingfisher 固定 TTL（关闭访问续期）而非双层 HTTP 复验缓存

NodeSeek 站点头像路径固定为 `/avatar/{uid}.png`（换头像后 URL 不变），此前 Kingfisher 默认 7 天磁盘过期且每次读取自动续期、内存永不过期，导致活跃用户头像长期不更新。我们决定继续使用现有 Kingfisher 独立头像缓存，改为固定有效期（磁盘 24 小时、内存 4 小时）并关闭访问续期，升级时按策略版本号一次性清理旧盘，同时在进入个人主页和点开头像原图预览时直接拉取最新头像并同步更新本地缓存；这以零新增依赖和极低维护成本根治了头像卡死与大小图割裂问题。

## Considered Options

- **Kingfisher + 独立 `URLCache` 双层 Stale-While-Revalidate**：可对齐站点 `Cache-Control: max-age=14400` 与 `304` 条件复验并在弱网下保留旧图，但需要维护双份磁盘缓存、响应比对与额外胶水层，对当前项目属于过度设计；由于头像逻辑已独立收口，未来如有需要可局部替换内部实现。
- **引入 Nuke 接管头像模块**：原生基于 `URLCache` 支持 `Cache-Control` 与 `304`，但会在现有 Kingfisher 与 `ImageDataLoader` 之外引入第三套图片加载框架，且仍需自行适配 Cloudflare Cookie 重试与 SVG 渲染。
- **保留历史旧缓存自然过期**：Kingfisher 在写盘时将绝对过期时间写入文件 `modificationDate`，仅改短配置会让旧文件继续滞留最多 7 天，体验不符合用户升级预期，故改为按策略版本一次性清盘。
