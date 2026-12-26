import AppKit
import CoreFoundation

import Combine

enum MenuSymbol: String, CaseIterable, Identifiable {
    case diamond
    case gauge = "gauge.medium"
    case chart = "chart.bar"
    case hourglass
    case cycle = "circle.dotted"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .diamond: "Diamond"
        case .gauge: "Gauge"
        case .chart: "Bars"
        case .hourglass: "Hourglass"
        case .cycle: "Cycle"
        }
    }
}

struct MenuColor: Codable, Equatable {
    let red: Double
    let green: Double
    let blue: Double
    var valid: Bool { [red, green, blue].allSatisfy { $0.isFinite && (0...1).contains($0) } }
    var native: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    init(red: Double, green: Double, blue: Double) { self.red = red; self.green = green; self.blue = blue }
    init?(_ color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        self.init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
        guard valid else { return nil }
    }
}

@MainActor final class MenuAppearance: ObservableObject {
    static let keys = ["menuIconSize", "menuIconColor", "menuTextSize", "menuTextColor", "menuSymbol"]
    private let defaults: UserDefaults
    @Published private(set) var iconSize: CGFloat
    @Published private(set) var textSize: CGFloat
    @Published private(set) var iconColor: MenuColor?
    @Published private(set) var textColor: MenuColor?
    @Published private(set) var symbol: MenuSymbol
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        iconSize = Self.size(defaults.object(forKey: Self.keys[0]), range: 12...18, fallback: 12)
        textSize = Self.size(defaults.object(forKey: Self.keys[2]), range: 11...16, fallback: 12)
        iconColor = Self.color(defaults.data(forKey: Self.keys[1]))
        textColor = Self.color(defaults.data(forKey: Self.keys[3]))
        symbol = defaults.string(forKey: Self.keys[4]).flatMap(MenuSymbol.init(rawValue:)) ?? .diamond
    }
    private static func size(_ object: Any?, range: ClosedRange<Double>, fallback: Double) -> Double {
        guard let number = object as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, number.doubleValue.rounded()))
    }
    private static func color(_ data: Data?) -> MenuColor? {
        guard let data, let color = try? JSONDecoder().decode(MenuColor.self, from: data), color.valid else { return nil }
        return color
    }
    func setIconSize(_ value: Double) { iconSize = Self.size(value, range: 12...18, fallback: 12); defaults.set(iconSize, forKey: Self.keys[0]) }
    func setTextSize(_ value: Double) { textSize = Self.size(value, range: 11...16, fallback: 12); defaults.set(textSize, forKey: Self.keys[2]) }
    func setIconColor(_ value: MenuColor?) { iconColor = value?.valid == true ? value : nil; saveColor(iconColor, key: Self.keys[1]) }
    func setTextColor(_ value: MenuColor?) { textColor = value?.valid == true ? value : nil; saveColor(textColor, key: Self.keys[3]) }
    func setSymbol(_ value: MenuSymbol) { symbol = value; defaults.set(value.rawValue, forKey: Self.keys[4]) }
    private func saveColor(_ value: MenuColor?, key: String) {
        if let value, let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }
    func reset() {
        iconSize = 12; textSize = 12; iconColor = nil; textColor = nil; symbol = .diamond
        for key in Self.keys { defaults.removeObject(forKey: key) }
    }
}

@MainActor enum MenuRenderer {
    static func update(_ item: NSStatusItem, title: String, showIcon: Bool, appearance: MenuAppearance,
                       systemOverride: Bool, highlighted: Bool = false, symbolDescription: String? = nil) {
        guard let button = item.button else { return }
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: appearance.textSize, weight: .regular),
            .foregroundColor: highlighted ? NSColor.selectedMenuItemTextColor : textColor(appearance, systemOverride: systemOverride)
        ])
        button.image = showIcon ? icon(appearance, systemOverride: systemOverride, description: symbolDescription) : nil
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.cell?.lineBreakMode = .byClipping
        item.length = width(for: button)
    }
    static func requiresSystemColors(store: UsageStore, highlighted: Bool, increasedContrast: Bool) -> Bool {
        guard let usage = store.visibleSnapshot?.usage, store.localizer.mainWarning(usage) == nil else { return true }
        let hasMeasurement = usage.main?.windows.prefix(2).contains { $0.remaining != nil } ?? false
        return highlighted || increasedContrast || !hasMeasurement
    }
    static func width(for button: NSButton) -> CGFloat {
        guard let cell = button.cell else { return min(160, max(NSStatusBar.system.thickness, ceil(button.intrinsicContentSize.width))) }
        // Keep the native image/title gap, but allocate only their complete rectangles.
        // The cell centres them without its optional outer margins at this width.
        let natural = NSRect(x: 0, y: 0, width: cell.cellSize.width, height: button.bounds.height)
        var content = cell.titleRect(forBounds: natural)
        if button.image != nil { content = content.union(cell.imageRect(forBounds: natural)) }
        return min(160, max(NSStatusBar.system.thickness, ceil(content.width)))
    }
    static func textColor(_ appearance: MenuAppearance, systemOverride: Bool) -> NSColor {
        systemOverride ? .labelColor : appearance.textColor?.native ?? .labelColor
    }
    static func icon(_ appearance: MenuAppearance, systemOverride: Bool, description: String? = nil) -> NSImage? {
        let description = description ?? appearance.symbol.title
        guard let base = NSImage(systemSymbolName: appearance.symbol.rawValue, accessibilityDescription: description)
            ?? NSImage(systemSymbolName: "diamond", accessibilityDescription: description),
            let symbol = base
            .withSymbolConfiguration(.init(pointSize: appearance.iconSize, weight: .regular)) else { return nil }
        let size = symbol.size
        guard !systemOverride, let color = appearance.iconColor else {
            symbol.isTemplate = true; return symbol
        }
        let image = NSImage(size: size, flipped: false) { rect in
            symbol.draw(in: rect)
            color.native.setFill(); rect.fill(using: .sourceIn)
            return true
        }
        image.accessibilityDescription = description
        image.isTemplate = false
        return image
    }
}
