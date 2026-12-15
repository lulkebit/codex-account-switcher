import Foundation
import Testing
@testable import SwitcherCore

struct ConfigurationTests {
    @Test(arguments: [
        " \tcli_auth_credentials_store \t= \"keyring\" # warning",
        "'cli_auth_credentials_store' = 'auto'",
        "\"cli_auth_credentials_store\" = \"ephemeral\"",
        "\u{FEFF}cli_auth_credentials_store = \"keyring\"",
        #""cli_\u0061uth_credentials_store" = "keyring""#,
        #""cli_\U00000061uth_credentials_store" = "keyring""#
    ])
    func rejectsNonFileModeDespiteFormatting(_ config: String) {
        #expect(throws: AuthStoreError.unsupportedCredentialStore) {
            try AuthConfiguration.check(Data(config.utf8))
        }
    }

    @Test func ignoresSettingTextInsideStringsAndComments() throws {
        let config = ##"""
            # cli_auth_credentials_store = "auto"
             'cli_auth_credentials_store' = "file"  # the only setting
            instructions = """
            cli_auth_credentials_store = "ephemeral"
            """
            literal = '''
            cli_auth_credentials_store = "keyring"
            '''
            [projects."/a/synthetic project"]
            trust_level = "trusted"
            """##
        try AuthConfiguration.check(Data(config.utf8))
    }
}
