//
//  KindleCredentials.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — keychain storage of the SMTP (app-specific) password. The item is
//  readable after the first unlock so queued sends can continue in the background, and never
//  leaves the device (no iCloud keychain sync, not included in backups restored elsewhere).
//

import Foundation
import Security

struct KeychainStore: Sendable {
    let service: String

    enum KeychainError: Error, Equatable {
        case unexpectedStatus(OSStatus)
    }

    private func query(account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
    }

    func string(for account: String) -> String? {
        var query = query(account: account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(bytes: data, encoding: .utf8)
    }

    func set(_ value: String, for account: String) throws {
        let data = Data(value.utf8)
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query(account: account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account: account)
            item.merge(attributes) { $1 }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    func remove(_ account: String) throws {
        let status = SecItemDelete(query(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.unexpectedStatus(status) }
    }
}

enum KindleCredentials {
    static let store = KeychainStore(service: (Bundle.main.bundleIdentifier ?? "app.aidoku.Aidoku") + ".kindle.smtp")
    private static let account = "smtp-password"

    static var password: String? {
        store.string(for: account).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func setPassword(_ password: String?) throws {
        // app passwords are often copied with the spaces Google shows between the groups
        let trimmed = password?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try store.remove(account)
        } else {
            try store.set(trimmed, for: account)
        }
    }
}
