import AppKit
import Foundation
import CodexCore
import IconSwitching

enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case en = "en-US"
    case de, ru, uk, es, it, fr, tr
    case ptBR = "pt-BR"
    case zhHans = "zh-Hans"
    case ja, ko
    case zhHant = "zh-Hant"
    case id, vi
    var title: String {
        switch self {
        case .system: "System"
        case .en: "English (US)"
        case .de: "Deutsch"
        case .ru: "Русский"
        case .uk: "Українська"
        case .es: "Español"
        case .it: "Italiano"
        case .fr: "Français"
        case .tr: "Türkçe"
        case .ptBR: "Português"
        case .zhHans: "简体中文"
        case .ja: "日本語"
        case .ko: "한국어"
        case .zhHant: "繁體中文"
        case .id: "Bahasa Indonesia"
        case .vi: "Tiếng Việt"
        }
    }
    // A fixed locale keeps native-name ordering stable when the selected language changes.
    static let settingsOrder: [AppLanguage] = [.system] + allCases.filter { $0 != .system }.sorted {
        $0.title.compare($1.title, options: .caseInsensitive, locale: Locale(identifier: "en_US")) == .orderedAscending
    }
    static var resourceIDs: [String] { allCases.filter { $0 != .system }.map(\.rawValue) }
    static func saved(_ value: String?) -> AppLanguage {
        if value == "en" { return .en }
        return value.flatMap(Self.init(rawValue:)) ?? .system
    }
    func resolved(preferred: [String] = Locale.preferredLanguages) -> String {
        if self != .system { return rawValue }
        return preferred.lazy.compactMap { identifier -> String? in
            // Components preserve an explicitly supplied script, without likely-subtag inference.
            let components = Locale.Language.Components(identifier: identifier.replacingOccurrences(of: "_", with: "-"))
            return switch components.languageCode?.identifier.lowercased() {
            case "en": Self.en.rawValue
            case "de": Self.de.rawValue
            case "ru": Self.ru.rawValue
            case "uk": Self.uk.rawValue
            case "es": Self.es.rawValue
            case "it": Self.it.rawValue
            case "fr": Self.fr.rawValue
            case "tr": Self.tr.rawValue
            case "pt": Self.ptBR.rawValue
            case "ja": Self.ja.rawValue
            case "ko": Self.ko.rawValue
            case "id": Self.id.rawValue
            case "vi": Self.vi.rawValue
            case "zh": Self.chineseResource(components)
            default: nil
            }
        }.first ?? Self.en.rawValue
    }
    private static func chineseResource(_ components: Locale.Language.Components) -> String? {
        if let script = components.script {
            return switch script.identifier.lowercased() {
            case "hans": Self.zhHans.rawValue
            case "hant": Self.zhHant.rawValue
            default: nil
            }
        }
        return switch components.region?.identifier.uppercased() {
        case nil, "CN", "SG": Self.zhHans.rawValue
        case "TW", "HK", "MO": Self.zhHant.rawValue
        default: nil
        }
    }
}

