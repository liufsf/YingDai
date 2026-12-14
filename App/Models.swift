import Foundation
import Security

struct Movie: Identifiable, Codable {
    var id = UUID()
    var title: String
    var source: String
    var addedAt = Date()
    var isInLibrary: Bool? = nil
    var accent: Int = 0
    var kind: MediaKind? = nil
    var tmdbID: Int? = nil
    var backdropURL: String? = nil
    var posterURL: String? = nil
}
struct DownloadTask: Identifiable, Codable {
    let id: String
    let title: String
    let status: String
    let progress: Double
    var phase: String? = nil
    var progressKnown: Bool? = nil
    var embyConfirmed: Bool? = nil
}
struct SearchResult: Identifiable, Codable {
    let id: String
    let title: String
    let quality: String
    let size: String
    let provider: String
    var panType: String? = nil
    var resolution: [String]? = nil
    var sourceTags: [String]? = nil
    var subtitleLanguages: [String]? = nil
    var unlockPoints: Double? = nil
    var sizeGiB: Double? = nil
}
enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case movie, tv
    var id: String { rawValue }
    var label: String { self == .movie ? "电影" : "剧集" }
}
struct SeasonInfo: Identifiable, Codable, Hashable {
    let number: Int
    var name: String? = nil
    var episodes: Int? = nil
    var airYear: String? = nil
    var id: Int { number }
}
struct MediaInfo: Identifiable, Codable, Hashable {
    let id: Int
    let title: String
    var originalTitle: String? = nil
    var year: String? = nil
    var overview: String? = nil
    var backdropURL: String? = nil
    var posterURL: String? = nil
    var rating: Double? = nil
    var runtime: Int? = nil
    var genres: [String]? = nil
    var kind: MediaKind? = nil
    var seasons: [SeasonInfo]? = nil
}
struct SubmissionSummary: Identifiable, Codable {
    let taskId: String
    let status: String
    let title: String
    let destination: SaveDestination
    var chargedPoints: Double? = nil
    var remoteTaskId: String? = nil
    var message: String? = nil
    var liveStatus: String? = nil
    var livePath: String? = nil
    var liveMessage: String? = nil
    var liveCheckedAt: Double? = nil
    var id: String { taskId }
}
struct GatewayCapabilities: Codable {
    let library: Bool
    let search: Bool
    let submit: Bool
    let paidUnlock: Bool
    let progress: String
    var version: String? = nil
}
struct SaveDestination: Identifiable, Codable, Hashable {
    let id: String
    let label: String
    let path: String
    static let presets: [SaveDestination] = [
        .init(id: "chinese-movies", label: "华语电影", path: "/离线/电影/华语电影"),
        .init(id: "foreign-movies", label: "外语电影", path: "/离线/电影/外语电影"),
        .init(id: "animated-movies", label: "动画电影", path: "/离线/电影/动画电影"),
        .init(id: "chinese-tv", label: "国产剧", path: "/离线/电视剧/国产剧"),
        .init(id: "western-tv", label: "欧美剧", path: "/离线/电视剧/欧美剧"),
        .init(id: "asian-tv", label: "日韩剧", path: "/离线/电视剧/日韩剧"),
        .init(id: "documentaries", label: "纪录片", path: "/离线/纪录片"),
        .init(id: "variety", label: "综艺", path: "/离线/综艺")
    ]
}
struct SubmissionQuote: Codable, Identifiable {
    let quoteId: String
    let expiresAt: Double
    let mediaID: Int
    let resourceID: String
    let title: String
    let points: Double
    let destination: SaveDestination
    let alreadyUnlocked: Bool
    var id: String { quoteId }
}
struct SubmissionReceipt: Codable, Identifiable {
    let taskId: String
    let status: String
    let title: String
    let destination: SaveDestination
    var chargedPoints: Double? = nil
    var remoteTaskId: String? = nil
    var message: String? = nil
    var liveStatus: String? = nil
    var livePath: String? = nil
    var liveMessage: String? = nil
    var liveCheckedAt: Double? = nil
    var id: String { taskId }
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
