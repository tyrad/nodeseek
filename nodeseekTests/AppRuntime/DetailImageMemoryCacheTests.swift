import Foundation
@testable import nodeseek
import Testing
import UIKit

@MainActor
struct DetailImageMemoryCacheTests {
    @Test func costCountsDecodedPixelBytes() {
        let result = DetailInlineImageResult(image: Self.image(width: 100, height: 50), resolvedKind: nil)
        #expect(DetailImageMemoryCache<URL>.cost(of: result) == 100 * 50 * 4)
    }

    @Test func storedImageIsReturnedAndCanBeRemoved() throws {
        let cache = DetailImageMemoryCache<URL>(totalCostLimit: 10 * 1024 * 1024)
        let url = try #require(URL(string: "https://images.example.com/a.jpg"))
        cache[url] = DetailInlineImageResult(image: Self.image(width: 20, height: 20), resolvedKind: nil,
                                             originalSize: CGSize(width: 2000, height: 2000))

        #expect(cache[url]?.originalSize == CGSize(width: 2000, height: 2000))
        cache[url] = nil
        #expect(cache[url] == nil)

        cache[url] = DetailInlineImageResult(image: Self.image(width: 20, height: 20), resolvedKind: nil)
        cache.removeAll()
        #expect(cache[url] == nil)
    }

    @Test func imagesBeyondTheCostLimitAreEvicted() throws {
        let oneImage = 100 * 100 * 4
        let cache = DetailImageMemoryCache<Int>(totalCostLimit: oneImage * 3)
        for key in 0 ..< 10 {
            cache[key] = DetailInlineImageResult(image: Self.image(width: 100, height: 100), resolvedKind: nil)
        }

        // NSCache 不保证淘汰的时机和顺序，只验证超限后确实会淘汰。
        let kept = (0 ..< 10).filter { cache[$0] != nil }
        #expect(kept.count < 10)
    }

    @Test func imageSessionDoesNotKeepASecondCopyInURLCache() {
        let configuration = ImageRequestFactory.makeSessionConfiguration()
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage === HTTPCookieStorage.shared)
    }

    private static func image(width: CGFloat, height: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.systemGray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
}
