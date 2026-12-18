//
//  SVGRenderBudget.swift
//  nodeseek
//

import Foundation

/// 交给 SwiftDraw 之前检查图片规模，超出的按加载失败处理。
/// SwiftDraw 递归建树：在 512KB 栈的后台线程上，嵌套约 150 层 `<svg>` 就会栈溢出闪退；
/// 元素数和单条路径长度决定绘制耗时，超大图会在后台占满 CPU 十几秒。
/// 真实素材最深 14 层、最多约 2800 个元素、最长路径 69KB，上限都留了足够余量。
nonisolated enum SVGRenderBudget {
    static let maxDepth = 64
    static let maxElements = 20_000
    static let maxPathDataLength = 512 * 1024

    static func allows(_ data: Data) -> Bool {
        let counter = Counter()
        let parser = XMLParser(data: data)
        parser.delegate = counter
        parser.shouldResolveExternalEntities = false
        parser.parse()
        // 解析失败交给 SwiftDraw 自己判断，这里只拦确定超出预算的图。
        return !counter.exceeded
    }

    private final class Counter: NSObject, XMLParserDelegate {
        private(set) var exceeded = false
        private var depth = 0
        private var elements = 0

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            depth += 1
            elements += 1
            let pathLength = max(attributes["d"]?.utf8.count ?? 0, attributes["points"]?.utf8.count ?? 0)
            if depth > SVGRenderBudget.maxDepth
                || elements > SVGRenderBudget.maxElements
                || pathLength > SVGRenderBudget.maxPathDataLength {
                exceeded = true
                parser.abortParsing()
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            depth -= 1
        }
    }
}
