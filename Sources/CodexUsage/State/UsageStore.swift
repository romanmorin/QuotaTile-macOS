import AppKit
import CodexCore
import Combine

@MainActor final class UsageStore: ObservableObject {
    @Published private(set) var snapshot: Snapshot?
    @Published private var errorKey: String?
    private var lastClientError: ClientError?
    var error: String? { lastClientError.map { localizer.clientError($0) } ?? errorKey.map { localizer.text($0) } }
    @Published private(set) var refreshing = false
    @Published private(set) var lastVerifiedAt: Date?
    @Published private(set) var lastUsageAt: Date?
    @Published var interval: Int {
        willSet {
            // A longer interval must not revive data whose expiry callback is still queued.
            if !stopping && newValue > interval { updateFreshness() }
        }
        didSet {
            guard !stopping else { return }
            defaults.set(interval, forKey: "refreshMinutes")
            updateFreshness()
            scheduleFreshness()
            schedule()
        }
    }
    @Published var showIcon: Bool { didSet { defaults.set(showIcon, forKey: "showIcon") } }
    @Published var language: AppLanguage { didSet { defaults.set(language.rawValue, forKey: "appLanguage") } }
    // @Published announces before assignment. Reconcile observation synchronously
    // after each change, even for an off/on pair in the same main-actor turn.
    let touchBarSettingsChanged = PassthroughSubject<Void, Never>()
    @Published var touchBarEnabled: Bool {
        didSet {
            defaults.set(touchBarEnabled, forKey: "touchBarEnabled")
            touchBarSettingsChanged.send()
        }
    }
    @Published var automaticTouchBar: Bool {
        didSet {
            defaults.set(automaticTouchBar, forKey: "touchBarWhenCodexActive")
            touchBarSettingsChanged.send()
        }
    }
    var localizer: Localizer { Localizer(language: language) }
    func text(_ key: String) -> String { localizer.text(key) }
    private var timer: Timer?
    private var freshnessTimer: Timer?
    // Invalidating a Timer cannot retract a callback already queued on MainActor.
    private var pollArm: UInt64 = 0
    private var expiryArm: UInt64 = 0
    private var wakeObserver: NSObjectProtocol?
    private var clockObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var stopping = false
    private var failures = 0
    private var lastVersion: String?
    private var lastExecutable: String?
    @Published private var refreshTrace: [String] = []
    private enum RefreshTrigger: String { case explicit, automatic, timer, wake, clockChange }
    // Startup until the first completion. Interval edits never reset this anchor.
    private var pollAnchor: ContinuousClock.Instant
    private(set) var nextRefreshAt: ContinuousClock.Instant?
    private let fetch: @Sendable () async throws -> Snapshot
    private let now: @MainActor () -> Date
    private let instant: @MainActor () -> ContinuousClock.Instant
    private let defaults: UserDefaults
    private let schedulingEnabled: Bool

