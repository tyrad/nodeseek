//
//  SettingsManagers.swift
//  nodeseek
//

import Foundation
import Kingfisher
import WebKit

/// 缓存分析页的一项占用。
struct StorageUsageItem: Equatable {
    enum Kind: CaseIterable {
        case postImages, postThumbnails, avatars, otherImages, webPages

        var title: String {
            switch self {
            case .postImages: "帖子原图"
            case .postThumbnails: "帖子缩略图"
            case .avatars: "头像"
            case .otherImages: "私信等其他图片"
            case .webPages: "网页缓存"
            }
        }

        var detail: String {
            switch self {
            case .postImages: "超过 100 MB 或 14 天未查看时自动清理"
            case .postThumbnails: "超过 50 MB 或 14 天未查看时自动清理"
            case .avatars: "超过 50 MB 或 7 天未查看时自动清理"
            case .otherImages: "7 天未查看时自动清理"
            case .webPages: "由系统管理容量"
            }
        }
    }

    let kind: Kind
    let bytes: UInt64
}

struct StorageUsage: Equatable {
    /// 清除缓存会删除的各项。
    var items: [StorageUsageItem]
    /// 调试用文件日志，不随清除缓存删除。
    var logBytes: UInt64

    var cacheBytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }
}

@MainActor
protocol SettingsCacheManaging: AnyObject {
    func storageUsage() async -> StorageUsage
    func clearPreservingCookies() async throws
}

extension SettingsCacheManaging {
    func cacheByteSize() async -> UInt64 {
        await storageUsage().cacheBytes
    }
}

@MainActor
protocol SettingsSessionManaging: AnyObject {
    func logout() async
}

final class DefaultSettingsCacheManager: SettingsCacheManaging {
    func storageUsage() async -> StorageUsage {
        // 先按规则清掉超限和过期的部分，显示的占用才不会超过页面上写的上限。
        await ImageDiskCacheMaintenance.shared.trimNow()
        await AvatarImageLoadingOptions.cache.cleanExpiredDiskCache()
        await ImageCache.default.cleanExpiredDiskCache()
        // 遍历缓存目录可能有上千个文件，放到后台算，避免卡住设置页。
        let files = await Task.detached(priority: .userInitiated) { () -> (posts: Int, thumbnails: Int, webKit: UInt64, log: UInt64) in
            (
                ImageDataLoader.defaultCacheDirectoryByteSize(),
                DetailImageCacheFiles(cacheDirectory: DetailImageLoader.defaultCacheDirectory).thumbnailByteSize(),
                Self.directoryByteSize(Self.webKitCacheDirectory),
                Self.fileByteSize(AppLog.fileLogURL)
            )
        }.value
        let kingfisherSize = (try? await ImageCache.default.diskStorageSize) ?? 0
        let avatarSize = (try? await AvatarImageLoadingOptions.cache.diskStorageSize) ?? 0
        let urlCacheSize = UInt64(max(URLCache.shared.currentDiskUsage, 0))
        return StorageUsage(
            items: [
                StorageUsageItem(kind: .postImages, bytes: UInt64(max(files.posts, 0))),
                StorageUsageItem(kind: .postThumbnails, bytes: UInt64(max(files.thumbnails, 0))),
                StorageUsageItem(kind: .avatars, bytes: UInt64(avatarSize)),
                StorageUsageItem(kind: .otherImages, bytes: UInt64(kingfisherSize)),
                StorageUsageItem(kind: .webPages, bytes: files.webKit + urlCacheSize)
            ],
            logBytes: files.log
        )
    }

