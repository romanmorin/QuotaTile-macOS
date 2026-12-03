import Foundation

enum TimeFormatting {
    static func relative(_ reset: Date, now: Date, localizer: Localizer = Localizer(language: .system)) -> String {
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 0 else { return localizer.text("Reset time passed; awaiting refreshed usage") }
        guard seconds < 315360000 else { return localizer.text("Resets at the date below") }
        let minutes = Int(ceil(seconds / 60))
        if minutes < 60 { return localizer.format("Resets in %ldm", minutes) }
        if minutes < 1440 { return localizer.format("Resets in %ldh %ldm", minutes / 60, minutes % 60) }
        return localizer.format("Resets in %ldd %ldh", minutes / 1440, (minutes % 1440) / 60)
    }
}
