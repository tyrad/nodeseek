//
//  AvatarOriginalPhotoLoader.swift
//  nodeseek
//

import Foundation
import UIKit

/// 个人主页点开头像查看全屏大图时的加载器：
/// 直接拉取最新原图（不经过帖子原图 14 天缓存），成功后同步回写小头像缓存并通知页面更新。
enum AvatarOriginalPhotoLoader {
    private static let maxPreviewPixelSize = 2048
    private static let svgPreviewSize = CGSize(width: 512, height: 512)

    @MainActor
    static func photo(
        for url: URL,
        loader: AvatarImageLoader? = nil
    ) async -> DetailPhotoBrowserPresenter.RemotePhoto? {
        let loader = loader ?? .shared
        guard let payload = await loader.fetchOriginalAvatarData(from: url, refreshFromOrigin: true),
              !Task.isCancelled else {
            return nil
        }

        let displayImage: UIImage?
        if SVGContentInspector.looksLikeSVG(payload.data) {
            let scale = UIScreen.main.scale
            let size = svgPreviewSize
            displayImage = await Task.detached(priority: .userInitiated) {
                SVGImageRenderer.image(from: payload.data, size: size, scale: scale)
            }.value
        } else {
            displayImage = ImageRenderer.limitedImage(
                data: payload.data,
                mimeType: payload.mimeType,
                maxPixelSize: maxPreviewPixelSize
            )
        }
        guard let displayImage, !Task.isCancelled else { return nil }

        _ = await loader.syncAvatarThumbnail(fromOriginalData: payload.data, for: url)
        let original = DetailOriginalFilePayload(
            data: payload.data,
            mimeType: payload.mimeType,
            suggestedFileExtension: DetailImageLoader.suggestedFileExtension(for: url, mimeType: payload.mimeType)
        )
        return DetailPhotoBrowserPresenter.RemotePhoto(image: displayImage, original: original)
    }
}
