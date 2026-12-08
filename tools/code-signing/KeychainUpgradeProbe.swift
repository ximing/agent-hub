// Isolated OS integration probe. Never reads real Agent Hub credentials.
import Foundation
import Security

// File-based Keychain ignores some SecItem UI flags; enforce process-wide no-UI.
let interactionStatus = SecKeychainSetUserInteractionAllowed(false)
guard interactionStatus == errSecSuccess else { exit(2) }

let service = CommandLine.arguments[1]
let action = CommandLine.arguments[2]
let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: service, kSecAttrAccount as String: "upgrade-probe",
    kSecUseDataProtectionKeychain as String: false,
    kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
let expected = Data("agenthub-non-secret-upgrade-test".utf8)
var query = base
var status: OSStatus = errSecParam
switch action {
case "write":
    query[kSecValueData as String] = expected
    status = SecItemAdd(query as CFDictionary, nil)
case "read":
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    var result: CFTypeRef?
    status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecSuccess && (result as? Data) != expected { status = errSecDecode }
case "delete":
    status = SecItemDelete(query as CFDictionary)
default: break
}
print("keychain-\(action): \(status)")
exit(status == errSecSuccess ? 0 : 1)
