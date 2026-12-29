//
//  ArchiveEngine.swift
//  TgChannelArchiver
//
//  频道历史拉取 + 媒体文件下载。
//  关键点：noforwards 频道消息在 TDLib 中 can_be_forwarded == false，
//  但依然可以用 messages.getHistory / downloadFile 读取和下载。
//  我们不调 forwardMessages / copyMessage，只走 getHistory + downloadFile。
//

import Foundation
import Combine

final class ArchiveEngine: ObservableObject {

    static let shared = ArchiveEngine()

    private let td = TdClient.shared

    @Published var tasks: [DownloadTask] = []
    @Published var isWorking = false
    @Published var status: String = ""
    @Published var lastError: String?

    private var cancelled = false
    private let filesDir: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("archive", isDirectory: true)
    }()

    private let taskLock = NSLock()
    private var activeDownloads = 0
    private let maxConcurrent = 2

    private init() {}

    // MARK: - 频道列表

    /// 拉取已加入的超级群/频道
    /// TDLib: getChats(chat_list, offset_order, offset_chat_id, limit)
    /// 分页：把上一页最后一个 chat 的 order（位置排序值）作为下一页 offset_order。
    func loadChannels() async throws -> [Channel] {
        var result: [Channel] = []
        var offsetOrder: Int64 = Int64.max
        var offsetChatId: Int64 = 0
        var seen = Set<Int64>()
        var pages = 0

        while pages < 40 {
            pages += 1
            let resp = try await td.request([
                "@type": "getChats",
                "chat_list": ["@type": "chatListMain"] as [String: Any],
                "limit": 200,
                "offset_order": String(offsetOrder),
                "offset_chat_id": offsetChatId
            ], timeout: 30)
            guard let ids = resp["chat_ids"] as? [NSNumber], !ids.isEmpty else { break }

            for idNum in ids {
                let chatId = idNum.int64Value
                guard !seen.contains(chatId) else { continue }
                seen.insert(chatId)
                if let ch = try? await chatInfo(chatId) {
                    if let ch = ch { result.append(ch) }
                }
            }

            // 用最后一个 chat 的 positions 值作为下一页 offset
            let lastId = ids.last!.int64Value
            if let pos = await chatOrder(lastId) {
                offsetOrder = pos
                offsetChatId = lastId
            } else {
                break
            }
            if ids.count < 200 { break }
        }
        return result
    }

    /// 取一个 chat 在列表中的排序位置（positions[].order），用于分页 offset
    private func chatOrder(_ chatId: Int64) async -> Int64? {
        let r = try? await td.request(["@type": "getChat", "chat_id": chatId])
        guard let positions = r?["positions"] as? [[String: Any]],
              let order = (positions.first?["order"] as? NSNumber)?.int64Value
        else { return nil }
        return order
    }

    /// 查询单个 chat 是否是频道（或超级群）
    private func chatInfo(_ chatId: Int64) async throws -> Channel? {
        let r = try await td.request(["@type": "getChat", "chat_id": chatId])
        guard let type = (r["type"] as? [String: Any])?["@type"] as? String else { return nil }
        // 只保留频道/超级群
        guard type == "chatTypeSupergroup" else { return nil }
        let sg = r["type"] as? [String: Any]
        let isChannel = (sg?["is_channel"] as? Bool) ?? false
        let sgId = (sg?["supergroup_id"] as? NSNumber)?.int64Value ?? 0

        let title = r["title"] as? String ?? ""
        let username = r["username"] as? String
        let isPrivate = username == nil
        let memberCount = (r["member_count"] as? NSNumber)?.intValue ?? 0
        let photo = r["photo"]

        _ = photo; _ = isChannel; _ = sgId
        return Channel(id: chatId, title: title, username: username, isPrivate: isPrivate,
                       memberCount: memberCount, photoLocalPath: nil)
    }

    /// 按用户名/链接解析 chat
    func resolveChat(identifier: String) async throws -> Channel? {
        let ident = identifier
            .replacingOccurrences(of: "https://t.me/", with: "")
            .replacingOccurrences(of: "t.me/", with: "")
            .replacingOccurrences(of: "@", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ident.isEmpty else { return nil }
        let r = try await td.request(["@type": "searchPublicChat", "username": ident], timeout: 30)
        guard let chatId = (r["id"] as? NSNumber)?.int64Value else {
            if let m = r["message"] as? String { lastError = m }
            return nil
        }
        _ = try? await td.request(["@type": "joinChat", "chat_id": chatId], timeout: 30)
        return try? await chatInfo(chatId)
    }

    // MARK: - 归档

    /// 归档一个频道的最近 N 条消息（按需全量）。
    func archive(channel: Channel, limit: Int = 1000, downloadMedia: Bool = true,
                 progress: @escaping (String) -> Void) async {
        let fm = FileManager.default
        let safeName = sanitize(channel.displayName) + "_" + String(channel.id)
        let folder = filesDir.appendingPathComponent(safeName, isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

        var messages: [ArchivedMessage] = []
        var offsetId: Int64 = 0
        var fetched = 0
        var mediaPlanned: [(ArchivedMessage, Int)] = []

        isWorking = true
        cancelled = false

        while fetched < limit && !cancelled {
            progress("正在拉取频道历史… 已获取 \(fetched) 条")
            let r: [String: Any]
            do {
                r = try await td.request([
                    "@type": "getChatHistory",
                    "chat_id": channel.id,
                    "from_message_id": offsetId,
                    "offset": 0,
                    "limit": min(100, limit - fetched),
                    "only_local": false
                ], timeout: 60)
            } catch {
                lastError = error.localizedDescription
                break
            }
            let msgList = r["messages"] as? [[String: Any]] ?? []
            if msgList.isEmpty { break }

            for m in msgList {
                let msgId = (m["id"] as? NSNumber)?.int64Value ?? 0
                let archived = parseMessage(m, chatId: channel.id, folder: folder)
                messages.append(archived)
                if let fileId = (m["content"] as? [String: Any]).flatMap({ mediaFileId($0) }) {
                    mediaPlanned.append((archived, fileId))
                }
                offsetId = msgId
                fetched += 1
            }
        }

        // 写 JSONL
        let jsonl = folder.appendingPathComponent("messages.jsonl")
        if let data = try? messages.map({ JSONEncoder().encode($0) }).reduce(Data(), { $0 + $1 + Data("\n".utf8) }) {
            try? data.write(to: jsonl)
        }

        // 下载媒体
        if downloadMedia && !mediaPlanned.isEmpty && !cancelled {
            progress("准备下载 \(mediaPlanned.count) 个媒体文件…")
            for (msg, fileId) in mediaPlanned {
                if cancelled { break }
                let fileName = msg.mediaFileName ?? "\(msg.id).dat"
                let destPath = folder.appendingPathComponent(fileName).path
                if fm.fileExists(atPath: destPath) { continue }

                var task = DownloadTask(id: UUID(), chatId: channel.id, messageId: msg.id,
                                        fileId: fileId, fileName: fileName, totalSize: msg.mediaSize ?? 0,
                                        downloaded: 0, state: .queued, localPath: nil, error: nil)
                await MainActor.run { self.tasks.insert(task, at: 0) }

                task.state = .running
                await MainActor.run {
                    if let i = self.tasks.firstIndex(where: { $0.id == task.id }) { self.tasks[i] = task }
                }

                // 启动下载（不等待完成，TDLib 会异步下载）
                _ = try? await td.request([
                    "@type": "downloadFile",
                    "file_id": fileId,
                    "priority": 32,
                    "offset": 0,
                    "limit": 0,
                    "synchronous": false
                ], timeout: 15)

                // 轮询 getFile 直到本地就绪
                var done = false
                var attempts = 0
                while !done && !cancelled && attempts < 600 {
                    attempts += 1
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    let r = try? await td.request(["@type": "getFile", "file_id": fileId], timeout: 15)
                    if let f = r, let local = f["local"] as? [String: Any] {
                        let isDownloading = (local["is_downloading_completed"] as? Bool) ?? false
                        let path = local["path"] as? String ?? ""
                        let downloaded = (local["downloaded_size"] as? NSNumber)?.int64Value ?? 0
                        let total = (f["size"] as? NSNumber)?.int64Value ?? task.totalSize
                        task.downloaded = downloaded
                        task.totalSize = total
                        await MainActor.run {
                            if let i = self.tasks.firstIndex(where: { $0.id == task.id }) { self.tasks[i] = task }
                        }
                        if isDownloading && fm.fileExists(atPath: path) {
                            // 复制到归档目录（文件名规范化）
                            try? fm.copyItem(atPath: path, toPath: destPath)
                            task.localPath = destPath
                            task.state = .done
                            task.downloaded = total
                            done = true
                        }
                    }
                }
                if !done {
                    task.state = cancelled ? .cancelled : .failed
                    task.error = cancelled ? "已取消" : "下载超时"
                }
                await MainActor.run {
                    if let i = self.tasks.firstIndex(where: { $0.id == task.id }) { self.tasks[i] = task }
                }
                progress("已处理 \(task.fileName)")
            }
        }

        isWorking = false
        progress("归档完成：\(messages.count) 条消息")
    }

    // MARK: - 消息解析

    private func parseMessage(_ m: [String: Any], chatId: Int64, folder: URL) -> ArchivedMessage {
        let msgId = (m["id"] as? NSNumber)?.int64Value ?? 0
        let date = (m["date"] as? NSNumber)?.intValue ?? 0
        let canForward = (m["can_be_forwarded"] as? Bool) ?? true
        let content = m["content"] as? [String: Any] ?? [:]
        let contentType = content["@type"] as? String ?? ""

        var text = ""
        var caption = ""
        var mediaKind: String?
        var mediaFileName: String?
        var mediaSize: Int64?
        var mediaMime: String?

        switch contentType {
        case "messageText":
            text = extractText(content["text"])
        case "messagePhoto":
            caption = extractText(content["caption"])
            mediaKind = "photo"
            if let photo = content["photo"] as? [String: Any],
               let sizes = photo["sizes"] as? [[String: Any]], let last = sizes.last,
               let photoObj = last["photo"] as? [String: Any],
               let sz = (photoObj["size"] as? NSNumber)?.int64Value {
                mediaSize = sz
                mediaFileName = "\(msgId).jpg"
            }
        case "messageVideo":
            caption = extractText(content["caption"])
            mediaKind = "video"
            if let vid = content["video"] as? [String: Any] {
                mediaFileName = vid["file_name"] as? String ?? "\(msgId).mp4"
                mediaSize = (vid["size"] as? NSNumber)?.int64Value
                mediaMime = vid["mime_type"] as? String
            }
        case "messageDocument":
            caption = extractText(content["caption"])
            mediaKind = "document"
            if let doc = content["document"] as? [String: Any] {
                mediaFileName = doc["file_name"] as? String ?? "\(msgId).bin"
                mediaSize = (doc["size"] as? NSNumber)?.int64Value
                mediaMime = doc["mime_type"] as? String
            }
        case "messageAudio":
            caption = extractText(content["caption"])
            mediaKind = "audio"
            if let a = content["audio"] as? [String: Any] {
                mediaFileName = a["file_name"] as? String ?? "\(msgId).mp3"
                mediaSize = (a["size"] as? NSNumber)?.int64Value
            }
        case "messageVoiceNote":
            mediaKind = "voiceNote"
            if let v = content["voice_note"] as? [String: Any] {
                mediaFileName = "\(msgId).ogg"
                mediaSize = (v["size"] as? NSNumber)?.int64Value
            }
        case "messageAnimation":
            mediaKind = "animation"
            if let a = content["animation"] as? [String: Any] {
                mediaFileName = a["file_name"] as? String ?? "\(msgId).gif"
            }
        case "messageSticker":
            mediaKind = "sticker"
            mediaFileName = "\(msgId).webp"
        default:
            if let captionObj = content["caption"] { caption = extractText(captionObj) }
        }

        // 转发来源
        var forwardFrom: String? = nil
        if let fw = m["forward_info"] as? [String: Any],
           let origin = fw["origin"] as? [String: Any] {
            let ot = origin["@type"] as? String ?? ""
            if ot == "messageOriginChannel", let title = origin["chat_title"] as? String {
                forwardFrom = title
            } else if ot == "messageOriginUser", let name = origin["sender_name"] as? String {
                forwardFrom = name
            }
        }

        // 发送者
        var senderName = ""
        if let s = m["sender_id"] as? [String: Any], let st = s["@type"] as? String {
            senderName = st
        }

        return ArchivedMessage(id: msgId, chatId: chatId, date: date, text: text, caption: caption,
                               senderName: senderName, forwardFrom: forwardFrom, mediaKind: mediaKind,
                               mediaFileName: mediaFileName, mediaSize: mediaSize,
                               mediaMime: mediaMime, isProtected: !canForward, localFiles: [])
    }

    private func extractText(_ obj: Any?) -> String {
        guard let t = obj as? [String: Any], let text = t["text"] as? String else { return "" }
        return text
    }

    /// 从 content 里找出可下载文件 id
    private func mediaFileId(_ content: [String: Any]) -> Int? {
        let type = content["@type"] as? String ?? ""
        let field: String?
        switch type {
        case "messagePhoto": field = "photo"
        case "messageVideo": field = "video"
        case "messageDocument": field = "document"
        case "messageAudio": field = "audio"
        case "messageVoiceNote": field = "voice_note"
        case "messageAnimation": field = "animation"
        case "messageSticker": field = "sticker"
        default: field = nil
        }
        guard let f = field, let obj = content[f] as? [String: Any] else { return nil }
        if let file = obj["file"] as? [String: Any], let id = (file["id"] as? NSNumber)?.intValue {
            return id
        }
        return nil
    }

    private func sanitize(_ s: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        return s.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: .whitespaces)
    }

    func cancel() { cancelled = true }
}
