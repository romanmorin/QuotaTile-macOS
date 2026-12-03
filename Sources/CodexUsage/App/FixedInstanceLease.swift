import Darwin
import Foundation

final class FixedInstanceLease {
    private static let name = "local.personal.CodexUsage.fixed-icon.lock"
    private let descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }

    static func acquire() throws -> FixedInstanceLease? {
        // Use the effective user's home record so launch environment and bundle
        // path cannot send two copies to different lock files.
        guard let home = getpwuid(geteuid())?.pointee.pw_dir else {
            throw CocoaError(.fileNoSuchFile)
        }
        let directory = URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return try acquire(in: directory)
    }

    static func acquire(in directory: URL) throws -> FixedInstanceLease? {
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(parent) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0, parentInfo.st_uid == geteuid(),
              parentInfo.st_mode & 0o022 == 0 else {
            throw CocoaError(.fileWriteNoPermission)
        }

        let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var file = openat(parent, name, flags | O_CREAT | O_EXCL, 0o600)
        if file < 0, errno == EEXIST {
            file = openat(parent, name, flags)
        }
        guard file >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        var acquired = false
        defer { if !acquired { close(file) } }
        var saved = stat(), entry = stat()
        guard fstat(file, &saved) == 0, saved.st_mode & S_IFMT == S_IFREG,
              saved.st_uid == geteuid(), saved.st_mode & 0o777 == 0o600,
              saved.st_nlink == 1 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { return nil }
            throw CocoaError(.fileLocking)
        }
        guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              saved.st_dev == entry.st_dev, saved.st_ino == entry.st_ino else {
            throw CocoaError(.fileLocking)
        }
        // Keep the file in place even on shutdown. The kernel releases its lock
        // on close or process exit, so a later process uses the same inode.
        acquired = true
        return FixedInstanceLease(descriptor: file)
    }
}
