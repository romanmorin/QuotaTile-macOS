import Foundation

public struct Account: Decodable, Sendable {
    public let type: String?
    public let planType: String?
}
public struct AccountResponse: Decodable, Sendable {
    public let account: Account?
    private enum CodingKeys: String, CodingKey { case account }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.account) else { throw ClientError.malformed }
        account = try container.decodeIfPresent(Account.self, forKey: .account)
    }
}
public struct RateWindow: Decodable, Sendable {
    public let usedPercent: Double?
    public let windowDurationMins: Int?
    public let resetsAt: Double?
    public var remaining: Double? { usedPercent.flatMap { $0.isFinite && (0...100).contains($0) ? 100 - $0 : nil } }
    public var label: String {
        guard let minutes = windowDurationMins, minutes > 0 else { return "Rate limit" }
        if minutes == 10080 { return "Weekly limit" }
        return minutes % 60 == 0 ? "\(minutes / 60)-hour limit" : "\(minutes)-minute limit"
    }
    public var resetDate: Date? { resetsAt.flatMap { $0.isFinite && abs($0) < 253402300800 ? Date(timeIntervalSince1970: $0) : nil } }
}
public struct Credits: Decodable, Sendable {
    public let hasCredits: Bool?
    public let unlimited: Bool?
    public let balance: String?
    public var visible: Bool { hasCredits == true || unlimited == true }
}
public struct RateBucket: Decodable, Sendable {
    public let limitId: String?
    public let limitName: String?
    public let primary: RateWindow?
    public let secondary: RateWindow?
    public let credits: Credits?
    public let spendControlReached: Bool?
    public let planType: String?
    public let rateLimitReachedType: String?
    public var windows: [RateWindow] { [primary, secondary].compactMap { $0 } }
}
public struct ResetCredits: Decodable, Sendable { public let availableCount: Int? }
public struct UsageResponse: Decodable, Sendable {
    public let ordinaryUsageAllowed: Bool?
    public let rateLimits: RateBucket?
    public let rateLimitsByLimitId: [String: RateBucket]?
    public let rateLimitResetCredits: ResetCredits?
    public let buckets: [(id: String, value: RateBucket)]
    private enum CodingKeys: String, CodingKey { case ordinaryUsageAllowed, rateLimits, rateLimitsByLimitId, rateLimitResetCredits }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard [.rateLimits, .rateLimitsByLimitId, .rateLimitResetCredits].contains(where: container.contains) else {
            throw ClientError.malformed
        }
        ordinaryUsageAllowed = try container.decodeIfPresent(Bool.self, forKey: .ordinaryUsageAllowed)
        rateLimits = try container.decodeIfPresent(RateBucket.self, forKey: .rateLimits)
        rateLimitsByLimitId = try container.decodeIfPresent([String: RateBucket].self, forKey: .rateLimitsByLimitId)
        rateLimitResetCredits = try container.decodeIfPresent(ResetCredits.self, forKey: .rateLimitResetCredits)
        if let map = rateLimitsByLimitId, !map.isEmpty {
            buckets = map.keys.sorted { a, b in a == "codex" ? b != "codex" : (b == "codex" ? false : a < b) }.compactMap { key in map[key].map { (key, $0) } }
        } else {
            buckets = rateLimits.map { [($0.limitId ?? "main", $0)] } ?? []
        }
    }
    public var main: RateBucket? { buckets.first?.value }
    public var hasKnownUsage: Bool { buckets.contains { $0.value.windows.contains { $0.remaining != nil } } }
}
public struct Snapshot: Sendable {
    public let account: Account
    public let usage: UsageResponse
    public let fetchedAt: Date
    public let acquiredAt: ContinuousClock.Instant
    public let executable: String
    public let version: String
    public var plan: String { account.planType ?? usage.main?.planType ?? "Unknown plan" }
}
