//
//  SVGImageRendererPerformanceTests.swift
//  nodeseekTests
//

import UIKit
import XCTest
@testable import nodeseek

final class SVGImageRendererPerformanceTests: XCTestCase {
    func testSVGImageRendererParseAndRasterizePerformance() throws {
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
            autoreleasepool {
                for _ in 0..<30 {
                    guard SVGImageRenderer.image(from: SVGRendererFixtures.avatarLike, size: CGSize(width: 56, height: 56)) != nil else {
                        XCTFail("SVG 解析失败")
                        return
                    }
                }
            }
        }
    }
}
