//
//  DetailImageMemoryCache.swift
//  nodeseek
//

import Foundation
import UIKit

/// 正文图片的内存缓存。
/// 加载器是全局单例，用普通字典会把看过的每张图都留在内存里；
/// 这里按解码后的像素字节计开销，超出上限或系统内存紧张时由 NSCache 自动淘汰，淘汰后再从磁盘缓存解码。
final class DetailImageMemoryCache<Key: Hashable> {
    private final class WrappedKey: NSObject {
        let key: Key

        init(_ key: Key) {
            self.key = key
        }

        override var hash: Int { key.hashValue }

        override func isEqual(_ object: Any?) -> Bool {
            (object as? WrappedKey)?.key == key
        }
    }

    private final class Entry {
        let result: DetailInlineImageResult

        init(_ result: DetailInlineImageResult) {
            self.result = result
        }
    }

    private let cache = NSCache<WrappedKey, Entry>()

    init(totalCostLimit: Int) {
        cache.totalCostLimit = totalCostLimit
    }

    subscript(key: Key) -> DetailInlineImageResult? {
        get { cache.object(forKey: WrappedKey(key))?.result }
        set {
            guard let newValue else {
                cache.removeObject(forKey: WrappedKey(key))
                return
            }
            cache.setObject(Entry(newValue), forKey: WrappedKey(key), cost: Self.cost(of: newValue))
        }
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    static func cost(of result: DetailInlineImageResult) -> Int {
        guard let image = result.image else { return 1 }
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        return max(1, Int(pixels * 4))
    }
}
