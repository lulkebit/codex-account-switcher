import Foundation

enum AuthConfiguration {
    // Recognize this setting without interpreting unrelated TOML values. Lex strings and comments
    // so text in prompts and other multiline values is never mistaken for a setting.
    private static let tokenPattern = ##"""
        (?mx)
          ^[\t\x20]* (?<key>[a-zA-Z0-9_-]+ | "(?:[^"\\\r\n]|\\[^\r\n])*" | '[^'\r\n]*') [\t\x20]* (?<separator>[.=])
        | (?s:"""(?:\\.|[^"\\]|"{1,2}(?!"))*"{3,5})
        | (?s:'''(?:[^']|'{1,2}(?!'))*'{3,5})
        | "(?:[^"\\\r\n]|\\[^\r\n])*"
        | '[^'\r\n]*'
        | \#[^\r\n]*
        """##

    static func check(_ data: Data) throws {
        guard var config = String(data: data, encoding: .utf8) else {
            throw AuthStoreError.invalidConfiguration
        }
        if config.first == "\u{FEFF}" { config.removeFirst() }
        let tokens = try NSRegularExpression(pattern: tokenPattern)
        let mode = "cli_auth_credentials_store"
        var found = false
        for token in tokens.matches(in: config, range: NSRange(config.startIndex..., in: config)) {
            guard let keyRange = Range(token.range(withName: "key"), in: config),
                  let separator = Range(token.range(withName: "separator"), in: config)
            else { continue }
            let key = config[keyRange]
            let decoded: String
            switch key.first {
            case "'":
                decoded = String(key.dropFirst().dropLast())
            case "\"":
                // Normalize alternate TOML escapes for ASCII characters before decoding.
                let normalized = key
                    .replacingOccurrences(of: #"\\U0000([0-9A-Fa-f]{4})"#,
                                          with: #"\\u$1"#, options: .regularExpression)
                    .replacingOccurrences(of: #"\\x([0-9A-Fa-f]{2})"#,
                                          with: #"\\u00$1"#, options: .regularExpression)
                guard let string = try? JSONDecoder().decode(String.self, from: Data(normalized.utf8))
                else { continue }
                decoded = string
            default:
                decoded = String(key)
            }
            guard decoded == mode else { continue }
            guard !found, config[separator] == "=" else { throw AuthStoreError.invalidConfiguration }
            found = true
            let line = config[separator.upperBound...].prefix(while: { !$0.isNewline })
            let value = line.prefix(while: { $0 != "#" }).trimmingCharacters(in: .whitespaces)
            guard value == "\"file\"" || value == "'file'" else {
                throw AuthStoreError.unsupportedCredentialStore
            }
        }
    }
}
