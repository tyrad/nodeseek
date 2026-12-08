import UIKit

// 后台任务独占 TextKit 对象，视图只接收位图、字符范围及其几何位置。
nonisolated struct DetailTextSnapshot: Sendable {
    nonisolated struct Tile: Sendable {
        let rect: CGRect
        let image: CGImage
    }

    nonisolated struct CharacterBox: Sendable {
        let range: NSRange
        let rect: CGRect
        let line: Int
        let rtl: Bool
        let link: URL?
    }

    nonisolated struct Sticker: Sendable {
        let range: NSRange
        let rect: CGRect
        let token: String
        let url: URL
    }

    let string: String
    let size: CGSize
    let tiles: [Tile]
    let dark: Bool
    // 单色正文只取位图的 alpha 作遮罩；彩色文字另有按需绘制的配色。
    let alternatePalette: DetailTextAlternatePalette?
    let characters: [CharacterBox]
    let stickers: [Sticker]
    nonisolated struct Line: Sendable {
        let characters: Range<Int>
        let maxY: CGFloat
    }

    let lines: [Line]

    func characterIndex(at offset: Int) -> Int {
        var lower = 0
        var upper = characters.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if NSMaxRange(characters[mid].range) <= offset { lower = mid + 1 } else { upper = mid }
        }
        return min(lower, characters.count - 1)
    }

    func line(at y: CGFloat) -> Range<Int>? {
        guard !lines.isEmpty else { return nil }
        var lower = 0
        var upper = lines.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if lines[mid].maxY <= y { lower = mid + 1 } else { upper = mid }
        }
        return lines[min(lower, lines.count - 1)].characters
    }

    func copyText(in range: NSRange) -> String {
        let result = NSMutableString(string: (string as NSString).substring(with: range))
        for sticker in stickers.reversed() where NSIntersectionRange(range, sticker.range).length > 0 {
            result.replaceCharacters(in: NSRange(location: sticker.range.location - range.location, length: 1), with: sticker.token)
        }
        return result as String
    }
}

nonisolated struct DetailTextAppearance: Sendable, Equatable {
    let width: CGFloat
    let pointSize: CGFloat
    let scale: CGFloat
    let dark: Bool
    var compactWidth = false

    func hasSameLayout(as other: Self) -> Bool {
        width == other.width && pointSize == other.pointSize && scale == other.scale && compactWidth == other.compactWidth
    }
}

nonisolated struct DetailTextSegment: Sendable {
    let runs: [DetailDocument.Inline]
    let pointSize: CGFloat
    var isListItem = false
    var isHeading = false
    var isAccentHeading = false
    var endsList = false
    var inQuote = false
    /// 列表嵌套层级，1 为顶层；每深一层整体右移一个悬挂缩进。
    var listLevel = 1
    /// 签名样式：统一常规字重、次要文字色和签名链接色，段落紧凑。
    var isSignature = false

    // 沿用站点网页样式表：段落后 12，标题前 18、后 8，列表项之间 6。
    var spacingBefore: CGFloat { isHeading ? 18 : 0 }
    var spacingAfter: CGFloat { isSignature ? 2 : isHeading ? 8 : (isListItem && !endsList ? 6 : 12) }
}

