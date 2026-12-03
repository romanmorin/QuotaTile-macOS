import AppKit
import Combine
import SwiftUI
import TouchBarBridge

@MainActor protocol TouchBarPresenting {
    var apiReady: Bool { get }
    func present(_ bar: NSTouchBar) -> Bool
    func dismiss(_ bar: NSTouchBar) -> Bool
}
@MainActor struct SystemTouchBarPresenter: TouchBarPresenting {
    var apiReady: Bool { CUTouchBarCheckAPI() == .ready }
    func present(_ bar: NSTouchBar) -> Bool { CUTouchBarPresent(bar) == .ready }
    func dismiss(_ bar: NSTouchBar) -> Bool { CUTouchBarDismiss(bar) == .ready }
}

@MainActor final class UsageTouchBarController: NSObject, ObservableObject, NSTouchBarDelegate {
    static let hostIdentifier = "com.openai.codex"
    let bar = NSTouchBar()
    @Published private(set) var session = TouchBarSession()
    @Published private(set) var presentationFailed = false
    private let store: UsageStore
    private let presenter: any TouchBarPresenting
    private let observeWorkspace: Bool
    private var ownsAttempt = false
    private var stopping = false
    private var sawVisible = false
    private var subscription: AnyCancellable?
    private var observers = [NSObjectProtocol]()
    private var visibility: NSKeyValueObservation?
    private var refreshButton: NSButton?
    var apiReady: Bool { presenter.apiReady }

    init(store: UsageStore, presenter: any TouchBarPresenting = SystemTouchBarPresenter(), observeWorkspace: Bool = true) {
        self.store = store
        self.presenter = presenter
        self.observeWorkspace = observeWorkspace
        super.init()
        bar.delegate = self
        bar.defaultItemIdentifiers = [.init("usage"), .init("refresh")]
        subscription = store.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.updateSettingsAndControls() }
        }
        updateSettingsAndControls()
        if observeWorkspace {
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                         NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    let name = notification.name
                    let pid = app?.processIdentifier
                    let identifier = app?.bundleIdentifier
                    // This observer is delivered on OperationQueue.main. Process each
                    // event before a later activation can replace its identity.
                    MainActor.assumeIsolated {
                        self?.handleWorkspaceEvent(name, pid: pid, identifier: identifier)
                    }
                })
            }
            visibility = bar.observe(\.isVisible, options: [.new]) { [weak self] _, change in
                let visible = change.newValue ?? false
                Task { @MainActor in self?.visibilityChanged(visible) }
            }
            readForeground()
        }
    }

    func updateSettingsAndControls() {
        guard !stopping else { return }
        let wasEnabled = session.enabled
        let wasAutomatic = session.automatic
        let action = session.configure(enabled: store.touchBarEnabled && apiReady, automatic: store.automaticTouchBar)
        perform(action)
        if action != .dismiss && ((wasEnabled && !session.enabled) || (wasAutomatic && !session.automatic)) {
            dismissOwnedBar()
        }
        refreshButton?.isEnabled = !store.refreshing
        refreshButton?.title = store.refreshing ? "…" : ""
        refreshButton?.toolTip = store.text("Refresh")
        refreshButton?.setAccessibilityLabel(store.text(store.refreshing ? "Refreshing usage" : "Refresh"))
    }

    func handleWorkspaceEvent(_ name: Notification.Name, pid: Int32?, identifier: String?) {
        guard !stopping else { return }
        if name == NSWorkspace.sessionDidResignActiveNotification { activate(.inactive) }
        else if name == NSWorkspace.didTerminateApplicationNotification, let pid {
            let action = session.terminated(pid)
            perform(action)
            if action != .dismiss && identifier == Self.hostIdentifier { dismissOwnedBar() }
        } else if name == NSWorkspace.didActivateApplicationNotification {
            if identifier == Self.hostIdentifier, let pid { activate(.host(pid)) }
            else if pid == ProcessInfo.processInfo.processIdentifier { activate(.utility) }
            else { activate(.other) }
        } else { readForeground() }
    }
    private func readForeground() {
        guard let app = NSWorkspace.shared.frontmostApplication else { activate(.inactive); return }
        if app.bundleIdentifier == Self.hostIdentifier { activate(.host(app.processIdentifier)) }
        else if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { activate(.utility) }
        else { activate(.other) }
    }
    func activate(_ foreground: TouchBarSession.Foreground) {
        guard !stopping else { return }
        let action = session.activate(foreground)
        perform(action)
        if action == .none, foreground == .utility || foreground == .other || foreground == .inactive {
            dismissOwnedBar()
        }
    }
    func visibilityChanged(_ visible: Bool) {
        guard !stopping else { return }
        if visible { sawVisible = true }
        else if sawVisible {
            session.presentationEnded()
            sawVisible = false
        }
        // Visibility is advisory. Never retry or fetch based on it.
    }
    @objc func refreshUsage() { guard !stopping else { return }; store.refresh() }
    private func perform(_ action: TouchBarSession.Action) {
        switch action {
        case .none: break
        case .dismiss:
            dismissOwnedBar()
        case .present:
            guard dismissOwnedBar() else { session.presentationEnded(); return }
            // Recheck at the invocation boundary, not only in a queued event.
            if observeWorkspace && NSWorkspace.shared.frontmostApplication?.bundleIdentifier != Self.hostIdentifier {
                session.presentationEnded()
                return
            }
            let ok = presenter.present(bar)
            ownsAttempt = ok
            presentationFailed = !ok
            if !ok { session.presentationEnded() }
        }
    }
    @discardableResult private func dismissOwnedBar() -> Bool {
        guard ownsAttempt else { return true }
        guard presenter.dismiss(bar) else {
            presentationFailed = true
            return false // Retain ownership for later lifecycle cleanup or quit.
        }
        presentationFailed = false
        ownsAttempt = false
        sawVisible = false
        return true
    }
    func shutdown() {
        guard !stopping else { return }
        stopping = true
        _ = session.activate(.inactive)
        dismissOwnedBar()
        subscription?.cancel()
        visibility?.invalidate()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
    }
    var statusText: String {
        if !apiReady { return store.text("Touch Bar presentation is unavailable on this macOS version.") }
        if presentationFailed { return store.text("Touch Bar presentation failed. Menu-bar usage remains available.") }
        if !session.automatic { return store.text("Automatic Touch Bar display is off. Turn it on to show usage while ChatGPT is foreground.") }
        return store.text("Requires a physical Touch Bar. If it does not appear, menu-bar usage remains available.")
    }
    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: identifier)
        switch identifier.rawValue {
        case "usage": item.view = TouchBarUsageHost(store: store)
        case "refresh":
            let button = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil) ?? NSImage(), target: self, action: #selector(refreshUsage))
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            refreshButton = button
            item.view = button
            item.visibilityPriority = .high
        default: return nil
        }
        updateSettingsAndControls()
        return item
    }
}
