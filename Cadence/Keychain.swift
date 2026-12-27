import Foundation
import Security

/// One secret, readable only on this device after it has been unlocked once.
struct KeychainItem {
  let service: String

  private var lookup: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service, kSecAttrAccount as String: "home",
    ]
  }

  func load() throws -> Data? {
    var query = lookup
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else { throw PlexError.keychain }
    return data
  }

  func save(_ data: Data) throws {
    let values: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemUpdate(lookup as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(lookup.merging(values) { _, new in new } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw PlexError.keychain }
  }

  func delete() throws {
    let status = SecItemDelete(lookup as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw PlexError.keychain }
  }
}