struct Localizer {
    let language: AppLanguage
    private let preferredLanguages: [String]
    private let formattingLocale: Locale
    let timeZone: TimeZone
    init(language: AppLanguage, preferredLanguages: [String] = Locale.preferredLanguages,
         formattingLocale: Locale = .current, timeZone: TimeZone = .current) {
        self.language = language
        self.preferredLanguages = preferredLanguages
        self.formattingLocale = formattingLocale
        self.timeZone = timeZone
    }
    var resolvedLanguageID: String { language.resolved(preferred: preferredLanguages) }
    var locale: Locale {
        let selected = Locale(identifier: resolvedLanguageID)
        guard language == .system else { return selected }
        // Resource identity and regional formatting are separate. Reuse compatible
        // system formatting, or construct valid language/script/region components.
        if formattingLocale.language.languageCode == selected.language.languageCode,
           formattingLocale.language.script == selected.language.script { return formattingLocale }
        let components = Locale.Components(languageCode: selected.language.languageCode,
                                           script: selected.language.script,
                                           languageRegion: formattingLocale.region ?? selected.region)
        return Locale(components: components)
    }
    static let translations: [String: [String: String]] = {
        guard let url = Bundle.module.url(forResource: "Translations", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: [String: String]].self, from: data) else { return [:] }
        return table
    }()
    func text(_ key: String) -> String {
        Self.translations[resolvedLanguageID]?[key] ?? Self.translations[AppLanguage.en.rawValue]?[key] ?? key
    }
    func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: locale, arguments: arguments)
    }
    func percent(_ value: Double) -> String { UsageFormatting.percent(value, locale: locale) }
    func planTitle(_ raw: String?) -> String {
        switch raw {
        case "free": "Free"
        case "go": "Go"
        case "plus": "Plus"
        case "pro", "prolite": "Pro"
        case "promax": "Pro (Max)"
        case "team": "Team"
        case "business": "Business"
        case "enterprise": "Enterprise"
        case "edu": "Edu"
        case nil, "", "unknown": text("Unknown plan")
        default: raw ?? text("Unknown plan")
        }
    }
    func windowLabel(_ window: RateWindow) -> String {
        guard let minutes = window.windowDurationMins, minutes > 0 else { return text("Rate limit") }
        if minutes == 10080 { return text("Weekly limit") }
        return minutes % 60 == 0 ? format("%ld-hour limit", minutes / 60) : format("%ld-minute limit", minutes)
    }
    func remaining(_ window: RateWindow, restricted: Bool = false) -> String {
        window.remaining.map { format(restricted ? "%@ unused" : "%@ remaining", percent($0)) } ?? text("Unavailable")
    }
    func availableResets(_ summary: ResetCredits?) -> String? {
        guard let count = summary?.availableCount else { return nil }
        return format("Available usage limit resets: %@", count.formatted(.number.locale(locale)))
    }
    func includedWarning(_ usage: UsageResponse) -> String? {
        usage.ordinaryUsageAllowed == false ? text("Included usage blocked") : nil
    }
    func spendingWarning(_ bucket: RateBucket?) -> String? {
        bucket?.spendControlReached == true ? text("Spending limit reached") : nil
    }
    func mainWarning(_ usage: UsageResponse) -> (title: String, detail: String)? {
        switch (includedWarning(usage), spendingWarning(usage.main)) {
        case let (included?, spending?): ("⚠︎ " + text("Plan + cap"), "\(included). \(spending)")
        case let (included?, nil): ("⚠︎ " + text("Plan limited"), included)
        case let (nil, spending?): ("⚠︎ " + text("Spend cap"), spending)
        case (nil, nil): nil
        }
    }
    func limitStatus(_ reason: String) -> String {
        let label = switch reason {
        case "rate_limit_reached": text("Rate limit reached")
        case "workspace_owner_credits_depleted", "workspace_member_credits_depleted": text("Workspace credits depleted")
        case "workspace_owner_usage_limit_reached", "workspace_member_usage_limit_reached": text("Workspace usage limit reached")
        default: text("Unrecognized status")
        }
        return format("Reported limit status: %@", label)
    }
    func creditsRemaining(_ balance: String) -> String? {
        let sign = balance.first
        let unsigned = sign == "+" || sign == "-" ? balance.dropFirst() : balance[...]
        let parts = unsigned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let fraction: Substring = parts.count == 2 ? parts[1] : ""
        let isDigit: (UInt8) -> Bool = { (0x30...0x39).contains($0) }
        guard let whole = parts.first, !whole.isEmpty, whole.utf8.allSatisfy(isDigit),
              parts.count == 1 || (!fraction.isEmpty && fraction.utf8.allSatisfy(isDigit)) else { return nil }
        let significantFraction = fraction.lastIndex(where: { $0 != "0" }).map { fraction[...$0] } ?? ""

        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        let digits = (0...9).map { formatter.string(from: NSNumber(value: $0)) ?? String($0) }
        func localizedDigits(_ input: Substring) -> String {
            input.utf8.reduce(into: "") { $0 += digits[Int($1 - 0x30)] }
        }

        var amount: String
        let primary = formatter.groupingSize
        let separator = formatter.groupingSeparator ?? ""
        // A bounded example of the same width picks up locale-specific minimum grouping.
        // The balance itself stays a string, including digits past any numeric type's precision.
        if primary > 0, whole.utf8.count > primary, !separator.isEmpty,
           let probe = Int64(String(repeating: "9", count: min(whole.utf8.count, 18))),
           formatter.string(from: NSNumber(value: probe))?.contains(separator) == true {
            var groups: [String] = []
            var end = whole.endIndex
            var width = primary
            while end > whole.startIndex {
                let start = whole.index(end, offsetBy: -width, limitedBy: whole.startIndex) ?? whole.startIndex
                groups.append(localizedDigits(whole[start..<end]))
                end = start
                width = formatter.secondaryGroupingSize > 0 ? formatter.secondaryGroupingSize : primary
            }
            amount = groups.reversed().joined(separator: separator)
        } else {
            amount = localizedDigits(whole)
        }
        if !significantFraction.isEmpty {
            amount += (formatter.decimalSeparator ?? ".") + localizedDigits(significantFraction)
        }
        if sign == "-" {
            amount = (formatter.negativePrefix ?? "-") + amount + (formatter.negativeSuffix ?? "")
        } else if sign == "+" {
            amount = (formatter.plusSign ?? "+") + amount
        }
        let singular = significantFraction.isEmpty && whole.drop(while: { $0 == "0" }) == "1"
        return format(singular ? "%@ credit remaining" : "%@ credits remaining", amount)
    }
    func compactWindowLabel(_ window: RateWindow) -> String {
        guard let minutes = window.windowDurationMins, minutes > 0 else { return text("Rate limit") }
        if minutes % 1440 == 0 { return format("%ldd", minutes / 1440) }
        if minutes % 60 == 0 { return format("%ldh", minutes / 60) }
        return format("%ldm", minutes)
    }
    var hourCycle: Locale.HourCycle { formattingLocale.hourCycle }

    private func localDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        let displayLocale = locale
        if displayLocale.hourCycle == hourCycle {
            formatter.locale = displayLocale
        } else {
            // Keep the selected language and region while honoring the Mac's clock preference.
            var components = Locale.Components(locale: displayLocale)
            components.hourCycle = hourCycle
            formatter.locale = Locale(components: components)
        }
        formatter.timeZone = timeZone
        return formatter
    }

    func date(_ date: Date, seconds: Bool = false) -> String {
        let formatter = localDateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = seconds ? .medium : .short
        return formatter.string(from: date)
    }
    func compactReset(_ date: Date, now: Date = .now) -> String {
        let formatter = localDateFormatter()
        var calendar = formatter.calendar ?? Calendar.current
        calendar.timeZone = timeZone
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "dMMMjm" : "dMMMyyjm")
        return formatter.string(from: date)
    }
    func time(_ date: Date) -> String {
        let formatter = localDateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
    func clientError(_ error: ClientError) -> String {
        if case .server(let code) = error {
            return format("Codex reported an error (%ld). Check sign-in and network status in Codex.", code)
        }
        return text(error.localizedDescription)
    }
}

