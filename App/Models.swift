import Foundation
import Security

struct Movie: Identifiable, Codable {
    var id = UUID()
    var title: String
    var source: String
    var addedAt = Date()
    var isInLibrary: Bool? = nil
    var accent: Int = 0
}
struct DownloadTask: Identifiable, Codable {
    let id: String
    let title: String
    let status: String
    let progress: Double
}
struct SearchResult: Identifiable, Codable {
    let id: String
    let title: String
    let quality: String
    let size: String
    let provider: String
}
struct AppSettings: Codable {
    var embyURL = ""
    var embyUserID = ""
    var gatewayURL = ""
    var allowInsecureHTTP = false
}
enum AppError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(text) = self { return text }; return nil }
}
enum KeychainStore {
    private static let service = "best.liu.yingdai.credentials"
    static func read(_ key: String) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: key,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }
    static func write(_ value: String, for key: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: key]
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecItemNotFound {
            let result = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            guard result == errSecSuccess else { throw AppError.message("无法保存凭据（\(result)）") }
        } else if update != errSecSuccess { throw AppError.message("无法更新凭据（\(update)）") }
    }
}
