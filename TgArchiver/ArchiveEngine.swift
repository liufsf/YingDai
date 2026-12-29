//
//  ArchiveEngine.swift
//  TgChannelArchiver
//
//  按 Telegram 消息链接（t.me/...）读取单条消息并下载其媒体。
//  不经过 forward 接口，直接 getMessage + downloadFile，因此 noforwards 频道也能取到原始文件。
//

import Foundation

enum LinkError: LocalizedError {
    case invalidLink
    case chatNotFound(String)
    case messageUnavailable(String)
    case noMedia
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidLink:
            return "链接格式不对。示例：https://t.me/频道名/123 或 https://t.me/c/1234567890/123"
        case .chatNotFound(let d):
            return "找不到频道：\(d)。请确认链接里的用户名正确。"
        case .messageUnavailable(let d):
            return "无法读取这条消息：\(d)\n（私密频道需先用本人账号加入；已删除或无权限的消息读不到）"
        case .noMedia:
            return "这条消息没有可下载的媒体。"
        case .downloadFailed(let d):
            return "下载失败：\(d)"
        }
    }
}

final class ArchiveEngine {
    static let shared = ArchiveEngine()
    private let td = TdClient.shared
    private let fm = FileManager.default

    // MARK: 目录

    var downloadsDir: URL {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    // MARK: 链接解析

    /// 支持：
    /// - https://t.me/<username>/<msg>
    /// - https://t.me/c/<channel_id>/<msg>
    /// - https://telegram.me/... / telegram.dog / t.me/s/<username>/<msg>
    /// - t.me/<username>/<msg>?single
    /// - tg://resolve?domain=<username>&post=<msg>
    /// - tg://privatepost?channel=<id>&post=<msg>
    /// 含评论楼层的 /<username>/<post>/<comment> 取第一个数字（主帖）。
    func parseMessageLink(_ raw: String) -> MessageLink? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>「」“”"))
        guard !s.isEmpty else { return nil }

        if s.lowercased().hasPrefix("tg://") {
            guard let comps = URLComponents(string: s) else { return nil }
            var q: [String: String] = [:]
            for item in (comps.queryItems ?? []) {
                if let v = item.value { q[item.name] = v }
            }
            let host = comps.host?.lowercased() ?? ""
            if host == "resolve", let d = q["domain"], let p = q["post"], let mid = Int64(p) {
                return MessageLink(target: .username(d), messageId: mid)
            }
            if host == "privatepost", let c = q["channel"], let p = q["post"],
               let cid = Int64(c), let mid = Int64(p) {
                return MessageLink(target: .privateChannel(cid), messageId: mid)
            }
            return nil
        }

        let urlString = s.contains("://") ? s : "https://" + s
        guard let url = URLComponents(string: urlString),
              let host = url.host?.lowercased(),
              ["t.me", "www.t.me", "telegram.me", "www.telegram.me", "telegram.dog", "www.telegram.dog"].contains(host)
        else { return nil }

        var parts = url.path.split(separator: "/").map(String.init)
        if parts.first?.lowercased() == "s" { parts.removeFirst() }   // t.me/s/xxx/123 网页预览
        guard !parts.isEmpty else { return nil }

        if parts[0].lowercased() == "c" {
            guard parts.count >= 3, let cid = Int64(parts[1]), let mid = Int64(parts[2]) else { return nil }
            return MessageLink(target: .privateChannel(cid), messageId: mid)
        }

        let username = parts[0]
        // t.me/username/123 或 t.me/username/123/456（评论）
        if parts.count >= 2, let mid = Int64(parts[1]) {
            return MessageLink(target: .username(username), messageId: mid)
        }
        // t.me/username?post=123
        if let post = url.queryItems?.first(where: { $0.name == "post" })?.value, let mid = Int64(post) {
            return MessageLink(target: .username(username), messageId: mid)
        }
        return nil
    }

    // MARK: 取消息

