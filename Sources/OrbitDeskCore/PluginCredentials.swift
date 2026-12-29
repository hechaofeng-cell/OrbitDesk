import Foundation
import Security

enum PluginCredentials {
    private static func query(_ id: UUID, _ endpoint: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.orbitdesk.macagent.plugin",
         kSecAttrAccount as String: id.uuidString + "|" + endpoint]
    }

    static func store(_ secret: String, endpoint: String) throws -> UUID {
        let id = UUID()
        var item = query(id, endpoint)
        item[kSecValueData as String] = Data(secret.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw CoreError("无法写入钥匙串，原插件配置已保留。")
        }
        return id
    }

    static func read(_ id: UUID, endpoint: String) throws -> String {
        var item = query(id, endpoint)
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw CoreError("无法读取此服务的钥匙串密钥，请重新设置。")
        }
        return value
    }

    static func remove(_ id: UUID, endpoint: String) {
        SecItemDelete(query(id, endpoint) as CFDictionary)
    }
}
