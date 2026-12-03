import Foundation
import Security

public struct IconPackageMetadata: Sendable {
    public let choice: ApplicationIconChoice
    public let version: String
    public let build: String
    public var variantDirectory: String { version + "-" + build }
}

public enum IconPackageValidator {
    public static func metadata(at app: URL) throws -> IconPackageMetadata {
        let dictionary = try plist(app)
        guard dictionary["CFBundleIdentifier"] as? String == "local.personal.CodexUsage",
              dictionary["CFBundleExecutable"] as? String == "CodexUsage",
              dictionary["LSUIElement"] as? Bool == true,
              let icon = dictionary["CFBundleIconFile"] as? String,
              let choice = ApplicationIconChoice.allCases.first(where: { $0.resource == icon }),
              let version = dictionary["CFBundleShortVersionString"] as? String,
              let build = dictionary["CFBundleVersion"] as? String,
              [version, build].allSatisfy({ !$0.isEmpty && $0.count <= 64 && $0 != "." && $0 != ".." && $0.utf8.allSatisfy { (48...57).contains($0) || $0 == 46 } }) else {
            throw IconSwitchError.invalidPackage
        }
        return IconPackageMetadata(choice: choice, version: version, build: build)
    }
    static func plist(_ app: URL) throws -> [String: Any] {
        let data = try IconFiles.readFile(in: app, path: "Contents/Info.plist", maximum: 64 * 1024)
        guard data.count < 64 * 1024,
              let result = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw IconSwitchError.invalidPackage
        }
        return result
    }
    struct SigningPolicy: Equatable {
        let identifier: String
        let flags: UInt32
        let requirements: Data
        let entitlements: Data
        let certificates: [Data]
        let team: String?
        let runtime: UInt32
    }
    static func signature(_ url: URL, identifier: String) throws -> SigningPolicy {
        _ = try IconFiles.attributes(url)
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { throw IconSwitchError.signatureInvalid }
        var raw: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation), &raw) == errSecSuccess,
              let values = raw as? [String: Any], values[kSecCodeInfoIdentifier as String] as? String == identifier,
              let number = values[kSecCodeInfoFlags as String] as? NSNumber,
              number.uint32Value & 0x10000 != 0,
              (values[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]).isEmpty else {
            throw IconSwitchError.signatureInvalid
        }
        return SigningPolicy(identifier: identifier, flags: number.uint32Value,
            requirements: values[kSecCodeInfoRequirementData as String] as? Data ?? Data(),
            entitlements: values[kSecCodeInfoEntitlements as String] as? Data ?? Data(),
            certificates: (values[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data },
            team: values[kSecCodeInfoTeamIdentifier as String] as? String,
            runtime: (values[kSecCodeInfoRuntimeVersion as String] as? NSNumber)?.uint32Value ?? 0)
    }
    struct Entry: Equatable {
        let kind: mode_t
        let permissions: mode_t
        let hash: String?
        var inventory: String { "\(kind):\(permissions):\(hash ?? "-")" }
    }
    static func tree(_ root: URL) throws -> [String: Entry] {
        let rootInfo = try IconFiles.attributes(root)
        guard rootInfo.st_mode & S_IFMT == S_IFDIR else { throw IconSwitchError.invalidPackage }
        var result: [String: Entry] = [".": Entry(kind: S_IFDIR, permissions: rootInfo.st_mode & 0o7777, hash: nil)]
        var bytes: Int64 = 0
        func visit(_ directory: URL, prefix: String, depth: Int) throws {
            guard depth <= 64 else { throw IconSwitchError.invalidPackage }
            let directoryMode = try IconFiles.attributes(directory).st_mode
            guard directoryMode & S_IRUSR != 0, directoryMode & S_IXUSR != 0 else { throw IconSwitchError.invalidPackage }
            for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                let relative = prefix + file.lastPathComponent
                guard !relative.isEmpty, result.count < 4096 else { throw IconSwitchError.invalidPackage }
                let value = try IconFiles.attributes(file)
                switch value.st_mode & S_IFMT {
                case S_IFDIR:
                    result[relative] = Entry(kind: S_IFDIR, permissions: value.st_mode & 0o7777, hash: nil)
                    try visit(file, prefix: relative + "/", depth: depth + 1)
                case S_IFREG:
                    guard value.st_nlink == 1, value.st_size >= 0, value.st_size <= 128 * 1024 * 1024 else { throw IconSwitchError.invalidPackage }
                    bytes += value.st_size
                    guard bytes <= 256 * 1024 * 1024 else { throw IconSwitchError.invalidPackage }
                    result[relative] = Entry(kind: S_IFREG, permissions: value.st_mode & 0o7777,
                        hash: IconFiles.hash(try IconFiles.readFile(in: root, path: relative)))
                default: throw IconSwitchError.invalidPackage
                }
            }
        }
        try visit(root, prefix: "", depth: 0)
        return result
    }
    public static func digest(at app: URL) throws -> String {
        let entries = try tree(app)
        return IconFiles.hash(Data(entries.keys.sorted().map { $0 + "\u{0}" + (entries[$0]?.inventory ?? "") + "\n" }.joined().utf8))
    }
    public static func validate(current: URL, candidate: URL) throws {
        for app in [current, candidate] {
            try IconFiles.executable(app.appendingPathComponent("Contents/MacOS/CodexUsage"))
            try IconFiles.executable(app.appendingPathComponent(IconFiles.helperPath))
        }
        let first = try metadata(at: current), second = try metadata(at: candidate)
        guard first.version == second.version, first.build == second.build else { throw IconSwitchError.differentBuild }
        let firstPolicy = try signature(current, identifier: "local.personal.CodexUsage")
        let secondPolicy = try signature(candidate, identifier: "local.personal.CodexUsage")
        guard firstPolicy == secondPolicy else { throw IconSwitchError.signatureInvalid }
        var oldPlist = try plist(current), newPlist = try plist(candidate)
        oldPlist.removeValue(forKey: "CFBundleIconFile"); newPlist.removeValue(forKey: "CFBundleIconFile")
        guard NSDictionary(dictionary: oldPlist).isEqual(to: newPlist) else { throw IconSwitchError.differentBuild }
        let oldTree = try tree(current), newTree = try tree(candidate)
        guard Set(oldTree.keys) == Set(newTree.keys) else { throw IconSwitchError.unexpectedFiles }
        for key in oldTree.keys {
            guard oldTree[key]?.kind == newTree[key]?.kind,
                  oldTree[key]?.permissions == newTree[key]?.permissions else { throw IconSwitchError.unexpectedFiles }
            if key != "Contents/Info.plist" && key != "Contents/MacOS/CodexUsage" {
                guard oldTree[key]?.hash == newTree[key]?.hash else { throw IconSwitchError.unexpectedFiles }
            }
        }
        for choice in ApplicationIconChoice.allCases {
            guard oldTree["Contents/Resources/" + choice.resource + ".icns"]?.hash == choice.digest,
                  newTree["Contents/Resources/" + choice.resource + ".icns"]?.hash == choice.digest,
                  oldTree["Contents/Resources/" + choice.resource + ".png"] != nil else { throw IconSwitchError.invalidPackage }
        }
        _ = try signature(current.appendingPathComponent(IconFiles.helperPath), identifier: "local.personal.CodexUsage.IconHelper")
        _ = try signature(candidate.appendingPathComponent(IconFiles.helperPath), identifier: "local.personal.CodexUsage.IconHelper")
        let oldCode = try IconFiles.readFile(in: current, path: "Contents/MacOS/CodexUsage")
        let newCode = try IconFiles.readFile(in: candidate, path: "Contents/MacOS/CodexUsage")
        guard try normalizedExecutable(oldCode) == normalizedExecutable(newCode) else { throw IconSwitchError.differentExecutable }
    }
    static func normalizedExecutable(_ data: Data) throws -> Data {
        func word(_ offset: Int, big: Bool = false) throws -> UInt32 {
            guard offset >= 0, offset <= data.count - 4 else { throw IconSwitchError.differentExecutable }
            let b = Array(data[offset..<offset + 4])
            return big ? UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]) :
                UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
        }
        guard data.count >= 32, try word(0) == 0xfeedfacf, try word(12) == 2 else { throw IconSwitchError.differentExecutable }
        let count = Int(try word(16)), end = 32 + Int(try word(20))
        guard count > 0, count <= 4096, end <= data.count else { throw IconSwitchError.differentExecutable }
        var position = 32, signature: (command: Int, offset: Int, length: Int)?
        for _ in 0..<count {
            let command = try word(position), size = Int(try word(position + 4))
            guard size >= 8, size % 8 == 0, position <= end - size else { throw IconSwitchError.differentExecutable }
            if command == 0x1d {
                guard signature == nil, size == 16 else { throw IconSwitchError.differentExecutable }
                signature = (position, Int(try word(position + 8)), Int(try word(position + 12)))
            }
            position += size
        }
        guard position == end, let signature, signature.offset >= end, signature.length >= 12,
              signature.offset <= data.count, signature.length == data.count - signature.offset,
              try word(signature.offset, big: true) == 0xfade0cc0,
              Int(try word(signature.offset + 4, big: true)) >= 12,
              Int(try word(signature.offset + 4, big: true)) <= signature.length else { throw IconSwitchError.differentExecutable }
        var result = Data(data.prefix(signature.offset))
        result.replaceSubrange(signature.command + 12..<signature.command + 16, with: [0, 0, 0, 0])
        return result
    }
}
