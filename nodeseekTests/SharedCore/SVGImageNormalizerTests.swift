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
    /// SwiftDraw 不认 ch，只换算属性和样式里的 ch；em 交给 SwiftDraw 按元素实际字号算。
    /// 正文、id 和内嵌图片数据（base64 里可能恰好有 `+9eM+`、`3ch`）保持原样。
    @Test func convertsChOnlyInAttributeAndStyleLengths() {
        let svg = #"<svg width="10ch" height="2em"><style>text{letter-spacing:1ch}</style><g id="label-2ch" font-size="20"><rect width="2em" height="1ch"/><text x="1ch">间距 2em，宽 80ch</text></g><image href="data:image/png;base64,iVBO+9eM+3ch/QQ==" width="2ch"/></svg>"#
        #expect(SVGImageNormalizer.normalizedText(from: svg) == #"<svg width="84px" height="2em"><style>text{letter-spacing:8.4px}</style><g id="label-2ch" font-size="20"><rect width="2em" height="8.4px"/><text x="8.4px">间距 2em，宽 80ch</text></g><image href="data:image/png;base64,iVBO+9eM+3ch/QQ==" width="16.8px"/></svg>"#)
    }

    /// 只换算尺寸属性和 CSS 声明值里的 ch：渐变引用、选择器、描述文字、注释、脚本和 CDATA 里的「2ch」都不是长度。
    @Test func leavesChOutsideLengthValuesAlone() {
        let svg = #"<svg width="10ch"><style>.flag-2ch{letter-spacing:1ch;fill:url(#g-1ch)} a:not(.x-2ch){font-family:"Mono 3ch"}</style><!-- <rect width="80ch"/> --><script>var t = '<rect width="80ch"/>'</script><rect fill="url(#grad-2ch)" aria-label="宽 80ch" style="stroke-width:1ch;fill:url(#s-2ch)" height="1ch"/><text><![CDATA[<tspan x="3ch">]]></text></svg>"#
        #expect(SVGImageNormalizer.normalizedText(from: svg) == #"<svg width="84px"><style>.flag-2ch{letter-spacing:8.4px;fill:url(#g-1ch)} a:not(.x-2ch){font-family:"Mono 3ch"}</style><!-- <rect width="80ch"/> --><script>var t = '<rect width="80ch"/>'</script><rect fill="url(#grad-2ch)" aria-label="宽 80ch" style="stroke-width:8.4px;fill:url(#s-2ch)" height="8.4px"/><text><![CDATA[<tspan x="3ch">]]></text></svg>"#)
    }

    /// 模板算式和带引号的长度只在属性和样式里修正，正文和脚本里的同样写法不动。
    @Test func leavesTemplateArithmeticAndQuotedLengthsOutsideMarkupAlone() {
        let svg = #"<svg><style>.bg{stroke-width:"0.5px"}</style><rect class="bg" width="{440 * 1}" style='stroke-width:"2px"'/><text>公式 {4 * 2}，键 a: "12px"</text><script>f({top:"33%"})</script></svg>"#
        #expect(SVGImageNormalizer.normalizedText(from: svg) == #"<svg><style>.bg{stroke-width:0.5px}</style><rect class="bg" width="440" style='stroke-width:2px'/><text>公式 {4 * 2}，键 a: "12px"</text><script>f({top:"33%"})</script></svg>"#)
    }

    /// tcpquality 报告内嵌 WOFF2 字体，SwiftDraw 每个文本都重新解码一次，整张图要几秒；改用系统字体。
    @Test func removesInlineFontFacesButKeepsOtherStyles() {
        let svg = #"<svg><style>@font-face{font-family:"Inline";src:url("data:font/woff2;base64,d09GMgABAAAA") format("woff2");font-weight:400 750}@font-face{font-family:"Remote";src:url("https://example.com/a.woff2")}text{font:14px "Inline",sans-serif;fill:#e6edf1}</style><text>A</text></svg>"#
        let result = SVGImageNormalizer.normalizedText(from: svg)
        #expect(!result.contains("data:font"))
        #expect(result.contains(#"@font-face{font-family:"Remote""#))
        #expect(result.contains(#"text{font:14px "Inline",sans-serif;fill:#e6edf1}"#))
    }

    /// Check.Place 硬件报告里混有退格符，XML 不允许这类控制字符，整张图会解析失败。
    @Test func removesControlCharactersThatBreakXMLParsing() throws {
        let svg = "<svg width=\"10\" height=\"10\"><text>a\u{08}b\tc\u{1F}</text>\n</svg>"
        let result = SVGImageNormalizer.normalizedText(from: svg)
        #expect(result == "<svg width=\"10\" height=\"10\"><text>ab\tc</text>\n</svg>")
        let parser = XMLParser(data: Data(result.utf8))
        #expect(parser.parse())
    }

    @Test func preservesTerminalColumnsWithoutMovingExplicitlyPositionedText() {
        let svg = """
        <svg width="74ch" height="47em" xml:space="preserve">
          <style>* { font-size: 14px; } <!-- ANSI colors --> .red {fill: red;}</style>
          <text x="0ch" y="1em"><tspan>中&#43;  </tspan><tspan class="red">A</tspan></text>
          <text x="0ch" y="2em"><tspan x="15px">B</tspan></text>
        </svg>
        """
        let result = SVGImageNormalizer.normalizedText(from: svg)
        #expect(!result.contains("ANSI colors"))
        #expect(result.contains(".red {fill: red;}"))
        #expect(result.contains(#"<tspan x="42px" class="red">A</tspan>"#))
        #expect(result.contains(#"<tspan x="15px">B</tspan>"#))
    }

    /// 渲染 SVG 时仅保留内嵌数据，避免额外的网络请求。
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

    /// SwiftDraw 能正确处理图案填充、rgba、作用域选择器、字体简写和 title，这些写法要原样交给它。
    @Test func leavesSyntaxSwiftDrawSupportsUntouched() {
        let longFamily = (0..<40).map { "\"Font\($0)\"" }.joined(separator: ",") + ",sans-serif"
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" id="root" class="v" width="200" height="100">
          <title>标题</title>
          <style>
          .v rect{fill:rgba(255,0,0,0.5)}
          text{font:italic bold 48px/1.2 "Helvetica Neue",sans-serif}
          .long{font-family:\(longFamily)}
          </style>
          <defs><pattern id="dots" width="20" height="20"><circle cx="10" cy="10" r="8" fill="red"/></pattern></defs>
          <rect width="200" height="100" fill="url(#dots)"/>
          <text class="long">A</text>
        </svg>
        """

        #expect(SVGImageNormalizer.normalizedText(from: svg) == svg)
    }

    @Test func evaluatesLeftoverTemplateArithmetic() {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg"><style>.a{width:{2 * 3}px}</style><rect width="{440 * 1}" height="{10 + 2.5}" style="stroke-width:{1 + 1}px"/></svg>"#

        let normalized = SVGImageNormalizer.normalizedText(from: svg)

        #expect(normalized.contains(#"width="440""#))
        #expect(normalized.contains(#"height="12.5""#))
        #expect(normalized.contains(#".a{width:6px}"#))
        #expect(normalized.contains(#"style="stroke-width:2px""#))
    }
}
