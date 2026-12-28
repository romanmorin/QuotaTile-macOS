import Foundation

// Presentation eligibility only. It never owns usage data or schedules reads.
struct TouchBarSession {
    enum Foreground: Equatable { case host(Int32), utility, other, inactive }
    enum Action: Equatable { case none, present, dismiss }
    private(set) var consumedHost: Int32?
    private(set) var requested = false
    private(set) var enabled = false
    private(set) var automatic = false

    mutating func configure(enabled: Bool, automatic: Bool) -> Action {
        guard self.enabled != enabled || self.automatic != automatic else { return .none }
        self.enabled = enabled
        self.automatic = automatic
        consumedHost = nil
        let wasRequested = requested
        requested = false
        // A newly eligible controller samples the current foreground. Never
        // remember a host observed before, or while, presentation was off.
        return wasRequested ? .dismiss : .none
    }

    mutating func activate(_ value: Foreground) -> Action {
        guard enabled, automatic else { return .none }
        switch value {
        case .host(let pid):
            guard consumedHost != pid else { return .none }
            consumedHost = pid // Consume even an unsuccessful presentation attempt.
            requested = true
            return .present
        case .utility:
            let action: Action = requested ? .dismiss : .none
            requested = false
            return action // Preserve the consumed host until another app becomes active.
        case .other, .inactive:
            let action: Action = requested ? .dismiss : .none
            consumedHost = nil
            requested = false
            return action
        }
    }

    mutating func presentationEnded() { requested = false }
    mutating func terminated(_ pid: Int32) -> Action {
        guard consumedHost == pid else { return .none }
        return activate(.inactive)
    }
}
