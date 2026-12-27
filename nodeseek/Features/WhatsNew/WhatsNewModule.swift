//
//  WhatsNewModule.swift
//  nodeseek
//

import SwiftUI
import UIKit
import WhatsNewKit

enum WhatsNewModule {
    /// 各版本的新功能内容，新版本往前插入；为空时不弹出、设置页也不显示入口。
    /// 内容与样式约束见 docs/project-overview.md 的「新功能介绍页」一节。
    ///
    /// 示例：
    /// ```swift
    /// release("1.0.11", features: [
    ///     feature(
    ///         systemName: "person.crop.circle.badge.checkmark",
    ///         tint: .systemBlue,
    ///         title: "只看楼主",
    ///         subtitle: "长按回复，可以只看楼主或某个人的发言。"
    ///     )
    /// ])
    /// ```
    static let catalog: [WhatsNew] = [
        release("1.12.0", features: [
            feature(
                systemName: "bookmark.fill",
                tint: .systemOrange,
                title: localized("readLater.title"),
                subtitle: localized("readLater.subtitle")
            ),
            feature(
                systemName: "server.rack",
                tint: .systemBlue,
                title: localized("nezha.title"),
                subtitle: localized("nezha.subtitle")
            ),
            feature(
                systemName: "speedometer",
                tint: .systemPurple,
                title: localized("probeWidgetLatency.title"),
                subtitle: localized("probeWidgetLatency.subtitle")
            )
        ]),
        release("1.11.0", features: [
            feature(
                systemName: "globe",
                tint: .systemBlue,
                title: localized("languageSwitch.title"),
                subtitle: localized("languageSwitch.subtitle")
            ),
            feature(
                systemName: "dock.arrow.down.rectangle",
                tint: .systemOrange,
                title: localized("tabBarMinimize.title"),
                subtitle: localized("tabBarMinimize.subtitle")
            ),
            feature(
                systemName: "gearshape.fill",
                tint: .systemIndigo,
                title: localized("settingsRegroup.title"),
                subtitle: localized("settingsRegroup.subtitle")
            )
        ]),
        release("1.9.0", features: [
            feature(
                systemName: "face.smiling.fill",
                tint: .systemOrange,
                title: localized("dmEmoji.title"),
                subtitle: localized("dmEmoji.subtitle")
            ),
            feature(
                systemName: "envelope.badge.fill",
                tint: .systemBlue,
                title: localized("peerUnread.title"),
                subtitle: localized("peerUnread.subtitle")
            ),
            feature(
                systemName: "chart.pie.fill",
                tint: .systemIndigo,
                title: localized("resourceRingWidget.title"),
                subtitle: localized("resourceRingWidget.subtitle")
            ),
            feature(
                systemName: "photo.fill",
                tint: .systemPink,
                title: localized("svgEngine.title"),
                subtitle: localized("svgEngine.subtitle")
            )
        ]),
        release("1.8.0", features: [
            feature(
                systemName: "flame.fill",
                tint: .systemOrange,
                title: localized("trendingWidget.title"),
                subtitle: localized("trendingWidget.subtitle")
            ),
            feature(
                systemName: "folder.fill",
                tint: .systemBlue,
                title: localized("collectionSync.title"),
                subtitle: localized("collectionSync.subtitle")
            ),
            feature(
                systemName: "eye.fill",
                tint: .systemIndigo,
                title: localized("commentPreview.title"),
                subtitle: localized("commentPreview.subtitle")
            ),
            feature(
                systemName: "bubble.left.and.bubble.right.fill",
                tint: .systemTeal,
                title: localized("nativeChat.title"),
                subtitle: localized("nativeChat.subtitle")
            ),
            feature(
                systemName: "chart.bar.fill",
                tint: .systemPink,
                title: localized("checkInStats.title"),
                subtitle: localized("checkInStats.subtitle")
            ),
            feature(
                systemName: "wrench.fill",
                tint: .systemPurple,
                title: localized("bugFixes.title"),
                subtitle: localized("bugFixes.subtitle")
            )
        ]),
        release("1.7.0", features: [
            feature(
                systemName: "lock.shield.fill",
                tint: .systemIndigo,
                title: localized("privateProbe.title"),
                subtitle: localized("privateProbe.subtitle")
            ),
            feature(
                systemName: "pin.fill",
                tint: .systemOrange,
                title: localized("pinReply.title"),
                subtitle: localized("pinReply.subtitle")
            )
        ]),
        release("1.5.0", features: [
            feature(
                systemName: "person.2.fill",
                tint: .systemBlue,
                title: localized("accounts.title"),
                subtitle: localized("accounts.subtitle")
            ),
            feature(
                systemName: "flame.fill",
                tint: .systemOrange,
                title: localized("hotList.title"),
                subtitle: localized("hotList.subtitle")
            ),
            feature(
                systemName: "bubble.left.and.bubble.right.fill",
                tint: .systemIndigo,
                title: localized("conversation.title"),
                subtitle: localized("conversation.subtitle")
            ),
            feature(
                systemName: "person.crop.circle.fill",
                tint: .systemPink,
                title: localized("profile.title"),
                subtitle: localized("profile.subtitle")
            )
        ]),
        release("1.4.0", features: [
            feature(
                systemName: "envelope.fill",
                tint: .systemBlue,
                title: localized("邮箱收发"),
                subtitle: localized("接入 seek.li，收信写信和看附件")
            ),
            feature(
                systemName: "key.fill",
                tint: .systemOrange,
                title: localized("一键复制验证码"),
                subtitle: localized("列表直接复制，等待新邮件自动刷新")
            ),
            feature(
                systemName: "tray.2.fill",
                tint: .systemIndigo,
                title: localized("多邮箱切换"),
                subtitle: localized("标签显示未读数，长按复制邮箱地址")
            )
        ]),
        release("1.3.0", features: [
            feature(
                systemName: "server.rack",
                tint: .systemBlue,
                title: localized("服务器探针"),
                subtitle: localized("多 Tab 去「我的」，侧栏点探针")
            ),
            feature(
                systemName: "apps.iphone",
                tint: .systemPink,
                title: localized("桌面小组件"),
                subtitle: localized("桌面瞄一眼，就知道哪台小鸡掉线了")
            )
        ]),
        release("1.2.0", features: [
            feature(
                systemName: "square.grid.2x2.fill",
                tint: .systemBlue,
                title: localized("多 Tab 模式"),
                subtitle: localized("首页、通知、我的在底部一点即达")
            ),
            feature(
                systemName: "slider.horizontal.3",
                tint: .systemOrange,
                title: localized("自定义底部栏"),
                subtitle: localized("最近浏览、我的帖子等可放到底部")
            ),
            feature(
                systemName: "person.crop.circle.fill",
                tint: .systemIndigo,
                title: localized("全新我的页"),
                subtitle: localized("等级、鸡腿和升级进度一目了然")
            ),
            feature(
                systemName: "magnifyingglass.circle.fill",
                tint: .systemTeal,
                title: localized("搜一搜升级"),
                subtitle: localized("帖子、用户、谷歌一处切换")
            )
        ]),
        release("1.1.0", features: [
            feature(
                systemName: "person.crop.circle.fill",
                tint: .systemBlue,
                title: localized("原生个人页"),
                subtitle: localized("资料、今日进度和自述一屏看全")
            ),
            feature(
                systemName: "star.fill",
                tint: .systemOrange,
                title: localized("星辰与鸡腿"),
                subtitle: localized("余额和每笔变动原生展示")
            ),
            feature(
                systemName: "person.2.fill",
                tint: .systemIndigo,
                title: localized("关注与粉丝"),
                subtitle: localized("名单原生展示，左右滑动切换")
            ),
            feature(
                systemName: "photo.fill",
                tint: .systemPink,
                title: localized("看大图"),
                subtitle: localized("从原图位置放大打开、缩回关闭")
            )
        ]),
        release("1.0.11", features: [
            feature(
                systemName: "square.and.pencil",
                tint: .systemBlue,
                title: localized("原生发帖"),
                subtitle: localized("草稿自动保存，支持格式、插图和预览")
            ),
            feature(
                systemName: "pencil.circle.fill",
                tint: .systemOrange,
                title: localized("编辑帖子"),
                subtitle: localized("自己的帖子和评论可以直接修改")
            ),
            feature(
                systemName: "person.crop.circle.fill.badge.checkmark",
                tint: .systemIndigo,
                title: localized("只看楼主"),
                subtitle: localized("长按菜单可只看楼主或某人的回复")
            ),
            feature(
                systemName: "moon.fill",
                tint: .systemPurple,
                title: localized("图片变暗"),
                subtitle: localized("深色模式下图片可调暗，分三档")
            )
        ])
    ]

