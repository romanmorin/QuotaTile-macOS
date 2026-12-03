import Foundation
import Darwin

public final class IconSwitchLease: @unchecked Sendable {
    static let inheritedLock: Int32 = 198
    static let inheritedParent: Int32 = 199
    let lockFD: Int32
    let parentFD: Int32
    let parentURL: URL
    let parentStat: stat
    let lockStat: stat
    private let closeLock = NSLock()
    private var closed = false

    private init(lock: Int32, parent: Int32, url: URL, parentStat: stat, lockStat: stat) {
        lockFD = lock; parentFD = parent; parentURL = url; self.parentStat = parentStat; self.lockStat = lockStat
    }
    deinit { close() }
    public func close() {
        closeLock.lock(); defer { closeLock.unlock() }
        guard !closed else { return }
        closed = true
        // Do not LOCK_UN: the helper's dup2 descriptor shares this open-file description.
        Darwin.close(lockFD); Darwin.close(parentFD)
    }
    public static func acquire(appURL: URL) throws -> IconSwitchLease {
        guard appURL.lastPathComponent == IconFiles.appName else { throw IconSwitchError.invalidLocation }
        _ = try IconFiles.attributes(appURL)
        let parentURL = appURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let parent = open(parentURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw IconSwitchError.notWritable }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0, parentInfo.st_uid == geteuid(), parentInfo.st_mode & 0o022 == 0 else {
            Darwin.close(parent); throw IconSwitchError.invalidLocation
        }
        let lock = openat(parent, IconFiles.lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { Darwin.close(parent); throw IconSwitchError.notWritable }
        var lockInfo = stat()
        guard fstat(lock, &lockInfo) == 0, lockInfo.st_uid == geteuid(), lockInfo.st_nlink == 1,
              lockInfo.st_mode & S_IFMT == S_IFREG, lockInfo.st_mode & 0o777 == 0o600 else {
            Darwin.close(lock); Darwin.close(parent); throw IconSwitchError.invalidLocation
        }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(lock); Darwin.close(parent); throw IconSwitchError.busy
        }
        return IconSwitchLease(lock: lock, parent: parent, url: parentURL, parentStat: parentInfo, lockStat: lockInfo)
    }
    static func inherited(for request: IconSwitchRequest) throws -> IconSwitchLease {
        var parent = stat(), lock = stat(), entry = stat()
        guard fstat(inheritedParent, &parent) == 0, fstat(inheritedLock, &lock) == 0,
              parent.st_mode & S_IFMT == S_IFDIR, parent.st_uid == geteuid(), parent.st_mode & 0o022 == 0,
              lock.st_mode & S_IFMT == S_IFREG, lock.st_uid == geteuid(), lock.st_mode & 0o777 == 0o600,
              UInt64(parent.st_dev) == request.parentDevice, parent.st_ino == request.parentInode,
              UInt64(lock.st_dev) == request.lockDevice, lock.st_ino == request.lockInode,
              fstatat(inheritedParent, IconFiles.lockName, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              entry.st_dev == lock.st_dev, entry.st_ino == lock.st_ino,
              flock(inheritedLock, LOCK_EX | LOCK_NB) == 0 else { throw IconSwitchError.invalidRequest }
        return IconSwitchLease(lock: inheritedLock, parent: inheritedParent,
            url: request.targetURL.deletingLastPathComponent(), parentStat: parent, lockStat: lock)
    }
    func validateAnchor(_ request: IconSwitchRequest) throws {
        var actual = stat(), target = stat()
        let path = try IconFiles.attributes(parentURL)
        guard fstat(parentFD, &actual) == 0, UInt64(actual.st_dev) == request.parentDevice,
              actual.st_ino == request.parentInode,
              path.st_ino == actual.st_ino, path.st_dev == actual.st_dev,
              fstatat(parentFD, IconFiles.appName, &target, AT_SYMLINK_NOFOLLOW) == 0,
              target.st_mode & S_IFMT == S_IFDIR, target.st_uid == geteuid() else { throw IconSwitchError.invalidRequest }
    }
    func spawn(_ request: IconSwitchRequest) throws -> Int32 {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0, posix_spawnattr_init(&attributes) == 0 else { throw IconSwitchError.helperUnavailable }
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        let null = open("/dev/null", O_RDWR | O_CLOEXEC)
        guard null >= 0 else { throw IconSwitchError.helperUnavailable }
        defer { Darwin.close(null) }
        for fd: Int32 in [0, 1, 2] {
            guard posix_spawn_file_actions_adddup2(&actions, null, fd) == 0 else { throw IconSwitchError.helperUnavailable }
        }
        guard posix_spawn_file_actions_adddup2(&actions, lockFD, Self.inheritedLock) == 0,
              posix_spawn_file_actions_adddup2(&actions, parentFD, Self.inheritedParent) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else { throw IconSwitchError.helperUnavailable }
        let arguments = [request.helperURL.path, "--request", request.requestURL.path].map { $0.withCString { strdup($0) } } + [nil]
        let environment = (["LANG=C", "LC_ALL=C"] as [String]).map { $0.withCString { strdup($0) } } + [nil]
        defer { arguments.forEach { free($0) }; environment.forEach { free($0) } }
        var pid: pid_t = 0
        let status = arguments.withUnsafeBufferPointer { args in
            environment.withUnsafeBufferPointer { env in
                posix_spawn(&pid, request.helperURL.path, &actions, &attributes, args.baseAddress, env.baseAddress)
            }
        }
        guard status == 0 else { throw IconSwitchError.helperUnavailable }
        return pid
    }
}
