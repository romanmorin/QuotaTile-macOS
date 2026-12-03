import AppKit
import Combine

enum AppAppearance: String, CaseIterable {
    case system, light, dark
    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var native: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Presentation only: independent of usage, menu colors and signed icon selection.
@MainActor final class AppAppearancePreferences: ObservableObject {
    static let key = "appAppearance"
    private let defaults: UserDefaults
    @Published private(set) var choice: AppAppearance
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choice = defaults.string(forKey: Self.key).flatMap(AppAppearance.init(rawValue:)) ?? .system
    }
    func select(_ value: AppAppearance) {
        choice = value
        defaults.set(value.rawValue, forKey: Self.key)
    }
    func apply(to window: NSWindow) { window.appearance = choice.native }
    func apply(to popover: NSPopover) { popover.appearance = choice.native }
    func applyToSharedColorPanel() {
        // Prepare a hidden panel for later ColorPicker use only for a forced choice.
        // System clears an existing override without creating an unused panel.
        guard choice != .system || NSColorPanel.sharedColorPanelExists else { return }
        apply(to: NSColorPanel.shared)
    }
}
