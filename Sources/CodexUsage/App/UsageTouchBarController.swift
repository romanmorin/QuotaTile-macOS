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
    private let workspace: NotificationCenter?
    private let frontmost: @MainActor () -> TouchBarSession.Foreground
    private var ownsAttempt = false
    private var stopping = false
    private var sawVisible = false
    private var subscriptions = Set<AnyCancellable>()
    private var observationGeneration: UInt64 = 0
    private var observers = [AnyCancellable]()
    private var visibility: NSKeyValueObservation?
    private var refreshButton: NSButton?
    var apiReady: Bool { presenter.apiReady }

    init(store: UsageStore, presenter: any TouchBarPresenting = SystemTouchBarPresenter(),
         workspace: NotificationCenter? = NSWorkspace.shared.notificationCenter,
         frontmost: @escaping @MainActor () -> TouchBarSession.Foreground = UsageTouchBarController.currentForeground) {
        self.store = store
        self.presenter = presenter
        self.workspace = workspace
        self.frontmost = frontmost
        super.init()
        bar.delegate = self
        bar.defaultItemIdentifiers = [.init("usage"), .init("refresh")]
        store.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.updateSettingsAndControls() }
        }.store(in: &subscriptions)
        store.touchBarSettingsChanged.sink { [weak self] in
            self?.updateSettingsAndControls()
        }.store(in: &subscriptions)
        updateSettingsAndControls()
    }

    private func startObserving() {
        guard let workspace else { return }
        let generation = observationGeneration
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                // Consume each event in order on the main queue. A removed observer
                // may still deliver after re-enabling, so gate before reading identity.
                guard MainActor.assumeIsolated({
                    guard let self else { return false }
                    return generation == self.observationGeneration && self.acceptsEvents()
                }) else { return }
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let pid = app?.processIdentifier
                let identifier = app?.bundleIdentifier
                MainActor.assumeIsolated {
                    self?.handleWorkspaceEvent(name, pid: pid, identifier: identifier)
                }
            }
            observers.append(AnyCancellable { workspace.removeObserver(token) })
        }
        visibility = bar.observe(\.isVisible, options: [.new]) { [weak self] _, change in
            let visible = change.newValue ?? false
            Task { @MainActor in
                guard let self, generation == self.observationGeneration else { return }
                self.visibilityChanged(visible)
            }
        }
        readForeground()
    }

    private func stopObserving() {
        observationGeneration &+= 1
        observers.removeAll()
        visibility?.invalidate()
        visibility = nil
        sawVisible = false
    }

    private func acceptsEvents() -> Bool {
        guard !stopping, session.enabled, session.automatic else { return false }
        guard store.touchBarEnabled, store.automaticTouchBar, apiReady else {
            updateSettingsAndControls()
            return false
        }
        return true
    }

    func updateSettingsAndControls() {
        guard !stopping else { return }
        let wasEnabled = session.enabled
        let wasAutomatic = session.automatic
        let action = session.configure(enabled: store.touchBarEnabled && apiReady, automatic: store.automaticTouchBar)
        let wasObserving = wasEnabled && wasAutomatic
        let eligible = session.enabled && session.automatic
        if wasObserving && !eligible { stopObserving() }
        perform(action)
        if action != .dismiss && ((wasEnabled && !session.enabled) || (wasAutomatic && !session.automatic)) {
            dismissOwnedBar()
        }
        if eligible && !wasObserving { startObserving() }
        refreshButton?.isEnabled = !store.refreshing
        refreshButton?.title = store.refreshing ? "…" : ""
        refreshButton?.toolTip = store.text("Refresh")
        refreshButton?.setAccessibilityLabel(store.text(store.refreshing ? "Refreshing usage" : "Refresh"))
    }

    func handleWorkspaceEvent(_ name: Notification.Name, pid: Int32?, identifier: String?) {
        guard acceptsEvents() else { return }
        if name == NSWorkspace.sessionDidResignActiveNotification { activate(.inactive) }
        else if name == NSWorkspace.didTerminateApplicationNotification, let pid {
            // A previous host may finish quitting after its replacement is active.
            if let current = session.consumedHost, current != pid { return }
            let action = session.terminated(pid)
            perform(action)
            if action != .dismiss && identifier == Self.hostIdentifier { dismissOwnedBar() }
        } else if name == NSWorkspace.didActivateApplicationNotification {
            if identifier == Self.hostIdentifier, let pid { activate(.host(pid)) }
            else if pid == ProcessInfo.processInfo.processIdentifier { activate(.utility) }
            else { activate(.other) }
        } else if name == NSWorkspace.sessionDidBecomeActiveNotification { readForeground() }
    }
    private static func currentForeground() -> TouchBarSession.Foreground {
        guard let app = NSWorkspace.shared.frontmostApplication else { return .inactive }
        if app.bundleIdentifier == hostIdentifier { return .host(app.processIdentifier) }
        return app.processIdentifier == ProcessInfo.processInfo.processIdentifier ? .utility : .other
    }
    private func readForeground() {
        guard workspace != nil, acceptsEvents() else { return }
        activate(frontmost())
    }
    func activate(_ foreground: TouchBarSession.Foreground) {
        guard acceptsEvents() else { return }
        let action = session.activate(foreground)
        perform(action)
        if action == .none, foreground == .utility || foreground == .other || foreground == .inactive {
            dismissOwnedBar()
        }
    }
    func visibilityChanged(_ visible: Bool) {
        guard acceptsEvents() else { return }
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
            guard acceptsEvents(), let pid = session.consumedHost,
                  workspace == nil || frontmost() == .host(pid) else {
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
        subscriptions.removeAll()
        stopObserving()
        _ = session.activate(.inactive)
        dismissOwnedBar()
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
