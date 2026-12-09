//
//  AvatarImageLoadingOptions.swift
//  nodeseek
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import Kingfisher
import UIKit

enum AvatarImageLoadingOptions {
    static let targetSize = CGSize(width: 56, height: 56)

    /// 头像独立缓存：与帖子大图隔离，采用固定有效期且不因查看续期，
    /// 保证单次浏览命中内存流畅滑动，同时让固定 URL 的用户头像按期更新。
    static let cache: ImageCache = makeCache(name: "NodeSeekAvatar")

    static func makeCache(name: String) -> ImageCache {
        let cache = ImageCache(name: name)
        cache.memoryStorage.config.expiration = .seconds(AvatarCachePolicy.memoryExpirationSeconds)
        cache.memoryStorage.config.countLimit = AvatarCachePolicy.memoryCountLimit
        cache.memoryStorage.config.totalCostLimit = AvatarCachePolicy.memoryTotalCostLimit
        cache.memoryStorage.config.keepWhenEnteringBackground = true
        cache.diskStorage.config.expiration = .seconds(AvatarCachePolicy.diskExpirationSeconds)
        cache.diskStorage.config.sizeLimit = AvatarCachePolicy.diskSizeLimitBytes
        return cache
    }

    static func makeDownloader(name: String = "NodeSeekAvatarDownloader") -> ImageDownloader {
        let downloader = ImageDownloader(name: name)
        downloader.sessionConfiguration = makeSessionConfiguration()
        return downloader
    }

    static func makeOptions(
        downloader: ImageDownloader,
        refreshFromOrigin: Bool = false,
        cache: ImageCache? = nil
    ) -> KingfisherOptionsInfo {
        let targetCache = cache ?? self.cache
        return [
            .processor(AvatarImageProcessor(size: targetSize)),
            .scaleFactor(UIScreen.main.scale),
            .requestModifier(AnyModifier { request in
                var request = request
                WebRequestFingerprint.applyImageHeaders(to: &request)
                if refreshFromOrigin {
                    // 换头像后 URL 不变，带 no-cache 让 CDN 向源站重新验证。
                    request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                    request.setValue("no-cache", forHTTPHeaderField: "Pragma")
                }
                return request
            }),
            .downloader(downloader),
            .targetCache(targetCache),
            .cacheSerializer(AvatarCacheSerializer.default),
            .memoryCacheExpiration(.seconds(AvatarCachePolicy.memoryExpirationSeconds)),
            .memoryCacheAccessExtendingExpiration(.none),
            .diskCacheExpiration(.seconds(AvatarCachePolicy.diskExpirationSeconds)),
            .diskCacheAccessExtendingExpiration(.none),
            .transition(.fade(0.2))
        ]
    }

    static func makeOriginalRequest(for url: URL, refreshFromOrigin: Bool = true) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        WebRequestFingerprint.applyImageHeaders(to: &request)
        if refreshFromOrigin {
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        }
        return request
    }

    static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 20
        return configuration
    }
}
