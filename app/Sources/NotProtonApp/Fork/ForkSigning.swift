// Gives the keychain copied over from Proton-ish a "Rosetta-ish Local Signing" identity. Why: the copy holds only
// the old "Proton-ish Local Signing" certificate, and the old one must stay because an installed Proton-ish signs
// Steam with it. Install signs Steam again with the new identity; macOS then asks for Steam's privacy permissions
// once more, which Install's own reset handles. [Claude Sonnet 5.5, 2026-12-13]

import Foundation

extension LocalSigningIdentity {

    // Called from ensure() with the keychain unlocked. Does nothing when the identity is already there.
    static func addIdentityIfMissing(to keychain: URL, passwordFile: URL) throws {
        guard find(in: keychain) == nil else { return }
        let path = keychain.path(percentEncoded: false)
        let password = try String(contentsOf: passwordFile, encoding: .utf8)
        try importIdentity(into: path)
        // Same as create(): lets codesign use the key without a prompt
        try run("/usr/bin/security", ["set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", password, path])
    }
}
