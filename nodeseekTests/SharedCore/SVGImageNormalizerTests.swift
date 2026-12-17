//
//  SVGImageNormalizerTests.swift
//  nodeseekTests
//

import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct SVGImageNormalizerTests {
    /// SVGKit 绘制 `<image>` 外链时会同步下载；绘制在主线程进行，下载会卡住界面（GitHub #47）。
    @Test func stripsImagesThatWouldBeDownloadedButKeepsInlineData() {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100" height="100">
          <image href="https://example.com/a.png" width="10" height="10"/>
          <image x="1" xlink:href = ' HTTP://example.com/b.png ' width="10" height="10"></image>
          <IMAGE href="//example.com/c.png" width="10" height="10"/>
          <image href="file:///etc/d.png" width="10" height="10"/>
          <image href="data:image/png;base64,AAAA" width="10" height="10"/>
          <rect width="100" height="100" fill="#000"/>
        </svg>
        """

        let normalized = SVGImageNormalizer.normalizedText(from: svg)

        #expect(!normalized.contains("example.com"))
        #expect(!normalized.contains("file:"))
        #expect(!normalized.contains("</image>"))
        #expect(normalized.contains("data:image/png;base64,AAAA"))
        #expect(normalized.contains("<rect"))
    }

    @Test func stripsNonVisualTitleAndDescMetadata() {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="320" height="80">
          <title>IPv4 回程</title>
          <desc>描述信息</desc>
          <text x="186" y="40" text-anchor="end"><title>he-ct-v4.ibsgss.uk 219.148.62.1</title>163</text>
          <text x="260" y="40"><title/>141 ms</text>
        </svg>
        """

        let normalized = SVGImageNormalizer.normalizedText(from: svg)

        #expect(!normalized.contains("<title"))
        #expect(!normalized.contains("<desc"))
        #expect(!normalized.contains("he-ct-v4.ibsgss.uk"))
        #expect(normalized.contains(">163</text>"))
        #expect(normalized.contains(">141 ms</text>"))
    }

    @Test func normalizesScopedRootSelectorsFontShorthandAndStripsFontFace() {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" id="report-root" class="report-vector tq-vector" width="824" height="970">
        <style>
        @font-face{font-family:"TcpQuality Inter";src:url("data:font/woff2;base64,AAAA;BBBB:CCCC") format("woff2")}
        .tq-vector text{font:14px "TcpQuality Inter",sans-serif;fill:#e6edf1}
        .tq-vector .heading{font-size:24px;font-weight:720}
        .tq-vector .credit,.tq-vector .muted{fill:#a7bbca}
        svg.report-vector > .stripe{fill:#192734 !important}
        #report-root .good{fill:#8ce0ac}
        .tq-vector{background:#131e2a}
        .nested-group .label{fill:#ffffff}
        </style>
        <rect class="stripe" width="100" height="20"/>
        <text class="good" x="10" y="20">0%</text>
        </svg>
        """

        let normalized = SVGImageNormalizer.normalizedText(from: svg)

        #expect(!normalized.contains("@font-face"))
        #expect(normalized.contains("text{font-size:14px;font-family:\"TcpQuality Inter\",sans-serif;fill:#e6edf1}"))
        #expect(normalized.contains(".heading{font-size:24px;font-weight:720}"))
        #expect(normalized.contains(".credit,.muted{fill:#a7bbca}"))
        #expect(normalized.contains(".stripe{fill:#192734}"))
        #expect(normalized.contains(".good{fill:#8ce0ac}"))
        // 指向根 `<svg>` 自身以及非根嵌套选择器不应被错误剥离。
        #expect(normalized.contains(".tq-vector{background:#131e2a}"))
        #expect(normalized.contains(".nested-group .label{fill:#ffffff}"))
    }

    @Test func expandsFontShorthandWithStyleWeightLineHeightAndBoundedFamily() {
        let longFamily = (0 ..< 30).map { "\"VeryLongFontFamilyName\($0)\"" }.joined(separator: ",")
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" class="tq-vector" width="200" height="40">
        <style>
        .tq-vector text{font:italic 650 15px/1.4 \(longFamily);fill:#e6edf1}
        </style>
        <text x="10" y="20">Test</text>
        </svg>
        """

        let normalized = SVGImageNormalizer.normalizedText(from: svg)

        #expect(normalized.contains("font-style:italic"))
        #expect(normalized.contains("font-weight:650"))
        #expect(normalized.contains("font-size:15px"))
        #expect(normalized.contains("fill:#e6edf1"))
        // 确保 font-family 不会超出 SVGKit 256 字节缓冲上限。
        let styleBody = normalized.components(separatedBy: "<style>").last?.components(separatedBy: "</style>").first ?? ""
        for part in styleBody.split(separator: ";") where part.contains("font-family:") {
            let value = part.components(separatedBy: "font-family:").last ?? ""
            #expect(value.utf8.count <= 220)
        }
    }
}