    func fetchMessage(link: MessageLink,
                      progress: @escaping (String) -> Void = { _ in }) async throws -> FetchedLinkMessage {
        progress("解析频道…")
        let chatId: Int64
        switch link.target {
        case .username(let u):
            do {
                let r = try await td.requestChecked(["@type": "searchPublicChat", "username": u], timeout: 30)
                guard let id = (r["id"] as? NSNumber)?.int64Value else { throw LinkError.chatNotFound(u) }
                chatId = id
            } catch let e as LinkError {
                throw e
            } catch {
                throw LinkError.chatNotFound(u)
            }
        case .privateChannel(let cid):
            chatId = -1_000_000_000_000 - cid
        }

        var chatTitle = ""
        let chatResp = try? await td.request(["@type": "getChat", "chat_id": chatId], timeout: 30)
        if let c = chatResp, (c["@type"] as? String) != "error" {
            chatTitle = c["title"] as? String ?? ""
        } else {
            throw LinkError.messageUnavailable("无法访问该频道，请确认当前登录账号已加入（私密频道必须加入）")
        }

        progress("读取消息…")
        let msg: [String: Any]
        do {
            msg = try await td.requestChecked(["@type": "getMessage",
                                               "chat_id": chatId,
                                               "message_id": link.messageId], timeout: 30)
        } catch {
            throw LinkError.messageUnavailable(error.localizedDescription)
        }

        var rawMessages: [[String: Any]] = [msg]

        // 相册帖子：把同一个 media_album_id 的消息一起带上
        let albumId = msg.int64("media_album_id") ?? 0
        if albumId != 0 {
            progress("读取相册消息…")
            var seen = Set<Int64>()
            if let mid = msg.int64("id") { seen.insert(mid) }
            var combined: [[String: Any]] = []
            let calls: [(Int64, Int32)] = [(link.messageId, 0), (link.messageId, -9)]
            for (fromId, offset) in calls {
                if let r = try? await td.request(["@type": "getChatHistory",
                                                  "chat_id": chatId,
                                                  "from_message_id": fromId,
                                                  "offset": offset,
                                                  "limit": 20,
                                                  "only_local": false], timeout: 30),
                   let list = r["messages"] as? [[String: Any]] {
                    combined.append(contentsOf: list)
                }
            }
            for m in combined {
                guard let mid = m.int64("id"), !seen.contains(mid) else { continue }
                if (m.int64("media_album_id") ?? 0) == albumId {
                    seen.insert(mid)
                    rawMessages.append(m)
                }
            }
            rawMessages.sort { ($0.int64("id") ?? 0) < ($1.int64("id") ?? 0) }
        }

        let parsed = rawMessages.map { parseMessage($0, chatId: chatId) }
        return FetchedLinkMessage(link: link, chatId: chatId, chatTitle: chatTitle, messages: parsed)
    }

    // MARK: 消息解析

    private func textOf(_ obj: Any?) -> String {
        guard let t = obj as? [String: Any] else { return "" }
        return t["text"] as? String ?? ""
    }

    private func parseMessage(_ m: [String: Any], chatId: Int64) -> LinkMessage {
        let msgId = m.int64("id") ?? 0
        let date = Int(m.int64("date") ?? 0)
        let isProtected = (m["has_message_protected_content"] as? Bool) ?? false
        let content = m["content"] as? [String: Any] ?? [:]
        let type = content["@type"] as? String ?? ""

        var text = ""
        var caption = ""
        var kind: String?
        var name: String?
        var size: Int64?
        var fileId: Int?

        func fileInfo(_ obj: [String: Any], defaultName: String, fallbackExt: String) {
            guard let f = obj["file"] as? [String: Any],
                  let id = (f["id"] as? NSNumber)?.intValue else { return }
            fileId = id
            size = f.int64("size") ?? obj.int64("size")
            name = obj["file_name"] as? String ?? "\(msgId)\(fallbackExt.isEmpty ? "" : "." + fallbackExt)"
        }

        switch type {
        case "messageText":
            text = textOf(content["text"])
        case "messagePhoto":
            caption = textOf(content["caption"])
            kind = "图片"
            if let photo = content["photo"] as? [String: Any],
               let sizes = photo["sizes"] as? [[String: Any]], let last = sizes.last,
               let s = last["photo"] as? [String: Any],
               let f = s["file"] as? [String: Any],
               let id = (f["id"] as? NSNumber)?.intValue {
                fileId = id
                size = f.int64("size")
                name = "\(msgId).jpg"
            }
        case "messageVideo":
            caption = textOf(content["caption"])
            kind = "视频"
            if let v = content["video"] as? [String: Any] { fileInfo(v, defaultName: "\(msgId).mp4", fallbackExt: "mp4") }
        case "messageAnimation":
            caption = textOf(content["caption"])
            kind = "动图"
            if let a = content["animation"] as? [String: Any] { fileInfo(a, defaultName: "\(msgId).mp4", fallbackExt: "mp4") }
        case "messageDocument":
            caption = textOf(content["caption"])
            kind = "文件"
            if let d = content["document"] as? [String: Any] { fileInfo(d, defaultName: "\(msgId).bin", fallbackExt: "bin") }
        case "messageAudio":
            caption = textOf(content["caption"])
            kind = "音频"
            if let a = content["audio"] as? [String: Any] { fileInfo(a, defaultName: "\(msgId).mp3", fallbackExt: "mp3") }
        case "messageVoiceNote":
            caption = textOf(content["caption"])
            kind = "语音"
            if let v = content["voice_note"] as? [String: Any] { fileInfo(v, defaultName: "\(msgId).ogg", fallbackExt: "ogg") }
        case "messageVideoNote":
            kind = "圆视频"
            if let v = content["video_note"] as? [String: Any] { fileInfo(v, defaultName: "\(msgId).mp4", fallbackExt: "mp4") }
        case "messageSticker":
            kind = "贴纸"
            if let s = content["sticker"] as? [String: Any] { fileInfo(s, defaultName: "\(msgId).webp", fallbackExt: "webp") }
        case "messageAlbum":
            caption = textOf(content["caption"])
            kind = "相册"
        default:
            // 轮询/投票/位置等：无媒体文件
            if let c = content["caption"] { caption = textOf(c) }
            kind = nil
        }

        return LinkMessage(messageId: msgId, chatId: chatId, date: date,
                           text: text, caption: caption,
                           mediaKind: kind, fileName: name, fileSize: size,
                           fileId: fileId, isProtected: isProtected)
    }

