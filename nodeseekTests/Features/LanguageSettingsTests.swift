import Testing
import UIKit
@testable import nodeseek

@MainActor
struct LanguageSettingsTests {
    @Test func savingWritesChosenLanguageFirstAndSystemRemovesIt() throws {
        let (defaults, domain) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: domain) }
        let systemLanguages = defaults.stringArray(forKey: "AppleLanguages") ?? []
        #expect(AppLanguage.saved(in: defaults, domain: domain) == .system)

        for language in AppLanguage.allCases where language != .system {
            language.save(in: defaults)
            #expect(AppLanguage.saved(in: defaults, domain: domain) == language)
            #expect(AppLanguage.effective(in: defaults) == language)
            let stored = try #require(defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String])
            #expect(stored == [language.rawValue] + systemLanguages.filter { $0 != language.rawValue })
        }

        AppLanguage.system.save(in: defaults)
        #expect(defaults.persistentDomain(forName: domain)?["AppleLanguages"] == nil)
        #expect(AppLanguage.saved(in: defaults, domain: domain) == .system)
        #expect(AppLanguage.effective(in: defaults) == AppLanguage.matching(systemLanguages))
    }

    @Test func recognizesRegionalCodesWrittenBySystemSettings() throws {
        let (defaults, domain) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: domain) }
        for (code, expected) in [
            ("zh-Hans-CN", AppLanguage.simplifiedChinese), ("zh-Hant-TW", .traditionalChinese),
            ("zh-Hant-HK", .traditionalChinese), ("en-US", .english)
        ] {
            defaults.set([code, "ja-JP"], forKey: "AppleLanguages")
            #expect(AppLanguage.saved(in: defaults, domain: domain) == expected)
        }
        // 首选语言不支持时，和系统一样继续往后匹配；都不支持时用英文
        defaults.set(["ja-JP", "zh-Hans-CN"], forKey: "AppleLanguages")
        #expect(AppLanguage.saved(in: defaults, domain: domain) == .simplifiedChinese)
        #expect(AppLanguage.matching(["ja-JP"]) == .english)
        #expect(AppLanguage.matching([]) == .english)
    }

    @Test func pageMarksSelectionAndHintsInTargetLanguage() throws {
        let (defaults, domain) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: domain) }
        let controller = LanguageSettingsViewController(defaults: defaults, domain: domain, runningLanguage: .simplifiedChinese)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let table = try #require(controller.tableView)
        func titles() -> [String?] {
            (0..<4).map { row in
                let cell = controller.tableView(table, cellForRowAt: IndexPath(row: row, section: 0))
                return cell.accessoryType == .checkmark ? cell.accessibilityIdentifier : nil
            }
        }
        #expect(titles() == ["settings-language-system", nil, nil, nil])

        // 选中正在使用的语言，不需要重新打开
        controller.tableView(table, didSelectRowAt: IndexPath(row: 1, section: 0))
        #expect(titles() == [nil, "settings-language-zh-Hans", nil, nil])
        #expect(controller.presentedViewController == nil)

        controller.tableView(table, didSelectRowAt: IndexPath(row: 3, section: 0))
        #expect(titles() == [nil, nil, nil, "settings-language-en"])
        let alert = try #require(controller.presentedViewController as? UIAlertController)
        #expect(alert.title == "Reopen the App to Apply")
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let domain = "language-settings-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: domain)), domain)
    }
}
