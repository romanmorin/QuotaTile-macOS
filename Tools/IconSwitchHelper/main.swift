import AppKit
import Foundation
import Darwin
import IconSwitching

@MainActor final class LaunchCompletion {
    var status: Int32?
}

guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--request" else { exit(2) }
// A helper may exit itself at its deadline; it never terminates another application.
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { exit(2) }
var length: UInt32 = 0
_ = _NSGetExecutablePath(nil, &length)
var buffer = [CChar](repeating: 0, count: Int(length))
guard _NSGetExecutablePath(&buffer, &length) == 0 else { exit(2) }
let executable = URL(fileURLWithPath: String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)).resolvingSymlinksInPath()
do {
    let request = try IconSwitchTransaction.runHelper(requestURL: URL(fileURLWithPath: CommandLine.arguments[2]), executableURL: executable)
    // Replacement is verified and the shared lease is closed before Launch Services starts it.
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.createsNewApplicationInstance = false
    let completed = LaunchCompletion()
    try IconSwitchTransaction.recordRestartRequested(request)
    NSWorkspace.shared.openApplication(at: request.targetURL, configuration: configuration) { application, error in
        let success = application != nil && error == nil
        Task { @MainActor in completed.status = success ? 0 : 3 }
    }
    let deadline = Date().addingTimeInterval(10)
    while completed.status == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    let status = completed.status ?? 3
    try? IconSwitchTransaction.recordRestartResult(request, succeeded: status == 0)
    exit(status)
} catch { exit(2) }
