//
//  SVGRenderBudgetTests.swift
//  nodeseekTests
//

import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct SVGRenderBudgetTests {
    private static let root = #"<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100">"#

    private static func nested(_ tag: String, depth: Int) -> Data {
        let body = String(repeating: "<\(tag)>", count: depth)
            + #"<rect width="5" height="5"/>"#
            + String(repeating: "</\(tag)>", count: depth)
        return Data((root + body + "</svg>").utf8)
    }

    @Test func allowsOrdinaryNesting() {
        #expect(SVGRenderBudget.allows(Self.nested("g", depth: 60)))
    }

    @Test func rejectsDeepNestingThatOverflowsRendererStack() {
        #expect(!SVGRenderBudget.allows(Self.nested("svg", depth: 150)))
        #expect(!SVGRenderBudget.allows(Self.nested("tspan", depth: 200)))
        #expect(!SVGRenderBudget.allows(Self.nested("g", depth: 20_000)))
    }

    @Test func rejectsTooManyElements() {
        let rects = String(repeating: #"<rect width="1" height="1"/>"#, count: 20_001)
        #expect(!SVGRenderBudget.allows(Data((Self.root + rects + "</svg>").utf8)))

        let fewer = String(repeating: #"<rect width="1" height="1"/>"#, count: 3_000)
        #expect(SVGRenderBudget.allows(Data((Self.root + fewer + "</svg>").utf8)))
    }

    @Test func rejectsOverlongPathData() {
        let segments = String(repeating: "L1 2 ", count: 110_000)
        let path = #"<path d="M0 0 "# + segments + #""/>"#
        #expect(!SVGRenderBudget.allows(Data((Self.root + path + "</svg>").utf8)))

        let points = #"<polyline points=""# + String(repeating: "1,2 ", count: 140_000) + #""/>"#
        #expect(!SVGRenderBudget.allows(Data((Self.root + points + "</svg>").utf8)))
    }

    /// 解析失败交给渲染器自己判断，预算只拦确定会出问题的图。
    @Test func leavesMalformedMarkupToRenderer() {
        #expect(SVGRenderBudget.allows(Data(#"<svg><rect></svg>"#.utf8)))
    }
}
