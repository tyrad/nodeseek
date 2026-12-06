import Foundation
import Testing
import UIKit
@testable import nodeseek

@MainActor
struct AppAppearanceTests {
    @Test func preferenceDefaultsToSystemAndSurvivesRelaunch() throws {
        let suite = "AppAppearanceTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(AppAppearance.saved(in: defaults).interfaceStyle == .unspecified)
        for (mode, style): (AppAppearance, UIUserInterfaceStyle) in [
            (.dark, .dark), (.light, .light), (.system, .unspecified)
        ] {
            mode.save(in: defaults)
            let reloaded = try #require(UserDefaults(suiteName: suite))
            #expect(AppAppearance.saved(in: reloaded) == mode)
            #expect(mode.interfaceStyle == style)
        }
    }
}
