//
//  Models.swift
//  TgChannelArchiver
//

import Foundation

// MARK: - 频道

struct Channel: Identifiable, Hashable {
    let id: Int64          // chatId
    let title: String
    let username: String?
    let isPrivate: Bool
    let memberCount: Int
    let photoLocalPath: String?

    var displayName: String { title.isEmpty ? (username.map { "@\($0)" } ?? "chat-\(id)") : title }
    var handle: String { username.map { "@\($0)" } ?? "id:\(id)" }
}

// MARK: - 消息

struct ArchivedMessage: Identifiable, Codable {
    let id: Int64              // messageId
    let chatId: Int64
    let date: Int              // unix
    let text: String
    let caption: String
    let senderName: String
    let forwardFrom: String?
    let mediaKind: String?     // photo / video / document / audio / voiceNote / animation / sticker / nil
    let mediaFileName: String?
    let mediaSize: Int64?
    let mediaMime: String?
    let isProtected: Bool      // can_be_forwarded == false
    let localFiles: [String]   // 已下载文件的相对路径

    var dateString: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(date)))
    }
}

// MARK: - 下载任务

struct DownloadTask: Identifiable, Equatable {
    let id: UUID
    let chatId: Int64
    let messageId: Int64
    let fileId: Int
    let fileName: String
    let totalSize: Int64
    var downloaded: Int64
    var state: TaskState
    var localPath: String?
    var error: String?

    enum TaskState: String { case queued, running, done, failed, cancelled }

    var progress: Double {
        guard totalSize > 0 else { return 0 }
        return min(1, Double(downloaded) / Double(totalSize))
    }
}

// MARK: - 归档结果

struct ArchiveResult {
    let messagesFetched: Int
    let mediaQueued: Int
    let jsonlPath: String?
    let folderPath: String
}

// MARK: - JSON 辅助

extension Dictionary where Key == String, Value == Any {
    func string(_ k: String) -> String? {
        if let s = self[k] as? String { return s }
        if let n = self[k] as? NSNumber { return n.stringValue }
        return nil
    }
    func int64(_ k: String) -> Int64? {
        if let n = self[k] as? NSNumber { return n.int64Value }
        if let s = self[k] as? String, let v = Int64(s) { return v }
        return nil
    }
    func int32(_ k: String) -> Int32? {
        if let n = self[k] as? NSNumber { return n.int32Value }
        return nil
    }
    func dict(_ k: String) -> [String: Any]? { self[k] as? [String: Any] }
    func arr(_ k: String) -> [[String: Any]]? { self[k] as? [[String: Any]] }
}