    // MARK: 下载

    /// 下载 fetched 里所有带媒体的消息，返回保存后的本地文件 URL
    func downloadAll(fetched: FetchedLinkMessage,
                     onProgress: @escaping (Double) -> Void) async throws -> [URL] {
        let media = fetched.mediaMessages
        guard !media.isEmpty else { throw LinkError.noMedia }

        let baseName = sanitize(fetched.chatTitle.isEmpty ? "chat_\(fetched.chatId)" : fetched.chatTitle)
        let primary = fetched.messages.first?.messageId ?? 0
        let folder = downloadsDir.appendingPathComponent("\(baseName)_\(primary)", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

        var urls: [URL] = []
        let count = media.count
        for (idx, item) in media.enumerated() {
            guard let fid = item.fileId else { continue }
            let base = item.fileName ?? "\(item.messageId).dat"
            let name = count > 1 ? "\(item.messageId)_\(base)" : base
            let dest = folder.appendingPathComponent(sanitize(name))
            let url = try await download(fileId: fid, to: dest) { [weak self] d, t in
                _ = self
                let frac = t > 0 ? min(1.0, Double(d) / Double(t)) : 0
                onProgress((Double(idx) + frac) / Double(count))
            }
            urls.append(url)
        }
        onProgress(1)
        return urls
    }

    private func download(fileId: Int, to dest: URL,
                          onProgress: @escaping (Int64, Int64) -> Void) async throws -> URL {
        if fm.fileExists(atPath: dest.path) {
            onProgress(1, 1)
            return dest
        }

        _ = try? await td.request(["@type": "downloadFile",
                                   "file_id": fileId,
                                   "priority": 32,
                                   "offset": 0,
                                   "limit": 0,
                                   "synchronous": false], timeout: 15)

        for _ in 0..<3600 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let f = try? await td.request(["@type": "getFile", "file_id": fileId], timeout: 15) else { continue }
            guard let local = f["local"] as? [String: Any] else { continue }
            let done = (local["is_downloading_completed"] as? Bool) ?? false
            let path = local["path"] as? String ?? ""
            let downloaded = local.int64("downloaded_size") ?? 0
            let total = f.int64("size") ?? 0
            onProgress(downloaded, total)
            if done && !path.isEmpty && fm.fileExists(atPath: path) {
                if path != dest.path {
                    do { try fm.copyItem(atPath: path, toPath: dest.path) }
                    catch { throw LinkError.downloadFailed(error.localizedDescription) }
                }
                return dest
            }
        }
        throw LinkError.downloadFailed("等待超时")
    }

    private func sanitize(_ s: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = s.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "file" : String(cleaned.prefix(120))
    }
}
