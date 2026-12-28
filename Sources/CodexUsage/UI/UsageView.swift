import SwiftUI
import CodexCore
import TouchBarUI

@MainActor final class UsagePresentationState: ObservableObject {
    @Published var details = false
}

struct UsageAccessibility: Sendable {
    var reduceTransparency = false
    var increaseContrast = false
    var reduceMotion = false
}
private struct UsageAccessibilityKey: EnvironmentKey {
    static let defaultValue: UsageAccessibility? = nil
}
extension EnvironmentValues {
    var usageAccessibility: UsageAccessibility? {
        get { self[UsageAccessibilityKey.self] }
        set { self[UsageAccessibilityKey.self] = newValue }
    }
}

struct NativeUsageButtonStyle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usageAccessibility) private var injected
    func body(content: Content) -> some View {
        Group {
            if #available(macOS 26, *), !(injected?.reduceTransparency ?? reduceTransparency), !(injected?.increaseContrast ?? (contrast == .increased)) {
                content.buttonStyle(.glass)
            } else { content.buttonStyle(.bordered) }
        }
        .controlSize(.regular)
        .buttonBorderShape(.roundedRectangle)
        .transaction { $0.disablesAnimations = injected?.reduceMotion ?? reduceMotion }
    }
}

@MainActor extension UsageSeverity {
    func accessibilitySuffix(store: UsageStore) -> String {
        switch self {
        case .low: ", \(store.text("Low remaining"))"
        case .critical: ", \(store.text("Critical remaining"))"
        case .normal, .unavailable: ""
        }
    }
}

struct UsageProgressRail: View {
    let remaining: Double
    let accessibilityText: String
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.usageAccessibility) private var injected
    private var severity: UsageSeverity { UsageSeverity(remaining: remaining) }
    private var trackOpacity: Double {
        if injected?.increaseContrast ?? (contrast == .increased) { return 0.32 }
        return (injected?.reduceTransparency ?? reduceTransparency) ? 0.25 : 0.20
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(trackOpacity))
                // A short marker keeps an actually reported zero visibly critical.
                Capsule().fill(Color(nsColor: severity.color))
                    .frame(width: remaining == 0 ? 3 : geometry.size.width * remaining / 100)
            }
        }
        .frame(height: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }
}

