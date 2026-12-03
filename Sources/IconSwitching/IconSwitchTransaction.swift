import Foundation
import Darwin

public enum IconSwitchTransaction {
    private final class Children: @unchecked Sendable {
        let lock = NSLock()
        var requests: [Int32: String] = [:]
        func insert(_ pid: Int32, request: IconSwitchRequest) {
            lock.lock(); defer { lock.unlock() }
            requests[pid] = request.requestURL.path
        }
        func take(_ pid: Int32, request: IconSwitchRequest) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard requests[pid] == request.requestURL.path else { return false }
            requests.removeValue(forKey: pid)
            return true
        }
    }
    private static let children = Children()
    public static func prepare(appURL: URL, choice: ApplicationIconChoice, lease: IconSwitchLease) throws -> IconSwitchRequest {
        let app = appURL.resolvingSymlinksInPath()
        guard app.lastPathComponent == IconFiles.appName, app.deletingLastPathComponent() == lease.parentURL else { throw IconSwitchError.invalidLocation }
        let metadata = try IconPackageValidator.metadata(at: app)
        guard metadata.choice != choice else { throw IconSwitchError.invalidRequest }
        guard try lease.parentURL.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey]).volumeSupportsSwapRenaming == true else {
            throw IconSwitchError.unsupportedVolume
        }
        let payload = lease.parentURL.appendingPathComponent(".CodexUsageIconVariants").appendingPathComponent(metadata.variantDirectory)
            .appendingPathComponent(choice.rawValue + ".payload")
        for directory in [payload.deletingLastPathComponent().deletingLastPathComponent(), payload.deletingLastPathComponent(), payload] {
            _ = try IconFiles.attributes(directory)
        }
        let transaction = lease.parentURL.appendingPathComponent(".CodexUsageIconSwitch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: transaction, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let candidate = transaction.appendingPathComponent("candidate.app")
        do {
            try FileManager.default.copyItem(at: payload, to: candidate)
            try IconPackageValidator.validate(current: app, candidate: candidate)
            guard try IconPackageValidator.metadata(at: candidate).choice == choice,
                  let parent = try IconParentIdentity.read(getpid()) else { throw IconSwitchError.invalidRequest }
            let request = IconSwitchRequest(format: 1, targetPath: app.path, transactionPath: transaction.path,
                choice: choice, currentDigest: try IconPackageValidator.digest(at: app), candidateDigest: try IconPackageValidator.digest(at: candidate),
                helperDigest: IconFiles.hash(try IconFiles.readFile(in: app, path: IconFiles.helperPath)), parent: parent,
                parentDevice: UInt64(lease.parentStat.st_dev), parentInode: lease.parentStat.st_ino,
                lockDevice: UInt64(lease.lockStat.st_dev), lockInode: lease.lockStat.st_ino, createdAt: Date())
            try IconFiles.write(request, to: request.requestURL)
            return request
        } catch {
            // Only this freshly allocated, exact transaction is removable before handoff.
            try? FileManager.default.removeItem(at: transaction)
            throw (error as? IconSwitchError ?? .variantUnavailable)
        }
    }

    public static func launchHelper(request: IconSwitchRequest, lease: IconSwitchLease) async throws -> Int32 {
        try validateRequest(request, lease: lease)
        let pid = try lease.spawn(request)
        children.insert(pid, request: request)
        do {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if Task.isCancelled { throw IconSwitchError.cancelled }
                if try helperIsReady(request: request, pid: pid) { return pid }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw IconSwitchError.helperTimeout
        } catch {
            try await cancelHelper(request: request, pid: pid)
            throw (error is CancellationError ? IconSwitchError.cancelled : error as? IconSwitchError ?? .helperUnavailable)
        }
    }
    static func helperIsReady(request: IconSwitchRequest, pid: Int32) throws -> Bool {
        // A ready file can outlive a crashed helper. Never authorize Quit
        // when the owned child is already gone or cannot be observed.
        let status = try? readStatus(request.transactionURL.appendingPathComponent("ready.json"))
        var childStatus: Int32 = 0
        let child = waitpid(pid, &childStatus, WNOHANG)
        if child == -1 && errno == EINTR { return false }
        guard child == 0 else { throw IconSwitchError.helperUnavailable }
        guard let status else { return false }
        guard status.state == "ready", status.error == nil else { throw status.error ?? IconSwitchError.helperUnavailable }
        return true
    }
    public static func cancelHelper(request: IconSwitchRequest, pid: Int32) async throws {
        guard children.take(pid, request: request) else { throw IconSwitchError.invalidRequest }
        var cancellationFailure: IconSwitchError?
        do { try cancel(request) }
        catch { cancellationFailure = error as? IconSwitchError ?? .invalidRequest }
        // The app remains running on pre-quit failure. Reap only the child we spawned.
        let reaped = await Task.detached {
            let deadline = Date().addingTimeInterval(65)
            var status: Int32 = 0
            while Date() < deadline {
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid || (result == -1 && errno == ECHILD) { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }.value
        guard reaped else { throw IconSwitchError.helperTimeout }
        if let cancellationFailure { throw cancellationFailure }
    }
    public static func cancel(_ request: IconSwitchRequest) throws {
        try IconFiles.privateDirectory(request.transactionURL)
        try IconFiles.write(IconSwitchStatus(state: "cancelled", error: .cancelled), to: request.transactionURL.appendingPathComponent("cancel.json"))
    }
    public static func readStatus(_ url: URL) throws -> IconSwitchStatus {
        let value = try IconFiles.attributes(url)
        guard value.st_mode & S_IFMT == S_IFREG, value.st_mode & 0o777 == 0o600, value.st_size <= 4096 else { throw IconSwitchError.invalidRequest }
        return try JSONDecoder().decode(IconSwitchStatus.self, from: IconFiles.readFile(in: url.deletingLastPathComponent(), path: url.lastPathComponent, maximum: 4096))
    }
    public static func recordRestartRequested(_ request: IconSwitchRequest) throws {
        try IconFiles.privateDirectory(request.transactionURL)
        guard try readStatus(request.transactionURL.appendingPathComponent("result.json")).state == "committed",
              try IconPackageValidator.digest(at: request.targetURL) == request.candidateDigest else {
            throw IconSwitchError.verificationFailed
        }
        _ = try IconPackageValidator.signature(request.targetURL, identifier: "local.personal.CodexUsage")
        try IconFiles.write(IconSwitchStatus(state: "restart-requested"), to: request.transactionURL.appendingPathComponent("result.json"))
    }
    public static func recordRestartResult(_ request: IconSwitchRequest, succeeded: Bool) throws {
        try IconFiles.privateDirectory(request.transactionURL)
        guard try readStatus(request.transactionURL.appendingPathComponent("result.json")).state == "restart-requested" else { throw IconSwitchError.invalidRequest }
        try IconFiles.write(IconSwitchStatus(state: succeeded ? "restarted" : "restart-failed", error: succeeded ? nil : .restartFailed),
            to: request.transactionURL.appendingPathComponent("result.json"))
    }
    static func validateRequest(_ request: IconSwitchRequest, lease: IconSwitchLease) throws {
        guard request.format == 1, request.targetURL.lastPathComponent == IconFiles.appName,
              request.targetURL.deletingLastPathComponent() == lease.parentURL,
              request.transactionURL.deletingLastPathComponent() == lease.parentURL,
              request.transactionURL.lastPathComponent.hasPrefix(".CodexUsageIconSwitch-"),
              UUID(uuidString: String(request.transactionURL.lastPathComponent.dropFirst(".CodexUsageIconSwitch-".count))) != nil,
              request.createdAt.timeIntervalSinceNow <= 1, request.createdAt.timeIntervalSinceNow >= -45 else { throw IconSwitchError.invalidRequest }
        try IconFiles.privateDirectory(request.transactionURL)
        try lease.validateAnchor(request)
        let candidate = request.transactionURL.appendingPathComponent("candidate.app")
        try IconPackageValidator.validate(current: request.targetURL, candidate: candidate)
        guard try IconPackageValidator.digest(at: request.targetURL) == request.currentDigest,
              try IconPackageValidator.digest(at: candidate) == request.candidateDigest,
              IconFiles.hash(try IconFiles.readFile(in: request.targetURL, path: IconFiles.helperPath)) == request.helperDigest,
              try IconPackageValidator.metadata(at: candidate).choice == request.choice else { throw IconSwitchError.invalidRequest }
    }
    static func waitForParentExit(_ request: IconSwitchRequest, deadline: Date) throws {
        while true {
            if FileManager.default.fileExists(atPath: request.transactionURL.appendingPathComponent("cancel.json").path) { throw IconSwitchError.cancelled }
            switch try IconParentIdentity.observe(request.parent.pid) {
            case .absent: return
            case .present(let actual):
                guard actual == request.parent else { throw IconSwitchError.parentChanged }
            case .exiting: break
            }
            guard Date() < deadline else { throw IconSwitchError.parentTimeout }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }
    static func targetRunning(_ target: URL) throws -> Bool {
        let executable = target.appendingPathComponent("Contents/MacOS/CodexUsage").path
        let required = proc_listallpids(nil, 0)
        guard required >= 0, required < 65536 else { throw IconSwitchError.appRunning }
        var pids = [Int32](repeating: 0, count: Int(required) + 128)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count >= 0, count <= pids.count else { throw IconSwitchError.appRunning }
        for pid in pids.prefix(Int(count)) where pid > 0 && pid != getpid() {
            if (try? IconFiles.executablePath(pid)) == executable { return true }
        }
        return false
    }
    struct Operations {
        var parentWait: (IconSwitchRequest) throws -> Void = { try waitForParentExit($0, deadline: $0.createdAt.addingTimeInterval(45)) }
        var running: (URL) throws -> Bool = targetRunning
        var verifyPublished: (URL) throws -> Void = { _ = try IconPackageValidator.signature($0, identifier: "local.personal.CodexUsage") }
    }
    static func exchange(_ request: IconSwitchRequest, lease: IconSwitchLease, operations: Operations = Operations()) throws {
        try validateRequest(request, lease: lease)
        try operations.parentWait(request)
        try validateRequest(request, lease: lease)
        if FileManager.default.fileExists(atPath: request.transactionURL.appendingPathComponent("cancel.json").path) { throw IconSwitchError.cancelled }
        guard try !operations.running(request.targetURL) else { throw IconSwitchError.appRunning }
        let transactionFD = open(request.transactionURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard transactionFD >= 0 else { throw IconSwitchError.invalidRequest }
        defer { Darwin.close(transactionFD) }
        var info = stat()
        guard fstat(transactionFD, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700,
              info.st_dev == lease.parentStat.st_dev else { throw IconSwitchError.invalidRequest }
        // The native fixture gate observed a stale icon when the directory's whole-second
        // modification time was unchanged. Only this unsealed directory metadata is advanced.
        var original = stat(), staged = stat()
        let candidateFD = openat(transactionFD, "candidate.app", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard candidateFD >= 0 else { throw IconSwitchError.invalidRequest }
        defer { Darwin.close(candidateFD) }
        guard fstatat(lease.parentFD, IconFiles.appName, &original, AT_SYMLINK_NOFOLLOW) == 0,
              fstat(candidateFD, &staged) == 0, staged.st_dev == original.st_dev,
              staged.st_uid == geteuid(), staged.st_mode & S_IFMT == S_IFDIR else { throw IconSwitchError.invalidRequest }
        let modified = max(Int(Date().timeIntervalSince1970), Int(original.st_mtimespec.tv_sec) + 1)
        var times = [timeval(tv_sec: staged.st_atimespec.tv_sec, tv_usec: Int32(staged.st_atimespec.tv_nsec / 1000)),
                     timeval(tv_sec: modified, tv_usec: 0)]
        guard futimes(candidateFD, &times) == 0 else { throw IconSwitchError.replacementFailed }
        try IconFiles.write(IconSwitchStatus(state: "prepared"), to: request.transactionURL.appendingPathComponent("result.json"))
        let journalFD = open(request.transactionURL.appendingPathComponent("result.json").path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard journalFD >= 0 else { throw IconSwitchError.replacementFailed }
        let journalFlushed = fsync(journalFD) == 0
        Darwin.close(journalFD)
        guard journalFlushed, fsync(transactionFD) == 0 else { throw IconSwitchError.replacementFailed }
        guard renameatx_np(lease.parentFD, IconFiles.appName, transactionFD, "candidate.app", UInt32(RENAME_SWAP)) == 0 else {
            throw IconSwitchError.replacementFailed
        }
        do {
            try operations.verifyPublished(request.targetURL)
            guard try IconPackageValidator.digest(at: request.targetURL) == request.candidateDigest,
                  try IconPackageValidator.digest(at: request.transactionURL.appendingPathComponent("candidate.app")) == request.currentDigest else {
                throw IconSwitchError.verificationFailed
            }
            guard fsync(lease.parentFD) == 0, fsync(transactionFD) == 0 else { throw IconSwitchError.verificationFailed }
            try IconFiles.write(IconSwitchStatus(state: "committed"), to: request.transactionURL.appendingPathComponent("result.json"))
        } catch {
            let backup = request.transactionURL.appendingPathComponent("candidate.app")
            guard (try? IconPackageValidator.digest(at: backup)) == request.currentDigest,
                  (try? IconPackageValidator.signature(backup, identifier: "local.personal.CodexUsage")) != nil else {
                throw IconSwitchError.rollbackFailed
            }
            guard renameatx_np(lease.parentFD, IconFiles.appName, transactionFD, "candidate.app", UInt32(RENAME_SWAP)) == 0,
                  (try? IconPackageValidator.digest(at: request.targetURL)) == request.currentDigest,
                  (try? IconPackageValidator.signature(request.targetURL, identifier: "local.personal.CodexUsage")) != nil else {
                throw IconSwitchError.rollbackFailed
            }
            try? IconFiles.write(IconSwitchStatus(state: "rolled-back", error: .verificationFailed), to: request.transactionURL.appendingPathComponent("result.json"))
            throw IconSwitchError.verificationFailed
        }
    }
    public static func runHelper(requestURL: URL, executableURL: URL) throws -> IconSwitchRequest {
        guard requestURL.lastPathComponent == "request.json" else { throw IconSwitchError.invalidRequest }
        try IconFiles.privateDirectory(requestURL.deletingLastPathComponent())
        let attributes = try IconFiles.attributes(requestURL)
        guard attributes.st_mode & S_IFMT == S_IFREG, attributes.st_mode & 0o777 == 0o600, attributes.st_size <= 16 * 1024 else { throw IconSwitchError.invalidRequest }
        let request = try JSONDecoder().decode(IconSwitchRequest.self, from: IconFiles.readFile(in: requestURL.deletingLastPathComponent(), path: "request.json", maximum: 16 * 1024))
        let lease = try IconSwitchLease.inherited(for: request)
        defer { lease.close() }
        do {
            guard requestURL == request.requestURL, getppid() == request.parent.pid,
                  try IconParentIdentity.read(request.parent.pid) == request.parent,
                  try IconFiles.executablePath(request.parent.pid) == request.targetURL.appendingPathComponent("Contents/MacOS/CodexUsage").path,
                  IconFiles.hash(try IconFiles.readFile(in: executableURL.deletingLastPathComponent(), path: executableURL.lastPathComponent)) == request.helperDigest else { throw IconSwitchError.invalidRequest }
            try validateRequest(request, lease: lease)
            try IconFiles.write(IconSwitchStatus(state: "ready"), to: request.transactionURL.appendingPathComponent("ready.json"))
            try exchange(request, lease: lease)
            return request
        } catch {
            let failure = error as? IconSwitchError ?? .invalidRequest
            try? IconFiles.write(IconSwitchStatus(state: "failed", error: failure), to: request.transactionURL.appendingPathComponent("ready.json"))
            if (try? readStatus(request.transactionURL.appendingPathComponent("result.json")))?.state != "rolled-back" {
                try? IconFiles.write(IconSwitchStatus(state: "failed", error: failure), to: request.transactionURL.appendingPathComponent("result.json"))
            }
            throw failure
        }
    }
}
