//
//  DetailImageLayoutTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/4/28.
//

import CoreGraphics
import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import NodeSeekCore
#else
    @testable import nodeseek
#endif

struct DetailImageLayoutTests {
    @Test func placeholderUsesFixedStickerHeight() {
        let size = DetailImageLayout.placeholderSize(
            maxWidth: 320,
            kind: .sticker
        )

        #expect(size.width == 65)
        #expect(size.height == 65)
    }

    @Test func stickerPlaceholderKeepsFixedHeightWhenWidthIsConstrained() {
        let size = DetailImageLayout.placeholderSize(
            maxWidth: 32,
            kind: .sticker
        )

        #expect(size.width == 32)
        #expect(size.height == 65)
    }

    @Test func placeholderUsesFullWidthThreeQuarterHeightForNormalImage() {
        let size = DetailImageLayout.placeholderSize(
            maxWidth: 320,
            kind: .normal
        )

        #expect(size.width == 320)
        #expect(size.height == 240)
    }

    @Test func reportImagePlaceholderUsesFullWidth() {
        let presentation = DetailImageLayout.presentation(
            for: .zero,
            maxWidth: 320,
            kind: .report
        )

        #expect(presentation.size.width == 320)
        #expect(presentation.size.height > 320)
        #expect(presentation.mode == .aspectFit)
    }

    @Test func fixedNormalImageUsesHalfAvailableWidth() {
        let size = DetailImageLayout.fixedNormalImageSize(maxWidth: 375)

        #expect(size.width == 187)
        #expect(size.height == 187)
    }

    @Test func normalPhotoPreservesAspectRatio() {
        let presentation = DetailImageLayout.presentation(
            for: CGSize(width: 1200, height: 800),
            maxWidth: 320,
            kind: .normal
        )

        #expect(presentation.size.width == 320)
        #expect(abs(presentation.size.height - 320 * 2 / 3) < 0.001)
        #expect(presentation.mode == .aspectFit)
        #expect(presentation.targetPointSide == 320)
    }

    @Test func portraitImageFitsHeightLimit() {
        let presentation = DetailImageLayout.presentation(
            for: CGSize(width: 800, height: 2000),
            maxWidth: 320,
            kind: .normal
        )

        #expect(presentation.size == CGSize(width: 128, height: 320))
        #expect(presentation.mode == .aspectFit)
        #expect(presentation.targetPointSide == 320)
    }

    @Test(arguments: [
        (CGSize(width: 1000, height: 1000), CGSize(width: 320, height: 320), DetailImageDisplayMode.aspectFit),
        (CGSize(width: 1920, height: 1080), CGSize(width: 320, height: 180), .aspectFit),
        (CGSize(width: 1170, height: 2532), CGSize(width: 320.0 * 1170 / 2532, height: 320), .aspectFit),
        (CGSize(width: 750, height: 4500), CGSize(width: 320, height: 240), .topCrop),
        (CGSize(width: 100, height: 1000), CGSize(width: 100, height: 75), .topCrop),
        (CGSize(width: 100, height: 320), CGSize(width: 100, height: 75), .topCrop),
        (CGSize(width: 80, height: 120), CGSize(width: 80, height: 120), .aspectFit),
        (CGSize.zero, CGSize(width: 320, height: 240), .thumbnailCrop)
    ])
    func normalImagesUseOriginalAspectRatio(original: CGSize, expected: CGSize, mode: DetailImageDisplayMode) {
        let presentation = DetailImageLayout.presentation(for: original, maxWidth: 320, kind: .normal)
        #expect(abs(presentation.size.width - expected.width) < 0.001)
        #expect(abs(presentation.size.height - expected.height) < 0.001)
        #expect(presentation.mode == mode)
    }

    @Test func wideColumnCapsNormalImageHeightAt420Points() {
        let presentation = DetailImageLayout.presentation(for: CGSize(width: 1000, height: 1000), maxWidth: 600, kind: .normal)
        #expect(presentation.size == CGSize(width: 420, height: 420))
    }

    @Test func placeholderRoundsHeightDown() {
        #expect(DetailImageLayout.normalPlaceholderSize(maxWidth: 375) == CGSize(width: 375, height: 281))
        #expect(DetailImageLayout.normalPlaceholderSize(maxWidth: 0) == .zero)
    }

