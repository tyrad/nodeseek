//
//  SVGTerminalReportFormatTests.swift
//  nodeseekTests
//

import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct SVGTerminalReportFormatTests {
    @Test func recognizesReportOnlyWhenRootPreservesSpaces() {
        let report = #"<svg xmlns="http://www.w3.org/2000/svg" xml:space="preserve"><text x="0ch" y="1em"><tspan>A</tspan></text></svg>"#
        let childOnly = #"<svg xmlns="http://www.w3.org/2000/svg"><text xml:space="preserve"><tspan>A</tspan></text></svg>"#
        let noSpans = #"<svg xmlns="http://www.w3.org/2000/svg" xml:space="preserve"><text>A</text></svg>"#

        #expect(SVGTerminalReportFormat.matches(report))
        #expect(!SVGTerminalReportFormat.matches(childOnly))
        #expect(!SVGTerminalReportFormat.matches(noSpans))
    }

    /// 中文按两列计算，后一段从实际列号开始，避免同一行越往右偏差越大。
    @Test func alignsEachSpanToItsTerminalColumn() {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" xml:space="preserve"><text x="0ch" y="1em"><tspan class="a">中文</tspan><tspan>AB</tspan></text></svg>"#

        let aligned = SVGTerminalReportFormat.aligningRows(in: svg)

        #expect(aligned.contains(#"<tspan x="0ch" class="a">中文</tspan>"#))
        #expect(aligned.contains(#"<tspan x="4ch">AB</tspan>"#))
    }

    @Test func leavesOrdinarySVGUntouched() {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg"><text x="0ch" y="1em"><tspan>A</tspan></text></svg>"#

        #expect(SVGTerminalReportFormat.aligningRows(in: svg) == svg)
    }
}
