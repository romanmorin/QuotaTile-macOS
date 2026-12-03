import AppKit
import Combine
import IconSwitching

@MainActor protocol ApplicationIconService: AnyObject {
    var current: ApplicationIconChoice? { get }
    var available: Bool { get }
    func prepareAndLaunch(_ choice: ApplicationIconChoice) async throws
}

@MainActor final class ApplicationIconController: ObservableObject {
    @Published var selected: ApplicationIconChoice
    @Published private(set) var applying = false
    @Published private(set) var error: String?
    let current: ApplicationIconChoice?
    let available: Bool
    private let service: any ApplicationIconService
    private let onReady: () -> Void
    private var task: Task<Void, Never>?
    private var stopping = false
    private(set) var readyToRestart = false

    init(service: any ApplicationIconService, onReady: @escaping () -> Void) {
        self.service = service
        current = service.current
        available = service.available
        selected = service.current ?? .midnight
        self.onReady = onReady
    }
    var canApply: Bool { available && current != nil && selected != current && !applying && !stopping }
    func apply() {
        guard canApply else { return }
        let choice = selected
        applying = true
        error = nil
        task = Task {
            do {
                try await service.prepareAndLaunch(choice)
                guard !stopping, !Task.isCancelled else { applying = false; return }
                readyToRestart = true
                onReady()
            } catch {
                if !stopping { self.error = "The icon could not be prepared. Your current app has been kept." }
                applying = false
            }
        }
    }
    var needsShutdownWait: Bool { applying && !readyToRestart }
    func beginShutdown() {
        stopping = true
        if !readyToRestart { task?.cancel() }
    }
    func waitForShutdown() async { await task?.value }
    func waitForApply() async { await task?.value }
}

@MainActor final class RuntimeApplicationIconService: ApplicationIconService {
    let current: ApplicationIconChoice?
    let available: Bool
    private let appURL: URL
    private let lease: IconSwitchLease?
    init(bundle: Bundle = .main, lease: IconSwitchLease?) {
        let app = bundle.bundleURL
        appURL = app
        self.lease = lease
        let metadata = try? IconPackageValidator.metadata(at: app)
        current = metadata?.choice
        available = lease != nil && metadata.map { value in
            let directory = app.deletingLastPathComponent().appendingPathComponent(".CodexUsageIconVariants")
                .appendingPathComponent(value.variantDirectory)
            return ApplicationIconChoice.allCases.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.rawValue + ".payload").path) }
        } == true
    }
    func prepareAndLaunch(_ choice: ApplicationIconChoice) async throws {
        guard let lease, available else { throw IconSwitchError.variantUnavailable }
        let app = appURL
        let worker = Task.detached(priority: .utility) {
            let request = try IconSwitchTransaction.prepare(appURL: app, choice: choice, lease: lease)
            do {
                try Task.checkCancellation()
                let pid = try await IconSwitchTransaction.launchHelper(request: request, lease: lease)
                return (request, pid)
            } catch {
                try? IconSwitchTransaction.cancel(request)
                throw error
            }
        }
        let ready = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        if Task.isCancelled {
            try await IconSwitchTransaction.cancelHelper(request: ready.0, pid: ready.1)
            throw CancellationError()
        }
    }
}

extension ApplicationIconChoice {
    var title: String {
        switch self {
        case .midnight: "Midnight"
        case .lightFrosted: "Frost"
        case .boreal: "Boreal"
        case .graphite: "Graphite"
        }
    }
    static func preview(_ choice: Self, bundle: Bundle = .main) -> NSImage? {
        guard let url = bundle.url(forResource: choice.resource, withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }
}
