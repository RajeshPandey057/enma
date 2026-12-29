import CryptoKit
import Foundation
import Security

public enum VaultError: Error { case keychain(OSStatus), badKey }

/// AES-GCM sealing. The file name is authenticated too, so files cannot be swapped around.
public struct Vault: Sendable {
    let key: SymmetricKey
    public init(key: SymmetricKey) { self.key = key }

    func seal(_ data: Data, name: String) throws -> Data {
        try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8)).combined!
    }
    func open(_ data: Data, name: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(name.utf8))
    }

    /// `earlier` is the name an older version kept the key under. That key is copied, never replaced by a new one.
    public static func fromKeychain(service: String, earlier: String? = nil) throws -> Vault {
        if let found = try storedKey(service) { return Vault(key: found) }
        let key = try earlier.flatMap(storedKey) ?? SymmetricKey(size: .bits256)
        let add = SecItemAdd(entry(service).merging([
            kSecValueData as String: key.withUnsafeBytes { Data($0) },
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]) { $1 } as CFDictionary, nil)
        guard add == errSecSuccess else { throw VaultError.keychain(add) }
        return Vault(key: key)
    }

    private static func entry(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "history-key"]
    }

    /// Nothing only when the key is missing. Any other error could mean a locked keychain,
    /// and a new key would make the existing history unreadable.
    private static func storedKey(_ service: String) throws -> SymmetricKey? {
        var out: CFTypeRef?
        let status = SecItemCopyMatching(entry(service).merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        guard let data = out as? Data, data.count == 32 else { throw VaultError.badKey }
        return SymmetricKey(data: data)
    }
}
