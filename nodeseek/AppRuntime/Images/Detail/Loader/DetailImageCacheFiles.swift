//
//  DetailImageCacheFiles.swift
//  nodeseek
//
//  Created by Codex on 2026/5/10.
//

import CryptoKit
import Foundation

nonisolated struct DetailImageCacheFiles {
    let cacheDirectory: URL

    var thumbnailCacheDirectory: URL {
        cacheDirectory.appendingPathComponent("thumbnails", isDirectory: true)
    }

    func clearThumbnails() throws {
        try CacheDirectoryDiscarder.discard(thumbnailCacheDirectory)
    }

    func thumbnailByteSize() -> Int {
        DiskCacheTrimmer.byteSize(of: thumbnailCacheDirectory)
    }

    func thumbnailCacheURL(for imageURL: URL) -> URL {
        thumbnailCacheDirectory.appendingPathComponent("\(cacheKey(for: imageURL)).jpg", isDirectory: false)
    }

    func writeData(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: [.atomic])
        ImageDiskCacheMaintenance.shared.noteWrite(bytes: data.count)
    }

    private func cacheKey(for imageURL: URL) -> String {
        let data = Data(imageURL.absoluteString.utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
