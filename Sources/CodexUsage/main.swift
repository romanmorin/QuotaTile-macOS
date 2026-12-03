import AppKit

import Foundation
import CodexCore
import IconSwitching
if CommandLine.arguments.contains("--check-resources") {
    let validTranslations = LocalizationResourceValidation.isValid(table: Localizer.translations)
    let validManifest = LocalizationResourceValidation.isValid(manifest: Bundle.main.infoDictionary ?? [:])
    let validIcon = AppInfo.validApplicationIcon()
    let valid = validTranslations && validManifest && validIcon
    print("\(AppInfo.display) — bundled localization tables, formats, declarations and application icon: \(valid ? "PASS" : "FAIL")")
    exit(valid ? 0 : 1)
}
else if CommandLine.arguments.contains("--self-test") {
    do {
        let snapshot = try AppServerClient.fetchBlocking()
        print("Codex: \(snapshot.executable)\nVersion: \(snapshot.version)\nAccount type: \(DiagnosticSanitizer.identifier(snapshot.account.type))\nPlan: \(DiagnosticSanitizer.identifier(snapshot.plan))\nBuckets: \(snapshot.usage.buckets.count)\nRead-only protocol and parsing: PASS")
        for (index, bucket) in snapshot.usage.buckets.enumerated() {
            let values = bucket.value.windows.map { window in
                window.remaining.map { "\(Int($0.rounded()))% remaining" } ?? "unavailable"
            }.joined(separator: " · ")
            print("Bucket \(index + 1): \(values.isEmpty ? "no windows" : values)")
        }
    } catch { print("Self-test: FAIL — \(error.localizedDescription)"); exit(1) }
}
else {
    let mode = ApplicationPackageMode(bundle: .main)
    let fixedLease: FixedInstanceLease?
    if mode == .fixedIcon {
        do {
            guard let lease = try FixedInstanceLease.acquire() else { exit(0) }
            fixedLease = lease
        } catch {
            print("QuotaTile could not acquire its startup lock.")
            exit(2)
        }
    } else {
        fixedLease = nil
    }
    let iconLease: IconSwitchLease?
    do { iconLease = try mode.acquireIconLease(for: .main) }
    catch {
        print("QuotaTile could not start. Close another instance and use a writable app location.")
        exit(2)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate(packageMode: mode, iconLease: iconLease)
    app.delegate = delegate
    app.run()
    withExtendedLifetime((delegate, fixedLease)) {}
}
