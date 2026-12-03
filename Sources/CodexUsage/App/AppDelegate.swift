import AppKit
import SwiftUI
import Combine
import IconSwitching

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private let appearance = MenuAppearance()
    private let appAppearance = AppAppearancePreferences()
    private var highlightObservation: NSKeyValueObservation?
    private var appearanceObserver: NSObjectProtocol?
    private var popoverController: UsagePresentationController?
    private var windowController: UsagePresentationController?
    private let store: UsageStore
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var subscriptions = Set<AnyCancellable>()
    private var settingsWindow: NSWindow?
    private var usageWindow: NSWindow?
    private var touchBarController: UsageTouchBarController?
    private let packageMode: ApplicationPackageMode
    private let iconLease: IconSwitchLease?
    private(set) lazy var applicationIcon: ApplicationIconController? =
        packageMode == .fixedIcon ? nil : ApplicationIconController(
            service: RuntimeApplicationIconService(lease: iconLease), onReady: { NSApp.terminate(nil) })

    init(packageMode: ApplicationPackageMode, iconLease: IconSwitchLease?, store: UsageStore = UsageStore()) {
        self.packageMode = packageMode
        self.iconLease = iconLease
        self.store = store
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let touchBar = UsageTouchBarController(store: store)
        touchBarController = touchBar
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        popover.behavior = .transient
        let content = UsagePresentationController(store: store, settings: { [weak self] in self?.showSettings() })
        popoverController = content
        popover.contentViewController = content
        content.onSizeChange = { [weak self] size in self?.popover.contentSize = size }
        popover.contentSize = content.preferredContentSize
        updateAppAppearance()
        appAppearance.objectWillChange.sink { [weak self] in
            Task { @MainActor in self?.updateAppAppearance() }
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: RunLoop.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.store.refreshPresentationLocale() }
            }.store(in: &subscriptions)
        appearance.objectWillChange.sink { [weak self] in Task { @MainActor in self?.updateStatus() } }.store(in: &subscriptions)
        highlightObservation = item.button?.cell?.observe(\.isHighlighted, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateStatus() }
        }
        appearanceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateStatus() }
        }
        store.objectWillChange.sink { [weak self] in
            Task { @MainActor in self?.updateStatus() }
        }.store(in: &subscriptions)
        updateStatus()
        store.refresh()
        if CommandLine.arguments.contains("--show-window") { showUsage() }
        if CommandLine.arguments.contains("--show-popover") { togglePopover() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showUsage()
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        applicationIcon?.beginShutdown()
        touchBarController?.shutdown()
        store.shutdown()
        guard store.refreshing || applicationIcon?.needsShutdownWait == true else { return .terminateNow }
        // Cancellation unwinds the worker and reaps its child before normal quit.
        Task {
            await store.waitForRefresh()
            await applicationIcon?.waitForShutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    private func updateStatus() {
        guard let item = statusItem, let button = item.button else { return }
        let highlighted = button.cell?.isHighlighted == true
        let override = MenuRenderer.requiresSystemColors(store: store, highlighted: highlighted, increasedContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        MenuRenderer.update(item, title: store.menuTitle, showIcon: store.showIcon, appearance: appearance,
                            systemOverride: override, highlighted: highlighted, symbolDescription: store.text(appearance.symbol.title))
        let symbol = store.showIcon ? store.text(appearance.symbol.title) + ". " : ""
        button.toolTip = symbol + store.localizer.format("%@ — click for details", store.statusDescription)
        button.setAccessibilityLabel("QuotaTile. \(symbol)\(store.statusDescription)")
        settingsWindow?.title = store.text("QuotaTile Settings")
    }
    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else {
            popoverController?.configure(available: button.window?.screen?.visibleFrame.size ?? NSSize(width: 1440, height: 900))
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY); NSApp.activate(ignoringOtherApps: true) }
    }
    private func showSettings() {
        popover.performClose(nil)
        if settingsWindow == nil {
            settingsWindow = SettingsWindow.make(title: store.text("QuotaTile Settings"),
                view: SettingsView(store: store, appearance: appearance, appAppearance: appAppearance,
                                   touchBar: touchBarController, applicationIcon: applicationIcon),
                available: NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900))
            updateAppAppearance()
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    private func showUsage() {
        popover.performClose(nil)
        if usageWindow == nil {
            let content = UsagePresentationController(store: store, settings: { [weak self] in self?.showSettings() })
            windowController = content
            let window = NSWindow(contentViewController: content)
            window.title = "QuotaTile"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            content.onSizeChange = { [weak window] size in window?.setContentSize(size) }
            content.configure(available: NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900))
            window.setContentSize(content.preferredContentSize)
            window.center()
            usageWindow = window
            updateAppAppearance()
        }
        usageWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    private func updateAppAppearance() {
        appAppearance.apply(to: popover)
        appAppearance.applyToSharedColorPanel()
        for window in [settingsWindow, usageWindow].compactMap({ $0 }) {
            appAppearance.apply(to: window)
        }
    }
}
