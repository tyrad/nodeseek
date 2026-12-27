import Foundation
import Security

nonisolated protocol ProbeCredentialStoring: Sendable {
    func apiKey(for instance: ProbeInstance) throws -> String?
    func setAPIKey(_ key: String?, for instance: ProbeInstance) throws
    func removeAPIKey(instanceID: UUID) throws
}

/// 只把探针凭据放到 App 与小组件共有的 Keychain 访问组。
nonisolated struct ProbeKeychain: ProbeCredentialStoring {
    static let shared = ProbeKeychain()

    private struct Credential: Codable {
        let baseURL: URL
        let apiKey: String
        let adapterID: String?
        let configurationID: UUID?
    }

    func apiKey(for instance: ProbeInstance) throws -> String? {
        guard ProbeSharedStorage.isAvailable else { return nil }
        var query = itemQuery(instance.id)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let credential = try? JSONDecoder().decode(Credential.self, from: data) else {
            throw ProbeFetchError.credentialUnavailable
        }
        // 同一实例更换面板地址时，旧地址的 Key 不能发给新站点。
        guard credential.baseURL == instance.baseURL,
              (credential.adapterID ?? "komari") == instance.adapterID,
              credential.configurationID == instance.configurationID else { return nil }
        return credential.apiKey
    }

    func setAPIKey(_ key: String?, for instance: ProbeInstance) throws {
        guard let key, !key.isEmpty else {
            try removeAPIKey(instanceID: instance.id)
            return
        }
        guard ProbeSharedStorage.isAvailable else { throw ProbeFetchError.credentialUnavailable }
        let data = try JSONEncoder().encode(Credential(
            baseURL: instance.baseURL, apiKey: key, adapterID: instance.adapterID, configurationID: instance.configurationID
        ))
        let query = itemQuery(instance.id)
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw ProbeFetchError.credentialUnavailable }

        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        if addStatus == errSecSuccess { return }
        if addStatus == errSecDuplicateItem,
           SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess { return }
        throw ProbeFetchError.credentialUnavailable
    }

    func removeAPIKey(instanceID: UUID) throws {
        guard ProbeSharedStorage.isAvailable else { return }
        let status = SecItemDelete(itemQuery(instanceID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ProbeFetchError.credentialUnavailable
        }
    }

    private func itemQuery(_ instanceID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.mistj.nodeseek.probe.api-key",
            kSecAttrAccount as String: instanceID.uuidString,
            // iOS 的 App Group 标识可直接作为 Keychain 访问组。
            kSecAttrAccessGroup as String: ProbeSharedStorage.appGroupID,
        ]
    }
}