enum AppInfo {
    static func applicationIconResource(bundle: Bundle = .main) -> String? {
        guard let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              ApplicationIconChoice.allCases.contains(where: { $0.resource == name }) else { return nil }
        return name
    }
    static func validApplicationIcon(bundle: Bundle = .main) -> Bool {
        guard let name = applicationIconResource(bundle: bundle),
              let url = bundle.url(forResource: name, withExtension: "icns"),
              let icon = NSImage(contentsOf: url) else { return false }
        return icon.isValid
    }
    static var display: String {
        runtimeDisplay(bundle: .main)
    }
    static func runtimeDisplay(bundle: Bundle) -> String {
        let recognized = ["local.personal.CodexUsage", "io.github.romanmorin.quotatile"]
        return recognized.contains(bundle.bundleIdentifier ?? "") ? display(bundle: bundle) : "QuotaTile dev (local)"
    }
    static func display(bundle: Bundle) -> String {
        "QuotaTile \(versionAndBuild(bundle: bundle))"
    }
    static func versionAndBuild(bundle: Bundle = .main) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "local"
        return "\(version) (\(build))"
    }
    static let officialUsageURL = URL(string: "https://chatgpt.com/codex/settings/usage")
    static let privacyURL = URL(string: "https://github.com/romanmorin/QuotaTile-macOS/blob/main/PRIVACY.md")
    static let securityURL = URL(string: "https://github.com/romanmorin/QuotaTile-macOS/blob/main/SECURITY.md")
}
