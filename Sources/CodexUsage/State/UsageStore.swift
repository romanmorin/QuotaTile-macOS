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
        didSet {
            defaults.set(interval, forKey: "refreshMinutes")
            updateFreshness()
            scheduleFreshness()
            schedule()
        }
    }
    @Published var showIcon: Bool { didSet { defaults.set(showIcon, forKey: "showIcon") } }
    @Published var language: AppLanguage { didSet { defaults.set(language.rawValue, forKey: "appLanguage") } }
    @Published var touchBarEnabled: Bool { didSet { defaults.set(touchBarEnabled, forKey: "touchBarEnabled") } }
    @Published var automaticTouchBar: Bool { didSet { defaults.set(automaticTouchBar, forKey: "touchBarWhenCodexActive") } }
    var localizer: Localizer { Localizer(language: language) }
    func text(_ key: String) -> String { localizer.text(key) }
    private var timer: Timer?
    private var freshnessTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var stopping = false
    private var failures = 0
    private var lastVersion: String?
    private var lastExecutable: String?
    @Published private var refreshTrace: [String] = []
    private enum RefreshTrigger: String { case explicit, automatic, timer, wake }
    private(set) var nextRefreshAt: Date?
    private let fetch: @Sendable () async throws -> Snapshot
    private let now: @MainActor () -> Date
    private let defaults: UserDefaults
    private let schedulingEnabled: Bool

    init(defaults: UserDefaults = .standard, schedulingEnabled: Bool = true,
         now: @escaping @MainActor () -> Date = Date.init,
         fetch: @escaping @Sendable () async throws -> Snapshot = AppServerClient.fetch) {
        self.defaults = defaults
        self.schedulingEnabled = schedulingEnabled
        self.now = now
        self.fetch = fetch
        let saved = defaults.integer(forKey: "refreshMinutes")
        interval = [1, 5, 15, 30].contains(saved) ? saved : 5
        showIcon = defaults.object(forKey: "showIcon") as? Bool ?? true
        language = AppLanguage.saved(defaults.string(forKey: "appLanguage"))
        touchBarEnabled = defaults.object(forKey: "touchBarEnabled") as? Bool ?? true
        automaticTouchBar = defaults.object(forKey: "touchBarWhenCodexActive") as? Bool ?? true
        schedule()
        if schedulingEnabled {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshIfDue(trigger: .wake) }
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
        refreshing = true
        generation &+= 1
        let currentGeneration = generation
        recordRefresh("\(trigger.rawValue) admitted")
        refreshTask = Task {
            defer {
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
                // Publish only a complete, coherently verified account/usage read.
                snapshot = result
                lastVerifiedAt = result.fetchedAt
                if result.usage.hasKnownUsage { lastUsageAt = result.fetchedAt }
                lastVersion = result.version
                lastExecutable = result.executable
                lastClientError = nil
                errorKey = nil
                failures = 0
                updateFreshness()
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
        updateFreshness()
        let checkedAt = now()
        let due = nextRefreshAt.map { checkedAt >= $0 } ?? false
        let delta = nextRefreshAt.map { String(checkedAt.timeIntervalSince($0) * 1_000) } ?? "none"
        // Capture the decision before publishing diagnostic changes. Recording
        // must not turn an early callback into a due request through its own work.
        recordRefresh("\(trigger.rawValue) \(due ? "due" : "not-due"); deltaMs=\(delta); deadline=\(diagnosticDate(nextRefreshAt)); fired=\(diagnosticDate(firedAt))", at: checkedAt)
        guard due else {
            // A native one-shot can fire just before the wall-clock deadline.
            // Keep that deadline armed instead of losing automatic scheduling.
            if trigger == .timer, timer?.isValid != true, let deadline = nextRefreshAt {
                armTimer(for: deadline)
            }
            return
        }
        refresh(trigger: trigger)
    }
    private func schedule() {
        timer?.invalidate()
        guard !stopping else { return }
        let deadline = now().addingTimeInterval(nextRefreshDelay)
        nextRefreshAt = deadline
        armTimer(for: deadline)
    }
    private func armTimer(for deadline: Date) {
        guard schedulingEnabled, !stopping, !refreshing else { return }
        // A one-millisecond floor prevents a sub-resolution early callback loop;
        // the due check still prevents any account read before the saved deadline.
        let delay = max(0.001, deadline.timeIntervalSince(now()))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            let firedAt = Date()
            Task { @MainActor in self?.refreshIfDue(trigger: .timer, firedAt: firedAt) }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        recordRefresh("scheduled deadline=\(diagnosticDate(nextRefreshAt)); fire=\(diagnosticDate(timer.fireDate))")
    }
    private func scheduleFreshness() {
        freshnessTimer?.invalidate()
        guard schedulingEnabled, !stopping, let snapshot else { return }
        let delay = max(0.001, snapshot.fetchedAt.addingTimeInterval(Double(interval * 60 + 30)).timeIntervalSince(now()))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.updateFreshness()
                if self.snapshot != nil, self.freshnessTimer?.isValid != true {
                    // Preserve the snapshot's original expiry after an early
                    // one-shot callback; this only rearms local invalidation.
                    self.scheduleFreshness()
                }
            }
        }
        freshnessTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func updateFreshness() {
        guard snapshot != nil, isStale(at: now()) else { return }
        snapshot = nil
        freshnessTimer?.invalidate()
        lastClientError = nil
        errorKey = "Verified data has expired. Refresh to check the current account."
    }
    func isStale(at date: Date) -> Bool {
        guard let snapshot else { return lastVerifiedAt != nil }
        return error != nil || date.timeIntervalSince(snapshot.fetchedAt) >= Double(interval * 60 + 30)
    }
    var stale: Bool { isStale(at: now()) }
    var visibleSnapshot: Snapshot? { stale ? nil : snapshot }
    var menuTitle: String {
        guard let snapshot = visibleSnapshot else { return refreshing ? "…" : "—" }
        let values = snapshot.usage.main?.windows.map { $0.remaining.map { localizer.percent($0) } ?? "—" } ?? []
        return values.isEmpty ? "—" : values.joined(separator: " · ")
    }
    var statusDescription: String {
        guard let snapshot = visibleSnapshot else {
            return refreshing ? text("Checking current account usage") : error ?? text("Usage unavailable")
        }
        let windows = snapshot.usage.main?.windows ?? []
        let details = windows.map { window in
            "\(localizer.windowLabel(window)): \(window.remaining.map { localizer.format("%@ remaining", localizer.percent($0)) } ?? text("unavailable"))"
        }.joined(separator: "; ")
        let values = details.isEmpty ? text("No rate-limit windows reported; usage unavailable") : details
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
    var refreshDiagnostics: String {
        "interval=\(interval)m; inFlight=\(refreshing); armed=\(timer?.isValid ?? false); next=\(diagnosticDate(nextRefreshAt)); failures=\(failures); backoff=\(nextRefreshDelay)s\n" + refreshTrace.joined(separator: "\n")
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
