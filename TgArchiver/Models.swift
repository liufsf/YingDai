//
//  Models.swift
//  TgChannelArchiver
//

import Foundation

// MARK: - 消息链接

struct MessageLink: Equatable {
    enum Target: Equatable {
        case username(String)       // t.me/<username>/<id>
        case privateChannel(Int64)  // t.me/c/<channel_id>/<id>
    }
    let target: Target
    let messageId: Int64
}

// MARK: - 链接解析出的单条消息

struct LinkMessage: Identifiable {
    var id: Int64 { messageId }
    let messageId: Int64
    let chatId: Int64
    let date: Int
    let text: String
    let caption: String
    let mediaKind: String?
    let fileName: String?
    let fileSize: Int64?
    let fileId: Int?
    let isProtected: Bool

    var dateString: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(date)))
    }
    var displayText: String { text.isEmpty ? caption : text }
    var hasMedia: Bool { fileId != nil }
}

struct FetchedLinkMessage {
    let link: MessageLink
    let chatId: Int64
    let chatTitle: String
    let messages: [LinkMessage]

    var mediaMessages: [LinkMessage] { messages.filter { $0.fileId != nil } }
}

// MARK: - JSON 辅助

extension Dictionary where Key == String, Value == Any {
    func int64(_ k: String) -> Int64? {
        if let n = self[k] as? NSNumber { return n.int64Value }
        if let s = self[k] as? String, let v = Int64(s) { return v }
        return nil
    }
    func int32(_ k: String) -> Int32? {
        if let n = self[k] as? NSNumber { return n.int32Value }
        if let s = self[k] as? String, let v = Int32(s) { return v }
        return nil
    }
}
