//
//  UserContentTypographyTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/5/11.
//

import Testing
import UIKit
@testable import nodeseek

struct UserContentTypographyTests {
    @MainActor @Test func collectionTitleUses16PointBaselineAndFollowsAppTextSize() throws {
        let settings = AppTextSizeSettings.shared
        let originalOffset = settings.pointOffset
        defer { settings.setPointOffset(originalOffset) }
        settings.reset()
        let cell = UserCollectionCell(style: .default, reuseIdentifier: nil)
        let record = UserCollectionRecord(title: "标题", postID: 1, rank: 0)
        func title(in view: UIView) -> UILabel? {
            if let label = view as? UILabel, label.text == "标题" { return label }
            return view.subviews.compactMap { title(in: $0) }.first
        }
        for offset in [AppTextSizeSettings.defaultPointOffset, AppTextSizeSettings.maximumPointOffset] {
            settings.setPointOffset(offset)
            cell.configure(record)
            let text = try #require(title(in: cell)?.attributedText)
            let font = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            #expect(font.pointSize == 16 + offset)
        }
    }
}
