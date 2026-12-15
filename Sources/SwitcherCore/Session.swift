import Foundation

public enum SessionError: Error, Equatable, Sendable {
    case invalidDocument
    case unsupportedAuthentication
    case invalidToken
    case missingIdentity
    case conflictingIdentity
}

public struct Session: Sendable {
    static let maximumDocumentSize = 2 * 1024 * 1024

    public let data: Data
    public let id: String
    public let email: String
    public let plan: String?

    public init(data: Data) throws {
        guard data.count <= Self.maximumDocumentSize, String(data: data, encoding: .utf8) != nil,
              let document = Self.jsonObject(data) else {
            throw SessionError.invalidDocument
        }
        let otherCredentials = ["OPENAI_API_KEY", "agent_identity", "personal_access_token",
                                "bedrock_api_key", "bedrock_access_keys"]
        guard (Self.isAbsent(document["auth_mode"]) || document["auth_mode"] as? String == "chatgpt"),
              otherCredentials.allSatisfy({ Self.isAbsent(document[$0]) }),
              Self.isAbsent(document["other_sessions"])
                  || (document["other_sessions"] as? [Any])?.isEmpty == true else {
            throw SessionError.unsupportedAuthentication
        }
        guard let tokens = document["tokens"] as? [String: Any],
              let idToken = Self.nonemptyString(tokens["id_token"]),
              Self.nonemptyString(tokens["access_token"]) != nil,
              Self.nonemptyString(tokens["refresh_token"]) != nil else {
            throw SessionError.invalidToken
        }
        let claims = try Self.parseClaims(idToken)
        guard let auth = claims["https://api.openai.com/auth"] as? [String: Any],
              let user = Self.nonemptyString(Self.isAbsent(auth["chatgpt_user_id"])
                  ? auth["user_id"] : auth["chatgpt_user_id"]),
              let account = Self.nonemptyString(tokens["account_id"]),
              let email = Self.nonemptyString(
                  Self.isAbsent(claims["email"])
                      ? (claims["https://api.openai.com/profile"] as? [String: Any])?["email"]
                      : claims["email"]
              ) else {
            throw SessionError.missingIdentity
        }
        if !Self.isAbsent(auth["chatgpt_account_id"]),
           (auth["chatgpt_account_id"] as? String) != account {
            throw SessionError.conflictingIdentity
        }

        self.data = data
        id = "\(user.utf8.count):\(user)\(account)"
        self.email = email
        plan = Self.nonemptyString(auth["chatgpt_plan_type"])
    }

    private static func isAbsent(_ value: Any?) -> Bool {
        value == nil || value is NSNull
    }

    private static func nonemptyString(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty,
              string.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { return nil }
        return string
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // Claims are for local display and grouping. Codex authenticates the unchanged document.
    private static func parseClaims(_ jwt: String) throws -> [String: Any] {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0)
                    || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
        }) else { throw SessionError.invalidToken }

        var payload = parts[1].replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.utf8.count % 4) % 4)
        guard let bytes = Data(base64Encoded: payload),
              let claims = jsonObject(bytes) else {
            throw SessionError.invalidToken
        }
        return claims
    }
}

public protocol SessionVault: Sendable {
    func all() throws -> [Session]
    func save(_ session: Session) throws
    func remove(id: String) throws
}
