import Foundation
import CryptoKit
import Darwin

public enum ApplicationIconChoice: String, Codable, CaseIterable, Sendable {
    case midnight
    case lightFrosted = "light-frosted"
    case boreal, graphite
    public var resource: String {
        switch self {
        case .midnight: "TwinHorizonMidnight"
        case .lightFrosted: "TwinHorizonLightFrosted"
        case .boreal: "TwinHorizonBoreal"
        case .graphite: "TwinHorizonGraphite"
        }
    }
    var digest: String {
        switch self {
        case .midnight: "cb4acf774e92abf85c2ad08204f6b3ca537a820eae4528476260b2adddd9f19c"
        case .lightFrosted: "42ad98dd1a187035cab2ff160434bf8640b48a32a3e92023e45fc40d102f64d3"
        case .boreal: "ef16cb7a7fa7c024e1a5bfafcc47a350e5debedd386878f34bcfdad7de9e2bcb"
        case .graphite: "1b318d61a4896fcbbbd50ff612da9fec3bfb3cd072cfab977102f568b7ef7499"
        }
    }
}

public enum IconSwitchError: String, Error, Codable, Sendable {
    case invalidLocation, busy, notWritable, unsupportedVolume, invalidPackage, signatureInvalid
    case variantUnavailable, differentBuild, unexpectedFiles, differentExecutable, invalidRequest
    case parentTimeout, parentChanged, appRunning, helperUnavailable, helperTimeout
    case replacementFailed, verificationFailed, rollbackFailed, restartFailed, cancelled
}

public struct IconParentIdentity: Codable, Equatable, Sendable {
    public let pid: Int32
    public let seconds: UInt64
    public let microseconds: UInt64
    enum Observation {
        case present(IconParentIdentity), absent, exiting
    }
    public static func read(_ pid: Int32) throws -> Self? {
        switch try observe(pid) {
        case .present(let identity): return identity
        case .absent: return nil
        case .exiting: throw IconSwitchError.invalidRequest
        }
    }
    static func observe(_ pid: Int32) throws -> Observation {
        var info = proc_bsdinfo()
        errno = 0
        let count = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, Int32(MemoryLayout<proc_bsdinfo>.stride))
        }
        let inspectionError = errno
        guard count == MemoryLayout<proc_bsdinfo>.stride else {
            let existence = kill(pid, 0)
            if existence == -1 && errno == ESRCH { return .absent }
            // An unreaped normally exiting process can lose BSD details before
            // its PID disappears. Only post-authentication waiting tolerates it.
            if count == 0, inspectionError == ESRCH, existence == 0 { return .exiting }
            throw IconSwitchError.invalidRequest
        }
        guard info.pbi_uid == geteuid() else { throw IconSwitchError.invalidRequest }
        return .present(Self(pid: pid, seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec))
    }
}

public struct IconSwitchRequest: Codable, Sendable {
    public let format: Int
    public let targetPath: String
    public let transactionPath: String
    public let choice: ApplicationIconChoice
    public let currentDigest: String
    public let candidateDigest: String
    public let helperDigest: String
    public let parent: IconParentIdentity
    public let parentDevice: UInt64
    public let parentInode: UInt64
    public let lockDevice: UInt64
    public let lockInode: UInt64
    public let createdAt: Date
    public var targetURL: URL { URL(fileURLWithPath: targetPath) }
    public var transactionURL: URL { URL(fileURLWithPath: transactionPath) }
    public var requestURL: URL { transactionURL.appendingPathComponent("request.json") }
    public var helperURL: URL { targetURL.appendingPathComponent("Contents/Helpers/CodexUsageIconHelper") }
}

public struct IconSwitchStatus: Codable, Sendable {
    public let state: String
    public let error: IconSwitchError?
    public init(state: String, error: IconSwitchError? = nil) { self.state = state; self.error = error }
}

enum IconFiles {
    static let appName = "QuotaTile.app"
    static let lockName = ".CodexUsageIconSwitch.lock"
    static let helperPath = "Contents/Helpers/CodexUsageIconHelper"
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func attributes(_ url: URL) throws -> stat {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { throw IconSwitchError.invalidLocation }
        guard value.st_mode & S_IFMT != S_IFLNK, value.st_uid == geteuid(),
              value.st_mode & 0o022 == 0, value.st_mode & 0o7000 == 0 else {
            throw IconSwitchError.invalidLocation
        }
        return value
    }
    static func executable(_ url: URL) throws {
        let value = try attributes(url)
        guard value.st_mode & S_IFMT == S_IFREG, value.st_mode & S_IXUSR != 0,
              FileManager.default.isExecutableFile(atPath: url.path) else { throw IconSwitchError.invalidPackage }
    }
    static func privateDirectory(_ url: URL) throws {
        let value = try attributes(url)
        guard value.st_mode & S_IFMT == S_IFDIR, value.st_mode & 0o777 == 0o700 else { throw IconSwitchError.invalidRequest }
    }
    static func readFile(in root: URL, path: String, maximum: Int = 128 * 1024 * 1024) throws -> Data {
        let components = path.split(separator: "/").map(String.init)
        guard !components.isEmpty, components.allSatisfy({ $0 != "." && $0 != ".." }) else { throw IconSwitchError.invalidPackage }
        var directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw IconSwitchError.invalidPackage }
        defer { Darwin.close(directory) }
        for component in components.dropLast() {
            let child = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw IconSwitchError.invalidPackage }
            Darwin.close(directory); directory = child
        }
        guard let name = components.last else { throw IconSwitchError.invalidPackage }
        let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw IconSwitchError.invalidPackage }
        defer { Darwin.close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & 0o022 == 0, info.st_mode & 0o7000 == 0,
              info.st_size >= 0, info.st_size <= maximum else { throw IconSwitchError.invalidPackage }
        var data = Data(count: Int(info.st_size))
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.read(file, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw IconSwitchError.invalidPackage }
                offset += count
            }
        }
        var extra: UInt8 = 0
        guard Darwin.read(file, &extra, 1) == 0 else { throw IconSwitchError.invalidPackage }
        return data
    }
    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    static func executablePath(_ pid: Int32) throws -> String {
        // libproc.h defines PROC_PIDPATHINFO_MAXSIZE as (4 * MAXPATHLEN).
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let size = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard size > 0 else { throw IconSwitchError.invalidRequest }
        let path = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}
