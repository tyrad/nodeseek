//
//  AvatarCachePolicy.swift
//  nodeseek
//

import Foundation

/// 头像缓存策略：采用固定有效期并关闭访问续期，避免 URL 固定不变的头像长期不更新。
nonisolated enum AvatarCachePolicy {
    /// 磁盘缓存固定有效期（24 小时）。
    static let diskExpirationSeconds: TimeInterval = 24 * 60 * 60
    /// 内存缓存固定有效期（4 小时），保住单次浏览流畅度，同时避免长期后台存活拦住磁盘过期。
    static let memoryExpirationSeconds: TimeInterval = 4 * 60 * 60
    /// 内存缓存数量上限。
    static let memoryCountLimit = 400
    /// 内存缓存总成本上限（48 MB）。
    static let memoryTotalCostLimit = 48 * 1024 * 1024
    /// 磁盘缓存容量上限（50 MB）。
    static let diskSizeLimitBytes: UInt = 50 * 1024 * 1024
    /// 策略版本号；切到固定有效期后递增，用于一次性清理旧版 7 天续命磁盘缓存。
    static let policyVersion = 2
    /// 记录已执行策略版本的持久化键。
    static let policyVersionStorageKey = "com.nodeseek.avatar.cachePolicyVersion"

    /// 本地记录的版本缺失或低于当前版本时，需要触发一次性旧缓存清理。
    static func needsCacheReset(storedVersion: Int?) -> Bool {
        guard let storedVersion else { return true }
        return storedVersion < policyVersion
    }

    /// 设置页展示的头像缓存自动清理规则文案。
    static var storageRuleSummary: String {
        let hours = Int(diskExpirationSeconds / 3600)
        let megabytes = diskSizeLimitBytes / (1024 * 1024)
        return AppL10n.format("超过 %1$@ MB 或缓存满 %2$@ 小时后自动清理", megabytes, hours)
    }
}
