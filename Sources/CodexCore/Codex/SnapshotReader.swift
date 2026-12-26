import Foundation

// Bracket usage with metadata reads. Email and user ID stay out of the snapshot.
enum SnapshotReader {
    static func read(executable: String, version: String,
                     generation: () -> UInt64 = { 0 },
                     finishRead: () throws -> Void = {},
                     verifiedAt: () throws -> ContinuousClock.Instant = { .now },
                     request: (Int, String, [String: Any]) throws -> Data) throws -> Snapshot {
        var nextID = 2
        func read(_ method: String, _ params: [String: Any]) throws -> Data {
            defer { nextID += 1 }
            return try request(nextID, method, params)
        }
        // Startup synchronization and later account changes both invalidate an
        // attempt. Never authorize from notification payloads or reuse its data.
        for _ in 0..<3 {
            try Task.checkCancellation()
            let initialGeneration = generation()
            let before = try read("account/read", ["refreshToken": false])
            guard generation() == initialGeneration else { continue }
            let metadata = try RPC.decode(AccountResponse.self, data: before)
            guard let account = metadata.account else { throw ClientError.signedOut }
            guard account.type == "chatgpt" else { throw ClientError.apiKey }
            let usageData = try read("account/rateLimits/read", [:])
            guard generation() == initialGeneration else { continue }
            let usage = try RPC.decode(UsageResponse.self, data: usageData)
            let after = try read("account/read", ["refreshToken": false])
            try finishRead()
            guard generation() == initialGeneration else { continue }
            guard try accountData(before) == accountData(after) else { throw ClientError.accountChanged }
            if let accountPlan = account.planType, let usagePlan = usage.main?.planType,
               accountPlan != usagePlan { throw ClientError.accountChanged }
            // Check the deadline after verification and use that same instant for expiry.
            return Snapshot(account: account, usage: usage, fetchedAt: Date(), acquiredAt: try verifiedAt(),
                            executable: executable, version: version)
        }
        throw ClientError.accountChanged
    }
    private static func accountData(_ data: Data) throws -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = object["account"] else { throw ClientError.malformed }
        if account is NSNull { return Data("null".utf8) }
        guard let fields = account as? [String: Any] else { throw ClientError.malformed }
        // Additive fields may change independently (e.g. server timestamps).
        // Compare only the currently documented identity and plan fields.
        var comparable = Dictionary(uniqueKeysWithValues: ["type", "planType", "email"].map { ($0, fields[$0] ?? NSNull()) })
        if let raw = object["userId"], !(raw is NSNull) {
            guard let userID = raw as? String, !userID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ClientError.malformed
            }
            // Compare the original ID bytes. Missing and null both omit this key.
            comparable["userId"] = userID
        }
        return try JSONSerialization.data(withJSONObject: comparable, options: [.sortedKeys])
    }
}