    @Test func tallReportImageKeepsFullWidthInsteadOfHeightConstrainedThumbnail() {
        let presentation = DetailImageLayout.presentation(
            for: CGSize(width: 800, height: 2000),
            maxWidth: 320,
            kind: .report
        )

        #expect(presentation.size == CGSize(width: 320, height: 800))
        #expect(presentation.mode == .aspectFit)
        #expect(presentation.targetPointSide == 800)
    }

    @Test func reportThumbnailResolutionDoesNotChangeDisplaySize() {
        let original = DetailImageLayout.presentation(for: CGSize(width: 1312, height: 1782), maxWidth: 368, kind: .report)
        let thumbnail = DetailImageLayout.presentation(for: CGSize(width: 164, height: 222.75), maxWidth: 368, kind: .report)
        #expect(thumbnail == original)
        #expect(thumbnail.size.width == 368)
    }

    @Test func checkPlaceReportURLIsRecognized() throws {
        let reportURL = try #require(URL(string: "https://report.check.place/ip/NPR7IUKQC.svg"))
        let hardwareURL = try #require(URL(string: "https://report.check.place/hardware/abc_123.svg"))
        let otherURL = try #require(URL(string: "https://report.check.place/other/NPR7IUKQC.svg"))
        let unsupportedSchemeURL = try #require(URL(string: "ftp://report.check.place/ip/NPR7IUKQC.svg"))

        #expect(DetailImageURLRules.isCheckPlaceReportSVG(reportURL))
        #expect(DetailImageURLRules.isCheckPlaceReportSVG(hardwareURL))
        #expect(DetailImageURLRules.isCheckPlaceReportSVG(otherURL) == false)
        #expect(DetailImageURLRules.isCheckPlaceReportSVG(unsupportedSchemeURL) == false)
    }

    @Test func likelyImageURLRecognizesImageEndpointWithoutFileExtension() throws {
        let url = try #require(URL(string: "https://neonfx.jsnav.de/openapi/image?compact=1"))

        #expect(DetailImageURLRules.isLikelyImageURL(url))
        #expect(DetailImageURLRules.imageURLs(in: "汇率图：\(url.absoluteString)。") == [url])
    }

    @Test func checkPlaceSVGClassificationStillDependsOnContent() throws {
        let reportURL = try #require(URL(string: "https://report.check.place/ip/NPR7IUKQC.svg"))

        #expect(DetailImageKind.resolved(isSticker: false, imageURL: reportURL) == .normal)
    }

    @Test func tcpQualitySectionPNGsAndSVGsUseFullReportLayout() throws {
        for section in ["ipv4", "large4", "ipv6", "intl", "speedtest"] {
            let url = try #require(URL(string: "https://tcpquality.ibsgss.uk/r/3iPKrBIrCR.png?section=\(section)"))
            #expect(DetailImageKind.resolved(isSticker: false, imageURL: url) == .report)
            #expect(DetailImageKind.resolved(isSticker: true, imageURL: url) == .sticker)
        }
        for section in ["ipv4", "large4", "ipv6", "udp", "edu", "intl"] {
            let url = try #require(URL(string: "https://tcpquality.org/r/d3c7d25000cc40b4d3a220a7f9ba32ab/svg/\(section).svg"))
            #expect(DetailImageKind.resolved(isSticker: false, imageURL: url) == .report)
            #expect(DetailImageKind.resolved(isSticker: true, imageURL: url) == .sticker)
        }
        for value in [
            "https://example.com/r/3iPKrBIrCR.png?section=ipv4",
            "https://tcpquality.ibsgss.uk.example.com/r/3iPKrBIrCR.png?section=ipv4",
            "https://tcpquality.ibsgss.uk/logo.png?section=ipv4",
            "https://tcpquality.ibsgss.uk/r/3iPKrBIrCR.png?section=avatar",
            "https://tcpquality.ibsgss.uk/r/3iPKrBIrCR.png?section=ipv4&section=ipv6",
            "https://tcpquality.org/logo.svg",
            "https://tcpquality.org/r/abc/svg/ipv4.svg"
        ] {
            #expect(DetailImageKind.resolved(isSticker: false, imageURL: URL(string: value)) == .normal)
        }
    }

    @Test func stickerURLRulesUsePathNotQueryText() throws {
        let stickerURL = try #require(URL(string: "https://www.nodeseek.com/static/image/sticker/xhj/003.png"))
        let normalURL = try #require(URL(string: "https://www.nodeseek.com/avatar/user.png?label=sticker"))

        #expect(StickerImageRules.isStickerURL(stickerURL))
        #expect(StickerImageRules.isStickerURL(normalURL) == false)
    }

