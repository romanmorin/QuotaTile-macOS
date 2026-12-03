import Foundation
import CoreFoundation
public enum ClientError: Error, LocalizedError, Sendable {
    case accountChanged, notFound, untrusted, launch, timeout, terminated, malformed, unsupported, signedOut, apiKey, noLimits, server(Int)
    public var errorDescription: String? {
        switch self {
        case .accountChanged: "Account information changed during refresh. Refresh again after account changes finish."
        case .notFound: "Codex executable not found. Install the official Codex app."
        case .untrusted: "Installed Codex executable could not be verified."
        case .launch: "Could not launch the selected Codex executable."
        case .timeout: "Codex request timed out. Check your connection and try again."
        case .terminated: "Codex app-server terminated unexpectedly."
        case .malformed: "Codex returned an invalid response. Protocol compatibility may have changed."
        case .unsupported: "Usage information is unavailable from this version of Codex."
        case .signedOut: "Codex is not signed in."
        case .apiKey: "This account does not expose ChatGPT-plan usage. Sign in through Codex."
        case .noLimits: "No rate-limit information was returned by Codex."
        case .server(let code): "Codex reported an error (\(code)). Check sign-in and network status in Codex."
        }
    }
}
public enum RPC {
    public static func response(_ data: Data, id: Int,
                                accountUpdated: () throws -> Void = { throw ClientError.accountChanged }) throws -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ClientError.malformed }
        if object["method"] as? String == "account/updated" {
            try accountUpdated()
            return nil
        }
        // Foundation bridges JSON true to Int(1); booleans are not request IDs.
        guard let responseID = object["id"] as? NSNumber,
              CFGetTypeID(responseID) != CFBooleanGetTypeID(),
              responseID == NSNumber(value: id) else { return nil }
        if let error = object["error"] as? [String: Any] {
            let code = error["code"] as? Int ?? 0
            throw code == -32601 || code == -32602 ? ClientError.unsupported : ClientError.server(code)
        }
        guard let result = object["result"], JSONSerialization.isValidJSONObject(result) else { throw ClientError.malformed }
        return try JSONSerialization.data(withJSONObject: result)
    }
    public static func decode<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw ClientError.malformed }
    }
}