    private static func localized(_ key: String) -> String {
        NSLocalizedString(key, tableName: "WhatsNew", comment: "")
    }

    static var hasContent: Bool { !catalog.isEmpty }

    /// 取不高于当前版本的最新一条介绍，未展示过时返回，否则返回 nil。
    /// 例如 1.2.1 没有单独条目时沿用 1.2.0 的介绍，已在 1.2.0 看过的用户不会重复弹出。
    static func whatsNewToPresent(
        currentVersion: WhatsNew.Version = .current(),
        versionStore: WhatsNewVersionStore,
        catalog: [WhatsNew] = catalog
    ) -> WhatsNew? {
        guard let whatsNew = latestRelease(upTo: currentVersion, in: catalog) else { return nil }
        return versionStore.hasPresented(whatsNew) ? nil : whatsNew
    }

    static func latestRelease(upTo version: WhatsNew.Version, in catalog: [WhatsNew]) -> WhatsNew? {
        catalog.filter { $0.version <= version }.max { $0.version < $1.version }
    }

    /// 启动后自动弹出，同一版本只弹一次。
    @MainActor
    static func presentIfNeeded(
        from presenter: UIViewController,
        versionStore: WhatsNewVersionStore = UserDefaultsWhatsNewVersionStore()
    ) {
        // 已有其他弹窗（如自动签到提示）时不叠加
        guard presenter.presentedViewController == nil,
              let whatsNew = whatsNewToPresent(versionStore: versionStore),
              let viewController = WhatsNewViewController(whatsNew: whatsNew, versionStore: versionStore) else { return }
        presenter.present(viewController, animated: true)
    }

