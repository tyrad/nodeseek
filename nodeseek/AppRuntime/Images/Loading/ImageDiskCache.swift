//
//  ImageDiskCache.swift
//  nodeseek
//
//  Created by Codex on 2026/5/9.
//

import CryptoKit
import Foundation

final class ImageDiskCache {
    private let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    func data(for url: URL) -> Data? {
        let fileURL = cacheURL(for: url)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        DiskCacheTrimmer.markUsed(fileURL)
        return data
    }

    func store(_ data: Data, for url: URL) throws {
        let fileURL = cacheURL(for: url)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: [.atomic])
        ImageDiskCacheMaintenance.shared.noteWrite(bytes: data.count)
    }

    func clear() throws {
        try CacheDirectoryDiscarder.discard(directory)
    }

    func cacheURL(for url: URL) -> URL {
        directory.appendingPathComponent(cacheKey(for: url), isDirectory: false)
    }

    private func cacheKey(for url: URL) -> String {
        let data = Data(url.absoluteString.utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
