//
//  ArchiveEngine.swift
//  TgChannelArchiver
//
//  输入 Telegram 频道消息链接 → 把这条消息（含相册）转发到当前账号的收藏夹（Saved Messages）。
//
//  转发策略：
//   1) 普通频道消息：forwardMessages(send_copy=false) 直接转发，保留来源频道。
//   2) 不可直接转发但可复制（can_be_copied）：forwardMessages(send_copy=true)。
//   3) 禁止转发/复制（频道开启「限制保存内容」）：下载媒体文件后用 sendMessage /
//      sendMessageAlbum 以文件形式重新上传到收藏夹；纯文字消息重发文本。
//

import Foundation

enum LinkError: LocalizedError {
    case invalidLink
    case chatNotFound(String)
    case messageUnavailable(String)
    case forwardFailed(String)
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidLink:
            return "链接格式不对。示例：https://t.me/频道名/123 或 https://t.me/c/1234567890/123"
        case .chatNotFound(let d):
            return "找不到频道：\(d)。请确认链接里的用户名正确。"
        case .messageUnavailable(let d):
            return "无法读取这条消息：\(d)\n（私密频道需先用本人账号加入；已删除或无权限的消息读不到）"
        case .forwardFailed(let d):
            return "转发失败：\(d)"
        case .downloadFailed(let d):
            return "下载失败：\(d)"
        }
    }
}

final class ArchiveEngine {
    static let shared = ArchiveEngine()
    private let td = TdClient.shared
    private let fm = FileManager.default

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
        if parts.count >= 2, let mid = Int64(parts[1]) {
            return MessageLink(target: .username(username), messageId: mid)
        }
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
                guard let id = r.int64("id") else { throw LinkError.chatNotFound(u) }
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

        // 查询每条消息的转发属性
        progress("检查消息属性…")
        var flags: [Int64: (forward: Bool, copy: Bool)] = [:]
        for m in rawMessages {
            guard let mid = m.int64("id") else { continue }
            if let p = try? await td.request(["@type": "getMessageProperties",
                                              "chat_id": chatId,
                                              "message_id": mid], timeout: 15),
               (p["@type"] as? String) != "error" {
                flags[mid] = (p.bool("can_be_forwarded") ?? true, p.bool("can_be_copied") ?? true)
            }
        }