    #if !SWIFT_PACKAGE
    @Test func stickerClassStillClassifiesAttachment() {
        #expect(DetailAttachmentAttributes.hasClass("sticker", in: ["class": "foo sticker bar"]))
    }
    #endif

    @Test func reportLikeSVGContentIsRecognizedWithoutPathRule() {
        let svg = """
        <svg width="82ch" height="42em" xmlns="http://www.w3.org/2000/svg">
            <style>* { font-size: 14px; }</style>
            <text><tspan>Route 1</tspan><tspan>Route 2</tspan></text>
            <text><tspan>Route 3</tspan><tspan>Route 4</tspan></text>
            <text><tspan>Route 5</tspan><tspan>Route 6</tspan></text>
            <text><tspan>Route 7</tspan><tspan>Route 8</tspan></text>
        </svg>
        """

        #expect(DetailSVGContentRules.isReportLikeSVG(Data(svg.utf8), mimeType: "image/svg+xml"))
    }

    @Test func tcpQualityReportVectorSVGIsRecognizedAsReport() {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" class="report-vector tq-vector" width="824" height="970" viewBox="0 0 824 970">
            <text x="18" y="40">IPv4 回程</text>
            <text x="28" y="149">河北</text>
            <text x="186" y="149">163</text>
            <text x="260" y="149">141 ms</text>
            <text x="316" y="149">66%</text>
            <text x="426" y="149">4837</text>
            <text x="500" y="149">140 ms</text>
            <text x="556" y="149">22%</text>
        </svg>
        """

        #expect(DetailSVGContentRules.isReportLikeSVG(Data(svg.utf8), mimeType: "image/svg+xml"))
    }

    @Test func ordinarySVGContentIsNotRecognizedAsReport() {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 48 48">
            <circle cx="24" cy="24" r="20" fill="red" />
            <text x="24" y="28">NS</text>
        </svg>
        """

        #expect(DetailSVGContentRules.isReportLikeSVG(Data(svg.utf8), mimeType: "image/svg+xml") == false)
    }

    @Test func veryWideScreenshotUsesContainedPresentation() {
        let presentation = DetailImageLayout.presentation(
            for: CGSize(width: 2000, height: 800),
            maxWidth: 320,
            kind: .normal
        )

        #expect(presentation.size == CGSize(width: 320, height: 128))
        #expect(presentation.mode == .aspectFit)
        #expect(presentation.targetPointSide == 320)
    }

    @Test func fixedNormalImageAllowsInlineAnimation() {
        #expect(DetailImageLayout.allowsInlineAnimation(
            for: CGSize(width: 1200, height: 800),
            maxWidth: 320,
            kind: .normal
        ))
    }

    @Test func containedImageDoesNotAllowInlineAnimation() {
        #expect(DetailImageLayout.allowsInlineAnimation(
            for: CGSize(width: 800, height: 2000),
            maxWidth: 320,
            kind: .normal
        ) == false)
    }

    @Test func stickerAllowsInlineAnimation() {
        #expect(DetailImageLayout.allowsInlineAnimation(
            for: CGSize(width: 65, height: 65),
            maxWidth: 320,
            kind: .sticker
        ))
    }

    @Test func stickerAllowsInlineAnimationBeforeOriginalSizeIsKnown() {
        #expect(DetailImageLayout.allowsInlineAnimation(
            for: .zero,
            maxWidth: 320,
            kind: .sticker
        ))
    }

    @Test func stickerPresentationFixesHeightAndPreservesOriginalAspectRatio() {
        let presentation = DetailImageLayout.presentation(
            for: CGSize(width: 800, height: 1600),
            maxWidth: 320,
            kind: .sticker
        )

        #expect(presentation.size == CGSize(width: 32.5, height: 65))
        #expect(presentation.mode == .aspectFit)
    }

    @Test func wideStickerPresentationKeepsFlexibleWidth() {
        let presentation = DetailImageLayout.presentation(
            for: CGSize(width: 260, height: 65),
            maxWidth: 320,
            kind: .sticker
        )

        #expect(presentation.size == CGSize(width: 260, height: 65))
        #expect(presentation.mode == .aspectFit)
    }
}
