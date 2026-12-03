import Darwin

func reject(_ message: String) -> Never {
    fputs(message + "\n", stderr)
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 2, arguments[1].hasPrefix(".fixed-stage."),
      !arguments[1].contains("/") else {
    reject("Invalid fixed package staging directory.")
}
let parent = open(".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
guard parent >= 0 else { reject("Cannot open the fixed package output parent.") }
var parentInfo = stat(), stageInfo = stat()
guard fstat(parent, &parentInfo) == 0, parentInfo.st_uid == geteuid(),
      parentInfo.st_mode & 0o022 == 0,
      fstatat(parent, arguments[1], &stageInfo, AT_SYMLINK_NOFOLLOW) == 0,
      stageInfo.st_mode & S_IFMT == S_IFDIR, stageInfo.st_uid == geteuid(),
      stageInfo.st_mode & 0o777 == 0o700 else {
    reject("Unsafe fixed package output or staging directory.")
}

// No check-then-move or in-place replacement. Reject any competing path.
if renameatx_np(parent, arguments[1], parent, "dist-fixed", UInt32(RENAME_EXCL)) != 0 {
    if errno == EEXIST { reject("Fixed output already exists: dist-fixed") }
    reject("Cannot publish fixed package to dist-fixed.")
}
