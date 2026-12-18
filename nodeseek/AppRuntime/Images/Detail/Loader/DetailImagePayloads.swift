//
//  DetailImagePayloads.swift
//  nodeseek
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import UIKit

struct DetailOriginalFilePayload: Equatable {
    let data: Data
    let mimeType: String?
    let suggestedFileExtension: String
}

enum DetailOriginalFileError: Error, Equatable {
    case unavailable
}

struct DetailInlineImageResult {
    let image: UIImage?
    let resolvedKind: DetailImageKind?
    // 布局使用原图尺寸，不能把降采样后的像素尺寸当作小图。
    var originalSize: CGSize? = nil
    var animationAsset: DetailAnimatedImageAsset? = nil
    var isFallback = false

    static var failure: Self {
        Self(image: DetailImageFallback.image, resolvedKind: nil, isFallback: true)
    }
}

enum DetailImageLoadSource: String {
    case dataURL
    case disk
    case network
}

struct DetailDecodedImagePayload {
    let data: Data
    let mimeType: String?
    let image: UIImage
    let isFallback: Bool
}

struct DetailOriginalDataPayload {
    let data: Data
    let mimeType: String?
    let pixelSize: CGSize
    let isFallback: Bool
    let source: DetailImageLoadSource
    // 正文和预览共用全尺寸 SVG 位图，保存和分享仍使用 data 中的原文件。
    var renderedSVGImage: UIImage? = nil
}

struct DetailInlineImageCacheKey: Hashable {
    let url: URL
    let maxPixelWidth: Int
    let displayScaleKey: Int
}

struct DetailThumbnailResult {
    let cacheData: Data?
    let image: UIImage
    let quality: CGFloat
    let byteCount: Int
}