    init(defaults: UserDefaults = .standard, schedulingEnabled: Bool = true,
         now: @escaping @MainActor () -> Date = Date.init,
         instant: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
         fetch: @escaping @Sendable () async throws -> Snapshot = AppServerClient.fetch) {
        self.defaults = defaults
        self.schedulingEnabled = schedulingEnabled
        self.now = now
        self.instant = instant
        pollAnchor = instant()
        self.fetch = fetch
        let saved = defaults.integer(forKey: "refreshMinutes")
        interval = [1, 5, 15, 30].contains(saved) ? saved : 5
        showIcon = defaults.object(forKey: "showIcon") as? Bool ?? true
        language = AppLanguage.saved(defaults.string(forKey: "appLanguage"))
        touchBarEnabled = defaults.object(forKey: "touchBarEnabled") as? Bool ?? false
        automaticTouchBar = defaults.object(forKey: "touchBarWhenCodexActive") as? Bool ?? true
        schedule()
        if schedulingEnabled {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshIfDue(trigger: .wake) }
            }
            clockObserver = NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshIfDue(trigger: .clockChange) }
            }
        }
    }

    func refreshPresentationLocale() {
        objectWillChange.send()
    }

    func refresh() {
        refresh(trigger: .explicit)
    }
    private func refresh(trigger: RefreshTrigger) {
        updateFreshness()
        guard !refreshing, !stopping else {
            recordRefresh("\(trigger.rawValue) ignored: \(stopping ? "stopping" : "in-flight")")
            return
        }
        timer?.invalidate()
        nextRefreshAt = nil
        refreshing = true
        generation &+= 1
        let currentGeneration = generation
        recordRefresh("\(trigger.rawValue) admitted")
        refreshTask = Task {
            defer {
                pollAnchor = instant()
                refreshing = false
                refreshTask = nil
                recordRefresh("\(trigger.rawValue) completed")
                schedule()
            }
            do {
                recordRefresh("\(trigger.rawValue) fetch-started")
                let result = try await fetch()
                guard !Task.isCancelled, generation == currentGeneration, !stopping else {
                    recordRefresh("\(trigger.rawValue) discarded: cancelled/generation/stopping")
                    return
                }
                lastVerifiedAt = result.fetchedAt
                if result.usage.hasKnownUsage { lastUsageAt = result.fetchedAt }
                lastVersion = result.version
                lastExecutable = result.executable
                lastClientError = nil
                errorKey = nil
                failures = 0
                guard instant() < expiry(of: result) else {
                    expireSnapshot()
                    recordRefresh("\(trigger.rawValue) expired before publication")
                    return
                }
                snapshot = result
                scheduleFreshness()
                recordRefresh("\(trigger.rawValue) accepted/published")
            } catch is CancellationError {
                // No publication or failure count for an intentionally cancelled read.
                recordRefresh("\(trigger.rawValue) cancelled")
            } catch {
                guard !Task.isCancelled, generation == currentGeneration, !stopping else { return }
                snapshot = nil
                freshnessTimer?.invalidate()
                failures = min(failures + 1, 6)
                lastClientError = error as? ClientError
                errorKey = "Usage refresh failed."
                recordRefresh("\(trigger.rawValue) failed")
            }
        }
    }

    func cancelRefresh() {
        generation &+= 1
        refreshTask?.cancel()
        // Keep the gate closed until cleanup finishes, even for a noncooperative fetch.
    }
    func shutdown() {
        stopping = true
        timer?.invalidate()
        freshnessTimer?.invalidate()
        nextRefreshAt = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        if let clockObserver { NotificationCenter.default.removeObserver(clockObserver) }
        clockObserver = nil
        cancelRefresh()
    }
    func waitForRefresh() async { await refreshTask?.value }

    var nextRefreshDelay: TimeInterval {
        min(Double(interval * 60) * pow(2, Double(max(0, failures - 1))), 30 * 60)
    }
    func refreshIfDue() {
        refreshIfDue(trigger: .automatic)
    }
    private func refreshIfDue(trigger: RefreshTrigger, firedAt: Date? = nil) {
        guard !stopping else { return }
        updateFreshness()
        // Run-loop timers deliver callbacks. Only elapsed time, including sleep, determines due work.
        let checkedAt = now()
        let delta = nextRefreshAt.map { $0.duration(to: instant()) }
        let due = delta.map { $0 >= .zero } ?? false
        let deltaMS = delta.map { String($0 / .milliseconds(1)) } ?? "none"
        let deadline = delta.map { checkedAt.addingTimeInterval(-($0 / .seconds(1))) }
        recordRefresh("\(trigger.rawValue) \(due ? "due" : "not-due"); deltaMs=\(deltaMS); deadline=\(diagnosticDate(deadline)); fired=\(diagnosticDate(firedAt))", at: checkedAt)
        // Redeliver both outstanding deadlines relative to now after sleep or a clock adjustment.
        // Expiry remains armed even when a refresh is already running.
        let resync = trigger == .wake || trigger == .clockChange
        if resync { scheduleFreshness() }
        if due {
            refresh(trigger: trigger)
        } else if (resync || trigger == .timer), let deadline = nextRefreshAt {
            armTimer(for: deadline)
        }
    }
    private func schedule() {
        guard !stopping, !refreshing else { return }
        let deadline = pollAnchor + .seconds(nextRefreshDelay)
        nextRefreshAt = deadline
        if deadline <= instant() { refreshIfDue() }
        else { armTimer(for: deadline) }
    }
    private func delay(until deadline: ContinuousClock.Instant) -> TimeInterval {
        // Avoid spinning on native callbacks just shy of the deadline.
        max(0.001, instant().duration(to: deadline) / .seconds(1))
    }
    private func armTimer(for deadline: ContinuousClock.Instant) {
        timer?.invalidate()
        guard schedulingEnabled, !stopping, !refreshing else { return }
        pollArm &+= 1
        let arm = pollArm
        let timer = Timer(timeInterval: delay(until: deadline), repeats: false) { [weak self] _ in
            let firedAt = Date()
            Task { @MainActor in
                guard let self, !self.stopping else { return }
                guard self.pollArm == arm, self.nextRefreshAt == deadline else {
                    self.recordRefresh("timer ignored: superseded")
                    return
                }
                self.refreshIfDue(trigger: .timer, firedAt: firedAt)
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        recordRefresh("scheduled deadline=\(diagnosticDate(projectedRefreshDate)); fire=\(diagnosticDate(timer.fireDate))")
    }
    private func expiry(of snapshot: Snapshot) -> ContinuousClock.Instant {
        snapshot.acquiredAt + .seconds(interval * 60 + 30)
    }
    private func scheduleFreshness() {
        freshnessTimer?.invalidate()
        guard schedulingEnabled, !stopping, let snapshot else { return }
        expiryArm &+= 1
        let arm = expiryArm
        let timer = Timer(timeInterval: delay(until: expiry(of: snapshot)), repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.stopping, self.expiryArm == arm else { return }
                self.updateFreshness()
                if self.snapshot != nil { self.scheduleFreshness() }
            }
        }
        freshnessTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func updateFreshness() {
        if let snapshot, instant() >= expiry(of: snapshot) { expireSnapshot() }
    }
    private func expireSnapshot() {
        snapshot = nil
        freshnessTimer?.invalidate()
        lastClientError = nil
        errorKey = "Verified data has expired. Refresh to check the current account."
    }
    var stale: Bool {
        guard let snapshot else { return lastVerifiedAt != nil }
        return error != nil || instant() >= expiry(of: snapshot)
    }
    var visibleSnapshot: Snapshot? { stale ? nil : snapshot }
    var menuTitle: String {
        guard let snapshot = visibleSnapshot else { return refreshing ? "…" : "—" }
        if let warning = localizer.mainWarning(snapshot.usage) { return warning.title }
        let values = snapshot.usage.main?.windows.map { $0.remaining.map { localizer.percent($0) } ?? "—" } ?? []
        return values.isEmpty ? "—" : values.joined(separator: " · ")
    }
    var statusDescription: String {
        guard let snapshot = visibleSnapshot else {
            return refreshing ? text("Checking current account usage") : error ?? text("Usage unavailable")
        }
        let warning = localizer.mainWarning(snapshot.usage)
        let windows = snapshot.usage.main?.windows ?? []
        let details = windows.map { window in
            let value = window.remaining == nil ? text("unavailable") : localizer.remaining(window, restricted: warning != nil)
            return "\(localizer.windowLabel(window)): \(value)"
        }.joined(separator: "; ")
        let measurement = details.isEmpty ? text("No rate-limit windows reported; usage unavailable") : details
        let values = [warning?.detail, measurement].compactMap { $0 }.joined(separator: ". ")
        return refreshing ? localizer.format("Refreshing; previous verified data. %@", values) : values
    }
    var planTitle: String? {
        guard let snapshot = visibleSnapshot else { return nil }
        return localizer.planTitle(snapshot.account.planType ?? snapshot.usage.main?.planType)
    }
    var usageStateLabel: String {
        if refreshing { return text("Updating…") }
        if let lastClientError {
            switch lastClientError {
            case .signedOut: return text("Signed out")
            case .accountChanged, .apiKey: return text("Account unverified")
            default: return text("Unavailable")
            }
        }
        return text(stale ? "Expired data" : "Unavailable")
    }
    private var windowDiagnostics: String {
        guard let snapshot = visibleSnapshot else { return text("not observed") }
        return snapshot.usage.buckets.enumerated().map { index, bucket in
            let windows = [("primary", bucket.value.primary), ("secondary", bucket.value.secondary)].map { name, window in
                guard let window else { return "\(name)=absent" }
                return "\(name):durationMinutes=\(window.windowDurationMins?.description ?? "absent"),reset=\(window.resetsAt != nil),percentage=\(window.usedPercent != nil)"
            }.joined(separator: ";")
            return "bucket\(index + 1){\(windows);credits=\(bucket.value.credits != nil)}"
        }.joined(separator: " | ")
    }
    private func diagnosticDate(_ date: Date?) -> String {
        date.map { $0.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)) } ?? "none"
    }
    private func recordRefresh(_ event: String, at date: Date? = nil) {
        // Fixed local lifecycle vocabulary and timestamps only. Keep twelve
        // process-local entries; never persist, transmit or include server data.
        refreshTrace = Array((refreshTrace + ["\(diagnosticDate(date ?? now())) \(event)"]).suffix(12))
    }
    private var projectedRefreshDate: Date? {
        nextRefreshAt.map { now().addingTimeInterval(instant().duration(to: $0) / .seconds(1)) }
    }
    var refreshDiagnostics: String {
        "interval=\(interval)m; inFlight=\(refreshing); armed=\(timer?.isValid ?? false); next=\(diagnosticDate(projectedRefreshDate)); failures=\(failures); backoff=\(nextRefreshDelay)s\n" + refreshTrace.joined(separator: "\n")
    }
    var supportDiagnostics: String {
        // Build only on explicit copy. Omit all account metadata, usage values
        // and executable paths, even if they would pass the internal allowlist.
        let version = lastVersion.flatMap { value in
            value.count < 100 && value.range(of: #"^codex-cli [0-9]+\.[0-9]+\.[0-9]+(?:-(?:alpha|beta|rc)\.[0-9]+(?:\.[0-9]+)*)?$"#,
                                            options: .regularExpression) != nil ? value : nil
        } ?? text(lastVersion == nil ? "Not yet verified" : "Unavailable / redacted")
        let rows: [(String, String)] = [
            ("macOS", ProcessInfo.processInfo.operatingSystemVersionString),
            ("Codex version", version),
            ("Last verified account check", lastVerifiedAt.map { localizer.date($0, seconds: true) } ?? text("Never")),
            ("Last usage measurement", lastUsageAt.map { localizer.date($0, seconds: true) } ?? text("Never")),
            ("Last error", error ?? text("None")),
            ("Automatic refresh", refreshDiagnostics)
        ]
        return AppInfo.display + "\n" + rows.map { "\(text($0.0)): \($0.1)" }.joined(separator: "\n")
    }
    @discardableResult func copySupportDiagnostics(to pasteboard: NSPasteboard = .general) -> Bool {
        let value = supportDiagnostics
        pasteboard.clearContents()
        return pasteboard.setString(value, forType: .string)
    }
    var diagnostics: String {
        // Explicit allowlist: never copy arbitrary server strings or raw responses.
        let snapshot = visibleSnapshot
        // Reuse verified local metadata. Signature validation belongs to the
        // detached refresh worker, never to main-thread view rendering.
        let safePath = lastExecutable?.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~") ?? text("Not yet verified")
        func safe(_ value: String?) -> String {
            let result = DiagnosticSanitizer.identifier(value)
            return result == "Unavailable / redacted" ? text(result) : result
        }
        let rows: [(String, String)] = [
            ("macOS", ProcessInfo.processInfo.operatingSystemVersionString),
            ("Executable", safePath),
            ("Codex version", lastVersion ?? text("Not yet verified")),
            ("Last verified account check", lastVerifiedAt.map { localizer.date($0, seconds: true) } ?? text("Never")),
            ("Last usage measurement", lastUsageAt.map { localizer.date($0, seconds: true) } ?? text("Never")),
            ("Last error", error ?? text("None")),
            ("Automatic refresh", refreshDiagnostics),
            ("Plan", safe(snapshot?.plan)),
            ("Account kind", safe(snapshot?.account.type)),
            ("Buckets", snapshot?.usage.buckets.count.description ?? text("not observed")),
            ("Window metadata", windowDiagnostics),
            ("Account consistency", text("bracketed metadata and notification generation; no atomic server transaction")),
            ("Protocol", "newline JSON-RPC / stdio; initialize + initialized"),
            ("Reads", "account/read (refreshToken=false), account/rateLimits/read"),
            ("Multi-bucket response", text(snapshot?.usage.rateLimitsByLimitId != nil ? "present" : "not observed")),
            ("Reset-credit summary", text(snapshot?.usage.rateLimitResetCredits != nil ? "present" : "not observed")),
            ("Notifications", text("account/updated invalidates; at most three attempts within one process deadline"))
        ]
        return AppInfo.display + " (" + text("unofficial") + ")\n" + rows.map { "\(text($0.0)): \($0.1)" }.joined(separator: "\n")
    }
}
