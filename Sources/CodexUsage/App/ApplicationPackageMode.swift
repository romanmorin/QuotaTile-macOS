import Foundation
import IconSwitching

enum ApplicationPackageMode {
    case iconSwitching
    case fixedIcon

    init(bundle: Bundle) {
        // Read the sealed, unlocalized value. Older packages use the existing path.
        self = bundle.infoDictionary?["QuotaTilePackageMode"] as? String == "fixed-icon"
            ? .fixedIcon : .iconSwitching
    }

    func acquireIconLease(for bundle: Bundle) throws -> IconSwitchLease? {
        guard self == .iconSwitching, bundle.bundleIdentifier == "local.personal.CodexUsage" else {
            return nil
        }
        return try IconSwitchLease.acquire(appURL: bundle.bundleURL)
    }
}