    private nonisolated static var webKitCacheDirectory: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("WebKit", isDirectory: true)
    }

    private nonisolated static func fileByteSize(_ url: URL) -> UInt64 {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        return size?.uint64Value ?? 0
    }

    private nonisolated static func directoryByteSize(_ directory: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: UInt64 = 0
        for case let url as URL in enumerator {
            total += UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    func clearPreservingCookies() async throws {
        try DetailImageLoader.shared.clearDetailImageCache()
        try ImageDataLoader.shared.clearCache()
        ImageCache.default.clearMemoryCache()
        await ImageCache.default.clearDiskCache()
        AvatarImageLoadingOptions.cache.clearMemoryCache()
        await AvatarImageLoadingOptions.cache.clearDiskCache()
        URLCache.shared.removeAllCachedResponses()
        await clearWebViewCachesPreservingCookies()
    }

    private func clearWebViewCachesPreservingCookies() async {
        let dataTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache
        ]
        await WKWebsiteDataStore.default().removeData(
            ofTypes: dataTypes,
            modifiedSince: Date(timeIntervalSince1970: 0)
        )
    }

    /// 切换账号或退出登录时清理 URLCache、WebKit 页面缓存以及 localStorage/sessionStorage（保留 Cookie）。
    static func clearSessionWebCachesPreservingCookies() async {
        URLCache.shared.removeAllCachedResponses()
        let dataTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeLocalStorage,
            WKWebsiteDataTypeSessionStorage
        ]
        await WKWebsiteDataStore.default().removeData(
            ofTypes: dataTypes,
            modifiedSince: Date(timeIntervalSince1970: 0)
        )
    }
}

final class DefaultSettingsSessionManager: SettingsSessionManaging {
    private let cookieSession: NodeSeekCookieSessionManaging
    private let currentAccountStore: CurrentAccountStore
    private let nodeImageAPIKeyStore: NodeImageAPIKeyStoring
    private let defaults: UserDefaults
    private let usesMultiAccountCoordinator: Bool

    init(
        cookieBridge: CookieBridge? = nil,
        cookieSession: NodeSeekCookieSessionManaging? = nil,
        currentAccountStore: CurrentAccountStore = .shared,
        nodeImageAPIKeyStore: NodeImageAPIKeyStoring = KeychainNodeImageAPIKeyStore(),
        defaults: UserDefaults = .standard,
        usesMultiAccountCoordinator: Bool? = nil
    ) {
        let isDefaultConfiguration = cookieBridge == nil
            && cookieSession == nil
            && currentAccountStore === CurrentAccountStore.shared
            && defaults === UserDefaults.standard
        self.usesMultiAccountCoordinator = usesMultiAccountCoordinator ?? isDefaultConfiguration
        self.cookieSession = cookieSession ?? NodeSeekCookieSession(bridge: cookieBridge ?? CookieBridge())
        self.currentAccountStore = currentAccountStore
        self.nodeImageAPIKeyStore = nodeImageAPIKeyStore
        self.defaults = defaults
    }

    // 退出时 Cookie 删除可能尚未落盘，进程就被终止。下次启动先补清，再预热 WebView。
    func startPendingCleanup() -> Task<Void, Never>? {
        guard defaults.bool(forKey: CurrentAccountStore.pendingLogoutCleanupKey) else { return nil }
        return Task { @MainActor in
            AppLog.debug(.account, "开始冷启动退出清理")
            await clearLocalSession(atLaunch: true)
            AppLog.debug(.account, "完成冷启动退出清理")
        }
    }

    func logout() async {
        if usesMultiAccountCoordinator {
            _ = await AccountsModule.logoutCurrentAccount()
            return
        }
        await clearLocalSession(atLaunch: false)
        NotificationCenter.default.post(name: .nodeSeekAccountSessionDidChange, object: nil)
        NotificationCenter.default.post(name: .nodeSeekLoginSessionDidClose, object: nil)
    }

    private func clearLocalSession(atLaunch: Bool) async {
        await currentAccountStore.beginLogoutCleanup()
        await cookieSession.clearAccountSessionCookies()
        await currentAccountStore.finishLogoutCleanup(atLaunch: atLaunch)
    }
}

private extension WKWebsiteDataStore {
    func removeData(ofTypes dataTypes: Set<String>, modifiedSince date: Date) async {
        await withCheckedContinuation { continuation in
            removeData(ofTypes: dataTypes, modifiedSince: date) {
                continuation.resume()
            }
        }
    }
}
