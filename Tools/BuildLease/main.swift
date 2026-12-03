import Darwin

// Build-time only. The retained open-file description is shared with every child,
// so publication, EXIT rollback and cleanup finish before the lease is released.
let lockFD: Int32 = 198
let parentFD: Int32 = 199
let lockName = ".CodexUsageIconSwitch.lock"

func reject(_ message: String) -> Never {
    message.withCString { fputs($0, stderr) }
    fputs("\n", stderr)
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2, arguments[0] == "--acquire" || arguments[0] == "--verify",
      arguments[0] != "--verify" || arguments.count == 2,
      let resolved = realpath(arguments[1], nil) else {
    reject("Invalid build lease request.")
}
let root = String(cString: resolved)
free(resolved)
let parentPath = root + "/dist"

func anchored(parent: Int32, lock: Int32) -> Bool {
    var parentInfo = stat(), parentEntry = stat(), lockInfo = stat(), lockEntry = stat()
    return fstat(parent, &parentInfo) == 0 && lstat(parentPath, &parentEntry) == 0 &&
        parentInfo.st_mode & S_IFMT == S_IFDIR && parentInfo.st_uid == geteuid() &&
        parentInfo.st_mode & 0o022 == 0 && parentEntry.st_mode & S_IFMT == S_IFDIR &&
        parentEntry.st_dev == parentInfo.st_dev && parentEntry.st_ino == parentInfo.st_ino &&
        fstat(lock, &lockInfo) == 0 && lockInfo.st_mode & S_IFMT == S_IFREG &&
        lockInfo.st_uid == geteuid() && lockInfo.st_nlink == 1 && lockInfo.st_mode & 0o777 == 0o600 &&
        fcntl(lock, F_GETFL) & O_ACCMODE == O_RDWR &&
        fstatat(parent, lockName, &lockEntry, AT_SYMLINK_NOFOLLOW) == 0 &&
        lockEntry.st_mode & S_IFMT == S_IFREG &&
        lockEntry.st_dev == lockInfo.st_dev && lockEntry.st_ino == lockInfo.st_ino
}

if arguments[0] == "--verify" {
    guard anchored(parent: parentFD, lock: lockFD), flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
        reject("Invalid inherited build lease; no package was published.")
    }
    // Never LOCK_UN: these descriptors share the builder's open-file description.
    exit(0)
}

let parent = open(parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
guard parent >= 0 else { reject("Cannot open the package directory for the build lease.") }
let lock = openat(parent, lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
guard lock >= 0, anchored(parent: parent, lock: lock) else {
    reject("Unsafe application icon-change lock; no package was published.")
}
guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
    reject("An application icon change or another build is in progress. Wait for it to finish, then rerun ./build-app.sh. No package was changed.")
}
guard dup2(lock, lockFD) >= 0, dup2(parent, parentFD) >= 0,
      fcntl(lockFD, F_SETFD, 0) == 0, fcntl(parentFD, F_SETFD, 0) == 0,
      setenv("CODEX_USAGE_BUILD_LEASE", "inherited", 1) == 0 else {
    reject("Cannot retain the build lease; no package was published.")
}
let command = ["/bin/bash", root + "/build-app.sh"] + arguments.dropFirst(2)
var argv = command.map { $0.withCString { strdup($0) } } + [nil]
argv.withUnsafeMutableBufferPointer { _ = execv("/bin/bash", $0.baseAddress) }
argv.forEach { free($0) }
reject("Cannot start the leased builder; no package was published.")
