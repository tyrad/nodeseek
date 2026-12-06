import UIKit

enum AppAppearance: String, CaseIterable {
    case system
    case light
    case dark

    private static let preferenceKey = "appearance.mode"

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.preferenceKey)
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    var title: String {
        switch self {
        case .system: NSLocalizedString("appearance.system", comment: "")
        case .light: NSLocalizedString("appearance.light", comment: "")
        case .dark: NSLocalizedString("appearance.dark", comment: "")
        }
    }
}
