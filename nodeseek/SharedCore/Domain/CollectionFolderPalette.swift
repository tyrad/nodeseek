//
//  CollectionFolderPalette.swift
//  nodeseek
//
//  分类颜色按名称算出，不存进 JSON，也不让用户挑。
//

import Foundation

nonisolated enum CollectionFolderPalette {
    /// 色池大小，对应 Assets 里的 CollectionFolder0 到 CollectionFolder7。
    static let count = 8

    /// 用固定的 FNV-1a 哈希，而不是 Swift 的 hashValue（每次启动会变），
    /// 保证重启后、以后 iCloud 同步到其他设备上颜色都一致。
    static func index(for name: String) -> Int {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var hash: UInt32 = 0x811C_9DC5
        for byte in trimmed.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return Int(hash % UInt32(count))
    }
}
