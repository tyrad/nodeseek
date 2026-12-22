import XCTest
@testable import nodeseek

final class FeatureLocalizationTests: XCTestCase {
    func testSearchAndWidgetResourcesArePackagedInAllLanguages() throws {
        let widgetURL = try XCTUnwrap(Bundle.main.builtInPlugInsURL?.appendingPathComponent("ProbeWidget.appex"))
        let widget = try XCTUnwrap(Bundle(url: widgetURL))
        for (bundle, table) in [(Bundle.main, "Mail"), (Bundle.main, "Search"), (Bundle.main, "Settings"), (Bundle.main, "ProbeWidget"), (widget, "ProbeWidget"), (widget, "Localizable")] {
            var referenceKeys: Set<String>?
            for language in ["zh-Hans", "zh-Hant", "en"] {
                let path = try XCTUnwrap(bundle.path(forResource: table, ofType: "strings", inDirectory: nil, forLocalization: language))
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                let entries = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
                XCTAssertFalse(entries.isEmpty)
                XCTAssertTrue(entries.values.allSatisfy { !$0.isEmpty })
                var keys = Set(entries.keys)
                // 同一个键在中文里可用普通字符串，在英文里可能需要复数规则。
                let pluralURL = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("stringsdict")
                if FileManager.default.fileExists(atPath: pluralURL.path) {
                    let data = try Data(contentsOf: pluralURL)
                    let plurals = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: Any]])
                    for (key, rule) in plurals {
                        let format = try XCTUnwrap(rule["NSStringLocalizedFormatKey"] as? String)
                        XCTAssertFalse(format.isEmpty, key)
                        keys.insert(key)
                    }
                }
                if let referenceKeys { XCTAssertEqual(keys, referenceKeys) }
                referenceKeys = keys
            }
        }
    }

    func testBothProbeOverviewsHaveDistinctGalleryTitles() throws {
        let widgetURL = try XCTUnwrap(Bundle.main.builtInPlugInsURL?.appendingPathComponent("ProbeWidget.appex"))
        let widget = try XCTUnwrap(Bundle(url: widgetURL))
        for (language, original, resources) in [
            ("zh-Hans", "服务器总览", "资源总览"),
            ("zh-Hant", "伺服器總覽", "資源總覽"),
            ("en", "Server overview", "Resource overview")
        ] {
            let path = try XCTUnwrap(widget.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(bundle.localizedString(forKey: "服务器总览", value: "missing", table: nil), original)
            XCTAssertEqual(bundle.localizedString(forKey: "资源总览", value: "missing", table: nil), resources)
        }
    }

    func testMailTranslationsAndPlaceholders() throws {
        for (language, inbox, expanded) in [
            ("zh-Hans", "收件箱", "展开 3 个"),
            ("zh-Hant", "收件箱", "展開 3 個"),
            ("en", "Inbox", "Show 3 more")
        ] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(SeekMailL10n.text("收件箱", bundle: bundle), inbox)
            let format = SeekMailL10n.text("展开 %@ 个", bundle: bundle)
            XCTAssertEqual(String(format: format, "3"), expanded)
            let pathToTable = try XCTUnwrap(bundle.path(forResource: "Mail", ofType: "strings"))
            let data = try Data(contentsOf: URL(fileURLWithPath: pathToTable))
            let entries = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            for (key, value) in entries {
                XCTAssertEqual(key.components(separatedBy: "%@").count,
                               value.components(separatedBy: "%@").count, key)
            }
        }
    }

    func testTranslatedSearchAndWidgetFormatStrings() throws {
        for (language, search, expiry) in [("zh-Hans", "搜索", "3 天后到期"), ("zh-Hant", "搜尋", "3 天後到期"), ("en", "Search", "Expires in 3 d")] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(bundle.localizedString(forKey: "搜索", value: nil, table: "Search"), search)
            let format = bundle.localizedString(forKey: "%ld 天后到期", value: nil, table: "ProbeWidget")
            XCTAssertEqual(String(format: format, 3), expiry)
            let traffic = bundle.localizedString(forKey: "流量 %@%%", value: nil, table: "ProbeWidget")
            XCTAssertTrue(String(format: traffic, "95").hasSuffix("95%"))
        }
    }
}