    /// 首次安装先看布局选择页，当前版本的介绍对新用户没有意义，记为已看过，避免下次启动再弹。
    static func markCurrentReleasePresented(
        currentVersion: WhatsNew.Version = .current(),
        versionStore: WriteableWhatsNewVersionStore = UserDefaultsWhatsNewVersionStore(),
        catalog: [WhatsNew] = catalog
    ) {
        guard let whatsNew = latestRelease(upTo: currentVersion, in: catalog) else { return }
        versionStore.save(presentedVersion: whatsNew.version)
    }

    /// 设置页手动查看，不受是否已展示限制。
    @MainActor
    static func makeViewController() -> UIViewController? {
        let current = WhatsNew.Version.current()
        guard let whatsNew = latestRelease(upTo: current, in: catalog) ?? catalog.first else { return nil }
        return WhatsNewViewController(whatsNew: whatsNew)
    }

    /// 一个版本的介绍页，标题和按钮固定，内容只需提供功能列表。
    static func release(_ version: WhatsNew.Version, features: [WhatsNew.Feature]) -> WhatsNew {
        WhatsNew(
            version: version,
            title: .init(text: .init(localized("release.title"))),
            features: features,
            primaryAction: WhatsNew.PrimaryAction(
                title: .init(localized("release.continue")),
                // 跟随 App 黑白主题，按钮用文字色反色
                backgroundColor: .primary,
                foregroundColor: Color(.systemBackground)
            )
        )
    }

    static func feature(
        systemName: String,
        tint: UIColor,
        title: String,
        subtitle: String
    ) -> WhatsNew.Feature {
        WhatsNew.Feature(
            // 仿系统设置图标：彩色圆角底 + 白色符号，页面其余部分保持黑白主题
            image: .init {
                Image(systemName: systemName)
                    .font(.fixed(size: 20, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color(tint))
                    )
            },
            title: WhatsNew.Text(title),
            subtitle: WhatsNew.Text(subtitle)
        )
    }
}
