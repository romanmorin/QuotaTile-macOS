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

private struct UsageProgressRail: View {
    let remaining: Double
    let accessibilityText: String
    private var severity: UsageSeverity { UsageSeverity(remaining: remaining) }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(nsColor: .separatorColor).opacity(0.5))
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

    static func creditRowText(_ credits: Credits, localizer: Localizer) -> (label: String, detail: String?) {
        let label = localizer.text("Credits")
        if credits.unlimited == true { return (label, localizer.text("Unlimited")) }
        guard let balance = credits.balance else { return (label, localizer.text("Available")) }
        if let remaining = localizer.creditsRemaining(balance) {
            return (remaining, nil)
        }
        return (label, balance)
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
                if store.refreshing {
                    Label(store.text("Refreshing — previous verified data"), systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(snapshot.usage.buckets, id: \.id) { bucket in
                    VStack(alignment: .leading, spacing: 10) {
                        if snapshot.usage.buckets.count > 1 {
                            Text(bucket.value.limitName ?? bucket.id).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
                        }
                        if bucket.value.windows.isEmpty { Text(store.text("No rate-limit windows reported. Usage is unavailable.")).font(.callout).foregroundStyle(.secondary) }
                        ForEach(Array(bucket.value.windows.enumerated()), id: \.offset) { _, window in
                            VStack(alignment: .leading, spacing: 4) {
                                ViewThatFits(in: .horizontal) {
                                    HStack {
                                        Text(store.localizer.windowLabel(window))
                                        Spacer(minLength: 8)
                                        Text(store.localizer.remaining(window)).monospacedDigit().fixedSize()
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(store.localizer.windowLabel(window))
                                        Text(store.localizer.remaining(window)).monospacedDigit()
                                    }
                                }.font(.subheadline)
                                if let remaining = window.remaining {
                                    let severity = UsageSeverity(remaining: remaining)
                                    UsageProgressRail(remaining: remaining,
                                        accessibilityText: "\(store.localizer.windowLabel(window)), \(store.localizer.remaining(window))\(severity.accessibilitySuffix(store: store))")
                                }
                                Text(window.resetDate.map { store.localizer.format("Reset: %@", store.localizer.compactReset($0)) } ?? store.text("Reset unavailable"))
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if let credits = bucket.value.credits, credits.visible {
                            let row = Self.creditRowText(credits, localizer: store.localizer)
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
                            Text(store.localizer.format("Reported limit status: %@", reached)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if snapshot.usage.buckets.isEmpty { Text(store.text("No rate-limit windows reported. Usage is unavailable.")).font(.callout).foregroundStyle(.secondary) }
                if let count = snapshot.usage.rateLimitResetCredits?.availableCount {
                    Label(store.localizer.format("Available reset credits: %@", count.formatted(.number.locale(store.localizer.locale))), systemImage: "clock.arrow.circlepath").font(.caption)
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
                Spacer(minLength: 6)
                iconButton("Settings", symbol: "gearshape", action: settings).keyboardShortcut(",", modifiers: .command)
                iconButton("Quit", symbol: "power") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            }
            .modifier(NativeUsageButtonStyle())
            Text(AppInfo.display).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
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
