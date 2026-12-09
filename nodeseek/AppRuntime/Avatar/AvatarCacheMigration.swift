//
//  AvatarCacheMigration.swift
//  nodeseek
//

import Foundation
import Kingfisher

/// 头像缓存策略升级迁移：当缓存策略版本提升时，一次性清空旧版磁盘与内存缓存，
/// 避免已落盘文件按历史写入的 7 天 modificationDate 继续滞留。
@MainActor
enum AvatarCacheMigration {
    private static var inFlightCacheIDs: Set<ObjectIdentifier> = []

    /// 启动时调用：同步清空内存并在 Kingfisher 串行磁盘队列上排入清盘任务，
    /// 保证后续磁盘读写均在清盘完成后执行；清盘完成后记录版本号。
    @discardableResult
    static func migrateIfNeeded(
        cache: ImageCache? = nil,
        defaults: UserDefaults = .standard,
        completion: (@MainActor () -> Void)? = nil
    ) -> Bool {
        let cache = cache ?? AvatarImageLoadingOptions.cache
        let stored = defaults.object(forKey: AvatarCachePolicy.policyVersionStorageKey) as? Int
        guard AvatarCachePolicy.needsCacheReset(storedVersion: stored) else {
            completion?()
            return false
        }
        let cacheID = ObjectIdentifier(cache)
        guard inFlightCacheIDs.insert(cacheID).inserted else {
            return false
        }

        let defaultsBox = UncheckedSendableBox(value: defaults)
        let completionBox = UncheckedSendableBox(value: completion)
        cache.clearMemoryCache()
        cache.clearDiskCache {
            Task { @MainActor in
                inFlightCacheIDs.remove(cacheID)
                defaultsBox.value.set(AvatarCachePolicy.policyVersion, forKey: AvatarCachePolicy.policyVersionStorageKey)
                AppLog.info(.image, "已完成头像缓存策略迁移，清理旧版缓存 version=\(AvatarCachePolicy.policyVersion)")
                completionBox.value?()
            }
        }
        return true
    }
}

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}
