import AppKit
import Combine
import SwiftUI

/// The popover and secondary window use the same measuring and overflow policy.
@MainActor final class UsagePresentationController: NSViewController {
    let store: UsageStore
    let presentation = UsagePresentationState()
    private let settings: () -> Void
    private var subscriptions = Set<AnyCancellable>()
    private var lastStructure = ""
    private var availableSize = NSSize(width: 1440, height: 900)
    private var host: NSHostingView<UsageView>!
    private(set) var dataHeight: CGFloat = 0
    private(set) var scrolling = false
    private(set) var resizeCount = 0
    var onSizeChange: ((NSSize) -> Void)?

    init(store: UsageStore, settings: @escaping () -> Void) {
        self.store = store; self.settings = settings
        super.init(nibName: nil, bundle: nil)
        host = NSHostingView(rootView: content(width: 360, scrollHeight: nil))
        // This controller owns sizing; suppress the host's competing intrinsic window constraints.
        host.sizingOptions = []
        view = host
        for publisher in [store.objectWillChange.eraseToAnyPublisher(), presentation.objectWillChange.eraseToAnyPublisher()] {
            publisher.sink { [weak self] in Task { @MainActor in self?.resizeIfNeeded() } }.store(in: &subscriptions)
        }
        resizeIfNeeded(force: true)
    }
    required init?(coder: NSCoder) { nil }
    func configure(available: NSSize) {
        guard available != availableSize else { return }
        availableSize = available; resizeIfNeeded(force: true)
    }
    private func content(width: CGFloat, scrollHeight: CGFloat?) -> UsageView {
        UsageView(store: store, settings: settings,
                  presentation: presentation, width: width, scrollingHeight: scrollHeight)
    }
    private var structure: String {
        var bucketKeys: [String] = []
        for bucket in store.visibleSnapshot?.usage.buckets ?? [] {
            var fields = [bucket.id, bucket.value.limitName ?? "", bucket.value.rateLimitReachedType.map(store.localizer.limitStatus) ?? ""]
            fields.append(String(bucket.value.spendControlReached == true))
            fields.append(String(bucket.value.credits?.visible ?? false))
            fields.append(bucket.value.credits?.balance ?? "")
            for window in bucket.value.windows {
                fields.append(String(window.windowDurationMins ?? 0))
                fields.append(String(window.remaining == nil))
                fields.append(String(window.resetDate == nil))
            }
            bucketKeys.append(fields.joined(separator: ";"))
        }
        let buckets = store.visibleSnapshot == nil ? "hidden" : bucketKeys.joined(separator: "|")
        let localizer = store.localizer
        return [store.language.rawValue, localizer.resolvedLanguageID, localizer.locale.identifier,
                String(describing: localizer.hourCycle), localizer.timeZone.identifier,
                store.planTitle ?? "", buckets, String(store.visibleSnapshot?.usage.ordinaryUsageAllowed == false), store.error ?? "",
                String(store.refreshing), String(presentation.details), String(store.lastUsageAt != nil), String(store.lastVerifiedAt != nil),
                store.visibleSnapshot?.usage.rateLimitResetCredits?.availableCount.map(String.init) ?? ""].joined(separator: "\n")
    }
    func resizeIfNeeded(force: Bool = false) {
        let key = structure
        guard force || key != lastStructure else { return }
        lastStructure = key
        let width = min(360, max(1, availableSize.width - 32))
        let maximum = min(620, max(1, availableSize.height - 32))
        let data = NSHostingView(rootView: UsageDataView(store: store, presentation: presentation)
            .frame(width: width - 28).fixedSize(horizontal: false, vertical: true))
        let footer = NSHostingView(rootView: UsageFooterView(store: store, settings: settings)
            .frame(width: width - 28).fixedSize(horizontal: false, vertical: true))
        dataHeight = ceil(data.fittingSize.height)
        let fixedHeight = ceil(footer.fittingSize.height) + 38
        scrolling = dataHeight + fixedHeight > maximum
        let scrollHeight = scrolling ? max(1, maximum - fixedHeight) : nil
        host.rootView = content(width: width, scrollHeight: scrollHeight)
        let size = NSSize(width: width, height: min(maximum, dataHeight + fixedHeight))
        host.frame.size = size
        preferredContentSize = size
        resizeCount += 1
        onSizeChange?(size)
    }
}