nonisolated enum DetailTextTypesetter {
    // 使用自有属性保存跳转目标，避免 NSLayoutManager 强制覆盖站点链接颜色及下划线。
    private static let accentInk = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor.systemGreen.resolvedColor(with: traits) : NodeSeekLinkStyle.color
    }
    private static let linkTarget = NSAttributedString.Key("DetailTextLinkTarget")
    /// 正文行高是字号的倍数。
    static let bodyLineHeight: CGFloat = 1.3
    /// 行内代码底色两侧的间隙。
    private static let codeGap: CGFloat = 4

    // 附件只负责预留空间。显式透明图避免 TextKit 在媒体视图下绘制默认文件图标。
    private static let attachmentPlaceholder: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in }
    }()


    private static func needsColorGlyph(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let base = scalars.first, base.properties.isEmoji else { return false }
        // 数字、# 和 * 单独出现是普通文字，组合成键帽时才需要保留字形颜色。
        if base.isASCII { return scalars.contains("\u{20E3}") }
        return !scalars.contains("\u{FE0E}")
    }

    static func layout(_ segments: [DetailTextSegment], appearance: DetailTextAppearance,
                       width: CGFloat) throws -> DetailTextSnapshot {
        let traits = UITraitCollection(userInterfaceStyle: appearance.dark ? .dark : .light)
        let storage = NSTextStorage()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = DTCoreTextHTMLContentRenderer.Layout.bodyLineSpacing
        var attachments: [(index: Int, size: CGSize, token: String, url: URL)] = []
        var codeRanges: [NSRange] = []
        var usesOnlyBodyInk = true
        for (index, segment) in segments.enumerated() {
            if index > 0 {
                // 两个换行保留复制出的段落。空行单独测量，避免按正文字号撑高。
                let gap = NSMutableParagraphStyle()
                gap.minimumLineHeight = segments[index-1].spacingAfter + segment.spacingBefore
                gap.maximumLineHeight = gap.minimumLineHeight
                storage.append(NSAttributedString(string: "\n", attributes: [.font: AppTypography.font(exactPointSize: segments[index-1].pointSize), .paragraphStyle: paragraph]))
                storage.append(NSAttributedString(string: "\n", attributes: [.font: AppTypography.font(exactPointSize: 1), .paragraphStyle: gap]))
            }
            let pointSize = segment.pointSize
            let start = storage.length
            let foreground = segment.isSignature ? NodeSeekSignatureStyle.textColor
                : segment.isAccentHeading ? Self.accentInk : ReadingColors.text
            let runLinkColor = segment.isSignature ? NodeSeekSignatureStyle.linkColor : NodeSeekLinkStyle.color
            for run in segment.runs {
                switch run {
                case let .text(string, style, url):
                    // 行内代码与正文同字号，靠等宽字体和底色区分。
                    var font = style.contains(.code) ? AppTypography.monospacedFont(exactPointSize: pointSize, weight: .regular)
                        : AppTypography.font(exactPointSize: pointSize)
                    var options = font.fontDescriptor.symbolicTraits
                    if style.contains(.bold) && !segment.isSignature { options.insert(.traitBold) }
                    if style.contains(.italic) && !segment.isSignature { options.insert(.traitItalic) }
                    if let descriptor = font.fontDescriptor.withSymbolicTraits(options) {
                        font = UIFont(descriptor: descriptor, size: font.pointSize)
                    }
                    if usesOnlyBodyInk {
                        usesOnlyBodyInk = !segment.isSignature && !segment.isAccentHeading && url == nil
                            && !style.contains(.code) && !string.contains(where: Self.needsColorGlyph)
                    }
                    let ink = url == nil ? foreground : runLinkColor
                    var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
                    if let url { attrs[linkTarget] = url }
                    if style.contains(.strike) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                    if style.contains(.code), !string.isEmpty {
                        // 底色左右各留出间隙，避免贴住前后文字。
                        if storage.length > start { storage.addAttribute(.kern, value: Self.codeGap, range: NSRange(location: storage.length - 1, length: 1)) }
                        codeRanges.append(NSRange(location: storage.length, length: (string as NSString).length))
                        let code = NSMutableAttributedString(string: string, attributes: attrs)
                        code.addAttribute(.kern, value: Self.codeGap, range: NSRange(location: code.length - 1, length: 1))
                        storage.append(code)
                        continue
                    }
                    storage.append(NSAttributedString(string: string, attributes: attrs))
                case let .sticker(token, url):
                    let original = StickerAspectRatioCache.shared.cachedSourceSize(for: url) ?? .zero
                    let size = DetailImageLayout.presentation(for: original, maxWidth: width, kind: .sticker).size
                    let attachment = NSTextAttachment()
                    attachment.image = attachmentPlaceholder
                    attachment.bounds = CGRect(origin: .zero, size: size)
                    attachments.append((storage.length, size, token, url))
                    storage.append(NSAttributedString(attachment: attachment))
                }
            }
            let style = paragraph.mutableCopy() as! NSMutableParagraphStyle
            // 按 CSS line-height 排版：行高为字号乘倍数后取整，额外行距不再叠加。
            style.lineSpacing = 0
            // 签名行距为 2，约为字号的 1.2 倍再加 2。
            style.minimumLineHeight = segment.isSignature ? ceil(pointSize * 1.2 + 2) : ceil(pointSize * (segment.isHeading ? 1.28 : Self.bodyLineHeight))
            // 中文回退到苹方，自然行高约 1.4 倍，只设下限压不下来；含表情的段落不封顶，免得表情盖住上一行。
            if !segment.isSignature, !segment.isHeading,
               !segment.runs.contains(where: { if case .sticker = $0 { return true } else { return false } }) {
                style.maximumLineHeight = style.minimumLineHeight
            }
            if segment.isListItem {
                // 列表符号顶格，换行悬挂缩进 22；引用内不缩进。
                let nested = CGFloat(max(0, segment.listLevel - 1)) * 22
                style.firstLineHeadIndent = nested
                style.headIndent = nested + (segment.inQuote ? 0 : 22)
            }
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: storage.length - start))
        }
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        let height = max(1, ceil(used.maxY))
        let renderedWidth = appearance.compactWidth ? min(width, ceil(used.maxX)) : width
        let size = CGSize(width: max(1, renderedWidth), height: height)
        let string = storage.string as NSString
        var characters: [DetailTextSnapshot.CharacterBox] = []
        var stickers: [DetailTextSnapshot.Sticker] = []
        var index = 0
        var attachmentIndex = 0
        while index < string.length {
            try Task.checkCancellation()
            let range = string.rangeOfComposedCharacterSequence(at: index)
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { index = NSMaxRange(range); continue }
            var line = NSRange()
            let lineRect = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &line)
            var level: UInt8 = 0
            layout.getGlyphs(in: NSRange(location: glyphs.location, length: 1), glyphs: nil, properties: nil, characterIndexes: nil, bidiLevels: &level)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            if attachmentIndex < attachments.count, attachments[attachmentIndex].index == index {
                let attachment = attachments[attachmentIndex]
                let baseline = layout.location(forGlyphAt: glyphs.location)
                let frame = CGRect(origin: CGPoint(x: lineRect.minX + baseline.x, y: lineRect.minY + baseline.y - attachment.size.height), size: attachment.size)
                stickers.append(.init(range: range, rect: frame, token: attachment.token, url: attachment.url))
                rect = frame
                attachmentIndex += 1
            } else if let font = storage.attribute(.font, at: index, effectiveRange: nil) as? UIFont {
                // 同行的高表情不应把普通文字的选择手柄顶到附件上沿。
                let baseline = lineRect.minY + layout.location(forGlyphAt: glyphs.location).y
                rect.origin.y = max(lineRect.minY, baseline - font.ascender)
                rect.size.height = max(0, min(lineRect.maxY, baseline - font.descender) - rect.minY)
            }
            rect.size.width = max(1, rect.width)
            characters.append(.init(range: range, rect: rect, line: line.location, rtl: level % 2 == 1, link: storage.attribute(linkTarget, at: index, effectiveRange: nil) as? URL))
            index = NSMaxRange(range)
        }

        // 行内代码按行合并字符框，画圆角底色；只缩小字号不够醒目。
        var codeBoxes: [CGRect] = []
        // 字符框和代码区间都按文字顺序排列，一起往后走一遍，不必每段都扫描全部字符。
        var cursor = 0
        for range in codeRanges {
            var box: (line: Int, rect: CGRect)?
            while cursor < characters.count, NSMaxRange(characters[cursor].range) <= range.location { cursor += 1 }
            var next = cursor
            while next < characters.count, characters[next].range.location < NSMaxRange(range) {
                let character = characters[next]
                next += 1
                guard NSIntersectionRange(character.range, range).length > 0 else { continue }
                let glyph = CGRect(x: character.rect.minX, y: character.rect.minY,
                                   width: NSMaxRange(character.range) == NSMaxRange(range) ? character.rect.width - Self.codeGap : character.rect.width,
                                   height: character.rect.height)
                if let current = box, current.line == character.line {
                    box = (current.line, current.rect.union(glyph))
                } else {
                    if let current = box { codeBoxes.append(current.rect) }
                    box = (character.line, glyph)
                }
            }
            if let current = box { codeBoxes.append(current.rect) }
        }
        codeBoxes = codeBoxes.map { $0.insetBy(dx: -Self.codeGap / 2, dy: 0) }
        var lines: [DetailTextSnapshot.Line] = []
        var start = 0
        while start < characters.count {
            let glyph = characters[start].line
            var end = start + 1
            while end < characters.count, characters[end].line == glyph { end += 1 }
            // 附件与文字共享基线，但各自的底边不同。触点属于哪一行由整行的布局框决定。
            let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            lines.append(.init(characters: start..<end, maxY: rect.maxY))
            start = end
        }
        let tiles = try drawTiles(storage: storage, size: size, scale: appearance.scale, traits: traits, codeBoxes: codeBoxes)
        let text = storage.string
        let alternate = usesOnlyBodyInk ? nil : DetailTextAlternatePalette(storage: storage, size: size, scale: appearance.scale,
                                                   dark: !appearance.dark, codeBoxes: codeBoxes)
        return .init(string: text, size: size, tiles: tiles, dark: appearance.dark, alternatePalette: alternate,
                     characters: characters, stickers: stickers, lines: lines)
    }

    fileprivate static func drawTiles(storage: NSTextStorage, size: CGSize, scale: CGFloat,
                                      traits: UITraitCollection, codeBoxes: [CGRect]) throws -> [DetailTextSnapshot.Tile] {
        let layout = storage.layoutManagers[0]
        let container = layout.textContainers[0]
        let codeFill = UIColor.secondarySystemFill.resolvedColor(with: traits)

        var tiles: [DetailTextSnapshot.Tile] = []
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        var y: CGFloat = 0
        while y < size.height {
            try Task.checkCancellation()
            let rect = CGRect(x: 0, y: y, width: size.width, height: min(384, size.height - y))
            let glyphRange = layout.glyphRange(forBoundingRect: rect, in: container)
            let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
                traits.performAsCurrent {
                    let origin = CGPoint(x: 0, y: -rect.minY)
                    codeFill.setFill()
                    for box in codeBoxes where box.intersects(rect) {
                        UIBezierPath(roundedRect: box.offsetBy(dx: 0, dy: -rect.minY), cornerRadius: 3).fill()
                    }
                    layout.drawBackground(forGlyphRange: glyphRange, at: origin)
                    layout.drawGlyphs(forGlyphRange: glyphRange, at: origin)
                }
            }
            if let cgImage = image.cgImage { tiles.append(.init(rect: rect, image: cgImage)) }
            y = rect.maxY
        }
        return tiles
    }
}

// 首次换色时继续使用原来的字形与换行。绘制完成后释放 TextKit 对象，后续切换直接复用位图。
actor DetailTextAlternatePalette {
    private var storage: NSTextStorage?
    private var tiles: [DetailTextSnapshot.Tile]?
    private let size: CGSize
    private let scale: CGFloat
    private let dark: Bool
    private let codeBoxes: [CGRect]

    init(storage: sending NSTextStorage, size: CGSize, scale: CGFloat, dark: Bool, codeBoxes: [CGRect]) {
        self.storage = storage
        self.size = size
        self.scale = scale
        self.dark = dark
        self.codeBoxes = codeBoxes
    }

    func renderedTiles() throws -> [DetailTextSnapshot.Tile] {
        if let tiles { return tiles }
        guard let storage else { return [] }
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let result = try DetailTextTypesetter.drawTiles(storage: storage, size: size, scale: scale, traits: traits, codeBoxes: codeBoxes)
        tiles = result
        self.storage = nil
        return result
    }
}