struct UsageDataView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var presentation: UsagePresentationState

    static func creditRowText(_ credits: Credits, localizer: Localizer, restricted: Bool = false) -> (label: String, detail: String?) {
        let label = localizer.text("Credits")
        if credits.unlimited == true { return (label, localizer.text("Unlimited")) }
        if let balance = credits.balance, let remaining = localizer.creditsRemaining(balance) {
            return (remaining, nil)
        }
        if restricted { return (label, localizer.text("Balance unknown")) }
        return (label, credits.balance ?? localizer.text("Available"))
    }

    private func warning(_ message: String) -> some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
        }
        .font(.callout.weight(.medium))
        .accessibilityLabel(message)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("QuotaTile").font(.headline)
                    if let snapshot = store.visibleSnapshot {
                        Text(store.planTitle ?? snapshot.plan).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                Spacer(minLength: 8)
                if store.refreshing { ProgressView().controlSize(.small).accessibilityLabel(store.text("Refreshing usage")) }
            }
            if let snapshot = store.visibleSnapshot {
                let included = store.localizer.includedWarning(snapshot.usage)
                if store.refreshing {
                    Label(store.text("Refreshing — previous verified data"), systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
                }
                if let included { warning(included) }
                ForEach(snapshot.usage.buckets, id: \.id) { bucket in
                    let spending = store.localizer.spendingWarning(bucket.value)
                    let restricted = included != nil || spending != nil
                    VStack(alignment: .leading, spacing: 10) {
                        if snapshot.usage.buckets.count > 1 {
                            Text(bucket.value.limitName ?? bucket.id).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
                        }
                        if let spending { warning(spending) }
                        if bucket.value.windows.isEmpty { Text(store.text("No rate-limit windows reported. Usage is unavailable.")).font(.callout).foregroundStyle(.secondary) }
                        ForEach(Array(bucket.value.windows.enumerated()), id: \.offset) { _, window in
                            let measurement = store.localizer.remaining(window, restricted: restricted)
                            VStack(alignment: .leading, spacing: 4) {
                                ViewThatFits(in: .horizontal) {
                                    HStack {
                                        Text(store.localizer.windowLabel(window))
                                        Spacer(minLength: 8)
                                        Text(measurement).monospacedDigit().fixedSize()
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(store.localizer.windowLabel(window))
                                        Text(measurement).monospacedDigit()
                                    }
                                }.font(.subheadline)
                                if let remaining = window.remaining {
                                    let severity = UsageSeverity(remaining: remaining)
                                    let reading = "\(store.localizer.windowLabel(window)), \(measurement)\(severity.accessibilitySuffix(store: store))"
                                    UsageProgressRail(remaining: remaining,
                                        accessibilityText: [included, spending, reading].compactMap { $0 }.joined(separator: ". "))
                                }
                                Text(window.resetDate.map { store.localizer.format("Reset: %@", store.localizer.compactReset($0)) } ?? store.text("Reset unavailable"))
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if let credits = bucket.value.credits, credits.visible {
                            let row = Self.creditRowText(credits, localizer: store.localizer, restricted: restricted)
                            HStack {
                                Label {
                                    Text(row.label).fixedSize(horizontal: false, vertical: true)
                                } icon: {
                                    Image(systemName: "creditcard")
                                }
                                if let detail = row.detail {
                                    Spacer()
                                    Text(detail)
                                }
                            }.font(.caption)
                        }
                        if let reached = bucket.value.rateLimitReachedType {
                            Text(store.localizer.limitStatus(reached)).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if snapshot.usage.buckets.isEmpty { Text(store.text("No rate-limit windows reported. Usage is unavailable.")).font(.callout).foregroundStyle(.secondary) }
                if let resets = store.localizer.availableResets(snapshot.usage.rateLimitResetCredits) {
                    Label(resets, systemImage: "clock.arrow.circlepath")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            if store.lastUsageAt != nil || store.lastVerifiedAt != nil {
                DisclosureGroup(isExpanded: $presentation.details) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let date = store.lastUsageAt { Text(store.localizer.format("Last usage measurement: %@", store.localizer.date(date, seconds: true))) }
                        if let date = store.lastVerifiedAt { Text(store.localizer.format("Last account check: %@", store.localizer.date(date, seconds: true))) }
                        Text(store.statusDescription)
                    }.font(.caption).fixedSize(horizontal: false, vertical: true)
                } label: {
                    Text(store.localizer.format("Usage %@ · Verified %@", store.lastUsageAt.map { store.localizer.time($0) } ?? "—", store.lastVerifiedAt.map { store.localizer.time($0) } ?? "—"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = store.error { Text(error).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            if store.visibleSnapshot == nil && store.error == nil { Text(store.text(store.refreshing ? "Reading usage from local Codex…" : "Usage unavailable. Refresh to check.")).font(.callout).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UsageFooterView: View {
    @ObservedObject var store: UsageStore
    var settings: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 6) {
                Button(store.text("Refresh")) { store.refresh() }
                    .disabled(store.refreshing).keyboardShortcut("r", modifiers: .command).fixedSize()
                Button(store.text("Official Usage")) {
                    if let url = AppInfo.officialUsageURL { NSWorkspace.shared.open(url) }
                }
                .fixedSize().help(store.text("Open the official Codex usage page"))
                .accessibilityLabel(store.text("Open the official Codex usage page"))
                // The stack already supplies 6 pt on each side of the spacer.
                Spacer(minLength: 0)
                iconButton("Settings", symbol: "gearshape", action: settings).keyboardShortcut(",", modifiers: .command)
                iconButton("Quit", symbol: "power") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            }
            .modifier(NativeUsageButtonStyle())
        }.font(.caption).labelStyle(.titleAndIcon)
    }
    private func iconButton(_ key: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(minWidth: 16, minHeight: 16) }
            .fixedSize()
            .help(store.text(key)).accessibilityLabel(store.text(key))
    }
}

struct UsageView: View {
    @ObservedObject var store: UsageStore
    var settings: () -> Void
    @ObservedObject var presentation = UsagePresentationState()
    var width: CGFloat = 360
    var scrollingHeight: CGFloat? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let scrollingHeight {
                ScrollView { UsageDataView(store: store, presentation: presentation).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: scrollingHeight)
            } else { UsageDataView(store: store, presentation: presentation) }
            UsageFooterView(store: store, settings: settings)
        }.padding(14).frame(width: width).environment(\.locale, store.localizer.locale)
    }
}