        let parsed = rawMessages.map { m -> LinkMessage in
            let mid = m.int64("id") ?? 0
            let f = flags[mid] ?? (true, true)
            return parseMessage(m, chatId: chatId, canForward: f.forward, canCopy: f.copy)
        }
        return FetchedLinkMessage(link: link, chatId: chatId, chatTitle: chatTitle,
                                  messages: parsed, rawMessages: rawMessages)
    }

    // MARK: 转发到收藏夹

    func forwardToSaved(fetched: FetchedLinkMessage,
                        progress: @escaping (String) -> Void = { _ in }) async throws -> ForwardOutcome {
        let chatId = fetched.chatId
        let messages = fetched.messages
        guard !messages.isEmpty else { throw LinkError.messageUnavailable("空消息列表") }

        progress("获取收藏夹…")
        let me = try await td.requestChecked(["@type": "getMe"], timeout: 30)
        guard let savedId = me.int64("id") else {
            throw LinkError.forwardFailed("无法获取当前登录账号")
        }

        let ids = messages.map { $0.messageId }.sorted()
        let allForwardable = messages.allSatisfy { $0.canForward }
        let allCopyable = messages.allSatisfy { $0.canCopy }
        var lastError = ""

        if allForwardable {
            progress("直接转发到收藏夹…")
            if let err = await tryForward(from: chatId, ids: ids, to: savedId, sendCopy: false) {
                lastError = err
            } else {
                return ForwardOutcome(mode: "直接转发",
                                      detail: "已把 \(ids.count) 条消息转发到你的 Telegram 收藏夹（保留来源频道）。",
                                      count: ids.count)
            }
        }

        if allCopyable || !lastError.isEmpty {
            progress("复制到收藏夹…")
            if let err = await tryForward(from: chatId, ids: ids, to: savedId, sendCopy: true) {
                lastError = err
            } else {
                return ForwardOutcome(mode: "复制",
                                      detail: "频道限制直接转发，已把 \(ids.count) 条消息复制到收藏夹。",
                                      count: ids.count)
            }
        }

        // 频道禁止转发/复制：下载后重新上传到收藏夹
        progress("频道限制转发，下载后重传到收藏夹…")
        let n = try await reupload(rawMessages: fetched.rawMessages, to: savedId, progress: progress)
        return ForwardOutcome(mode: "重传",
                              detail: "该频道限制转发，已把 \(n) 条内容以文件形式重新上传到你的收藏夹。",
                              count: n)
    }

    private func tryForward(from: Int64, ids: [Int64], to: Int64, sendCopy: Bool) async -> String? {
        let req: [String: Any] = [
            "@type": "forwardMessages",
            "chat_id": to,
            "topic_id": NSNull(),
            "from_chat_id": from,
            "message_ids": ids,
            "options": sendOptions(),
            "send_copy": sendCopy,
            "remove_caption": false
        ]
        do {
            let r = try await td.request(req, timeout: 90)
            if (r["@type"] as? String) == "error" {
                return r["message"] as? String ?? "转发失败"
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func sendOptions() -> [String: Any] {
        [
            "@type": "messageSendOptions",
            "suggested_post_info": NSNull(),
            "disable_notification": false,
            "from_background": false,
            "protect_content": false,
            "allow_paid_broadcast": false,
            "paid_message_star_count": 0,
            "update_order_of_installed_sticker_sets": false,
            "scheduling_state": NSNull(),
            "effect_id": 0,
            "sending_id": 0,
            "only_preview": false
        ]
    }

    // 受限内容：下载媒体 → 以文档形式上传到收藏夹（保文件名 + 说明文字）
    private func reupload(rawMessages: [[String: Any]], to savedId: Int64,
                          progress: @escaping (String) -> Void) async throws -> Int {
        var mediaContents: [[String: Any]] = []
        var sent = 0

        for m in rawMessages {
            let content = m["content"] as? [String: Any] ?? [:]
            let type = content["@type"] as? String ?? ""
            let mid = m.int64("id") ?? 0

            if type == "messageText" {
                progress("重发文字消息…")
                let input = inputText(from: content)
                do {
                    _ = try await td.requestChecked(sendMessageRequest(to: savedId, content: input), timeout: 60)
                    sent += 1
                } catch {
                    throw LinkError.forwardFailed("文字消息重传失败：\(error.localizedDescription)")
                }
                continue
            }

            guard let info = mediaFileInfo(of: content, messageId: mid) else {
                throw LinkError.forwardFailed("暂不支持重传该类型消息（\(type)）")
            }

            progress("下载 \(info.kind)：\(info.name)…")
            let localPath = try await downloadToLocal(fileId: info.fileId, name: info.name)

            let caption = formattedText(content["caption"])
            let doc: [String: Any] = [
                "@type": "inputDocument",
                "document": ["@type": "inputFileLocal", "path": localPath],
                "thumbnail": NSNull(),
                "disable_content_type_detection": false
            ]
            let inputDoc: [String: Any] = [
                "@type": "inputMessageDocument",
                "document": doc,
                "caption": caption
            ]
            mediaContents.append(inputDoc)
        }

        if mediaContents.count > 1 {
            progress("上传 \(mediaContents.count) 个文件到收藏夹…")
            let req: [String: Any] = [
                "@type": "sendMessageAlbum",
                "chat_id": savedId,
                "topic_id": NSNull(),
                "reply_to": NSNull(),
                "options": sendOptions(),
                "input_message_contents": mediaContents
            ]
            do {
                _ = try await td.requestChecked(req, timeout: 120)
                sent += mediaContents.count
            } catch {
                throw LinkError.forwardFailed("上传到收藏夹失败：\(error.localizedDescription)")
            }
        } else if let one = mediaContents.first {
            progress("上传文件到收藏夹…")
            do {
                _ = try await td.requestChecked(sendMessageRequest(to: savedId, content: one), timeout: 120)
                sent += 1
            } catch {
                throw LinkError.forwardFailed("上传到收藏夹失败：\(error.localizedDescription)")
            }
        }
        return sent
    }

    private func sendMessageRequest(to chatId: Int64, content: [String: Any]) -> [String: Any] {
        [
            "@type": "sendMessage",
            "chat_id": chatId,
            "topic_id": NSNull(),
            "reply_to": NSNull(),
            "options": sendOptions(),
            "reply_markup": NSNull(),
            "input_message_content": content
        ]
    }

    private func inputText(from content: [String: Any]) -> [String: Any] {
        [
            "@type": "inputMessageText",
            "text": formattedText(content["text"]),
            "link_preview_options": NSNull(),
            "clear_draft": false
        ]
    }

    private func formattedText(_ v: Any?) -> [String: Any] {
        if let d = v as? [String: Any] {
            let text = d["text"] as? String ?? ""
            let entities = d["entities"] as? [[String: Any]] ?? []
            return ["text": text, "entities": entities]
        }
        return ["text": "", "entities": []]
    }

    private func mediaFileInfo(of content: [String: Any],
                               messageId: Int64) -> (fileId: Int, name: String, kind: String)? {
        let type = content["@type"] as? String ?? ""

        func pick(_ key: String, _ kind: String, _ ext: String) -> (fileId: Int, name: String, kind: String)? {
            guard let obj = content[key] as? [String: Any],
                  let f = obj["file"] as? [String: Any],
                  let id = f.int32("id") else { return nil }
            var name = obj["file_name"] as? String ?? ""
            if name.isEmpty { name = "\(messageId).\(ext)" }
            return (Int(id), name, kind)
        }

        switch type {
        case "messagePhoto":
            if let photo = content["photo"] as? [String: Any],
               let sizes = photo["sizes"] as? [[String: Any]], let last = sizes.last,
               let s = last["photo"] as? [String: Any],
               let f = s["file"] as? [String: Any],
               let id = f.int32("id") {
                return (Int(id), "\(messageId).jpg", "图片")
            }
            return nil
        case "messageVideo": return pick("video", "视频", "mp4")
        case "messageAnimation": return pick("animation", "动图", "mp4")
        case "messageDocument": return pick("document", "文件", "bin")
        case "messageAudio": return pick("audio", "音频", "mp3")
        case "messageVoiceNote": return pick("voice_note", "语音", "ogg")
        case "messageVideoNote": return pick("video_note", "圆视频", "mp4")
        case "messageSticker": return pick("sticker", "贴纸", "webp")
        default: return nil
        }
    }

    // MARK: 下载到本地临时路径（供重传使用）

    private func downloadToLocal(fileId: Int, name: String) async throws -> String {
        _ = try? await td.request(["@type": "downloadFile",
                                   "file_id": fileId,
                                   "priority": 32,
                                   "offset": 0,
                                   "limit": 0,
                                   "synchronous": false], timeout: 15)

        for _ in 0..<3600 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let f = try? await td.request(["@type": "getFile", "file_id": fileId], timeout: 15) else { continue }
            if (f["@type"] as? String) == "error" { continue }
            guard let local = f["local"] as? [String: Any] else { continue }
            let done = local.bool("is_downloading_completed") ?? false
            let path = local["path"] as? String ?? ""
            guard done, !path.isEmpty, fm.fileExists(atPath: path) else { continue }

            let total = f.int64("size") ?? 0
            // 大文件直接用 TDLib 缓存路径，避免再拷贝一份；小文件拷一份保留原始文件名
            if total > 200 * 1024 * 1024 {
                return path
            }
            let dir = fm.temporaryDirectory.appendingPathComponent("tg_reupload", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(sanitize(name))
            if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
            do {
                try fm.copyItem(atPath: path, toPath: dest.path)
                return dest.path
            } catch {
                throw LinkError.downloadFailed(error.localizedDescription)
            }
        }
        throw LinkError.downloadFailed("等待下载超时")
    }

    // MARK: 消息解析

    private func textOf(_ obj: Any?) -> String {
        guard let t = obj as? [String: Any] else { return "" }
        return t["text"] as? String ?? ""
    }

    private func parseMessage(_ m: [String: Any], chatId: Int64,
                              canForward: Bool, canCopy: Bool) -> LinkMessage {
        let msgId = m.int64("id") ?? 0
        let date = Int(m.int64("date") ?? 0)
        let isProtected = !canForward && !canCopy
        let content = m["content"] as? [String: Any] ?? [:]
        let type = content["@type"] as? String ?? ""

        var text = ""
        var caption = ""
        var kind: String?
        var name: String?
        var size: Int64?
        var fileId: Int?

        func fileInfo(_ obj: [String: Any], fallbackExt: String) {
            guard let f = obj["file"] as? [String: Any],
                  let id = f.int32("id") else { return }
            fileId = Int(id)
            size = f.int64("size") ?? obj.int64("size")
            var n = obj["file_name"] as? String ?? ""
            if n.isEmpty { n = "\(msgId).\(fallbackExt)" }
            name = n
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
               let id = f.int32("id") {
                fileId = Int(id)
                size = f.int64("size")
                name = "\(msgId).jpg"
            }
        case "messageVideo":
            caption = textOf(content["caption"])
            kind = "视频"
            if let v = content["video"] as? [String: Any] { fileInfo(v, fallbackExt: "mp4") }
        case "messageAnimation":
            caption = textOf(content["caption"])
            kind = "动图"
            if let a = content["animation"] as? [String: Any] { fileInfo(a, fallbackExt: "mp4") }
        case "messageDocument":
            caption = textOf(content["caption"])
            kind = "文件"
            if let d = content["document"] as? [String: Any] { fileInfo(d, fallbackExt: "bin") }
        case "messageAudio":
            caption = textOf(content["caption"])
            kind = "音频"
            if let a = content["audio"] as? [String: Any] { fileInfo(a, fallbackExt: "mp3") }
        case "messageVoiceNote":
            caption = textOf(content["caption"])
            kind = "语音"
            if let v = content["voice_note"] as? [String: Any] { fileInfo(v, fallbackExt: "ogg") }
        case "messageVideoNote":
            kind = "圆视频"
            if let v = content["video_note"] as? [String: Any] { fileInfo(v, fallbackExt: "mp4") }
        case "messageSticker":
            kind = "贴纸"
            if let s = content["sticker"] as? [String: Any] { fileInfo(s, fallbackExt: "webp") }
        default:
            if let c = content["caption"] { caption = textOf(c) }
            kind = nil
        }

        return LinkMessage(messageId: msgId, chatId: chatId, date: date,
                           text: text, caption: caption,
                           mediaKind: kind, fileName: name, fileSize: size,
                           fileId: fileId, isProtected: isProtected,
                           canForward: canForward, canCopy: canCopy)
    }

    private func sanitize(_ s: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = s.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "file" : String(cleaned.prefix(120))
    }
}
