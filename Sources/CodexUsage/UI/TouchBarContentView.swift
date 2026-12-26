import SwiftUI
import Combine
import TouchBarUI

struct TouchBarContentView: NSViewRepresentable {
    @ObservedObject var store: UsageStore
    func makeNSView(context: Context) -> TouchBarUsageHost { TouchBarUsageHost(store: store) }
    func updateNSView(_ view: TouchBarUsageHost, context: Context) { view.updateContent() }
}

@MainActor final class TouchBarUsageHost: UsageStripView {
    private let store: UsageStore
    private var subscription: AnyCancellable?
    init(store: UsageStore) {
        self.store = store
        super.init(frame: .zero)
        updateContent()
        subscription = store.objectWillChange.sink { [weak self] in
            Task { @MainActor in self?.updateContent() }
        }
    }
    required init?(coder: NSCoder) { nil }
    override func accessibilityLabel() -> String? {
        if let usage = store.visibleSnapshot?.usage, store.localizer.mainWarning(usage) != nil {
            return "QuotaTile. \(store.statusDescription)"
        }
        let windows = store.visibleSnapshot?.usage.main?.windows ?? []
        return (["QuotaTile", store.statusDescription] + windows.map { store.localizer.remaining($0) }).joined(separator: ". ")
    }
    override func accessibilityChildren() -> [Any]? {
        updateContent()
        layoutSubtreeIfNeeded()
        return subviews.filter { !$0.isHidden }
    }
    func updateContent() {
        if let usage = store.visibleSnapshot?.usage, let warning = store.localizer.mainWarning(usage) {
            update([], unavailable: "⚠︎ " + warning.detail, compactUnavailable: warning.title)
            return
        }
        let windows = store.visibleSnapshot?.usage.main?.windows ?? []
        pageLabel = store.text("Next usage window")
        update(windows.map { window in
            StripWindow(duration: store.localizer.compactWindowLabel(window),
                remaining: window.remaining.map { store.localizer.format("%@ left", store.localizer.percent($0)) } ?? store.text("Unavailable"),
                reset: window.resetDate.map { store.localizer.compactReset($0) } ?? store.text("Reset unavailable"),
                value: window.remaining,
                accessibility: "QuotaTile. \(store.statusDescription). \(store.localizer.windowLabel(window)). \(store.localizer.remaining(window))\(UsageSeverity(remaining: window.remaining).accessibilitySuffix(store: store)). \(window.resetDate.map { store.localizer.format("Reset: %@", store.localizer.date($0)) } ?? store.text("Reset unavailable"))")
        }, unavailable: "QuotaTile — \(store.usageStateLabel)")
    }
}

struct TouchBarStatusView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var controller: UsageTouchBarController
    var body: some View { Text(controller.statusText).font(.caption).foregroundStyle(.secondary) }
}
