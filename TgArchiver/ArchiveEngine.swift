//
//  ArchiveEngine.swift
//  TgChannelArchiver
//
//  输入 Telegram 频道消息链接 → 把这条消息（含相册）转发到当前账号的收藏夹（Saved Messages）。
//
//  转发策略：
//   1) 普通频道消息：forwardMessages(send_copy=false) 直接转发，保留来源频道。
//   2) 不可直接转发但可复制（can_be_copied）：forwardMessages(send_copy=true)。
//   3) 若两者都不允许，不发送。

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
            return "无法读取这条消息：\(d)"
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

    func parseMessageLink(_ raw: String) -> MessageLink? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>「」“”"))
        let absolute = text.contains("://") ? text : "https://" + text
        guard var u = URLComponents(string: absolute), let host = u.host?.lowercased(),
              u.user == nil, u.password == nil, u.port == nil else { return nil }
        if u.scheme?.lowercased() == "tg" {
            guard ["resolve", "privatepost"].contains(host) else { return nil }
        } else {
            guard ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
                  ["t.me", "www.t.me", "telegram.me", "www.telegram.me", "telegram.dog", "www.telegram.dog"].contains(host) else { return nil }
            u.scheme = "https"; u.host = "t.me"
            if u.percentEncodedPath.hasPrefix("/s/") { u.percentEncodedPath.removeFirst(2) }
            if u.path.split(separator: "/").count == 1,
               let post = u.queryItems?.first(where: { $0.name == "post" })?.value,
               let n = Int32(post), n > 0 {
                u.path += "/" + String(n)
                u.queryItems = u.queryItems?.filter { $0.name != "post" }
            }
        }
        guard let url = u.string else { return nil }
        return MessageLink(url: url)
    }

    // MARK: 取消息

    func fetchMessage(link: MessageLink,
                      progress: @escaping (String) -> Void = { _ in }) async throws -> FetchedLinkMessage {
        progress("读取消息链接…")
        let info = try await td.requestChecked(["@type": "getMessageLinkInfo", "url": link.url], timeout: 30)
        guard info["@type"] as? String == "messageLinkInfo",
              let msg = info.dict("message"), let mid = msg.int64("id"), mid > 0,
              let chatId = msg.int64("chat_id"), chatId != 0, info.int64("chat_id") == chatId else {
            throw LinkError.messageUnavailable("Telegram 没有返回可预览的消息。请用同一账号在 Telegram 中打开原链接核对。")
        }
        let chat = try? await td.requestChecked(["@type": "getChat", "chat_id": chatId], timeout: 15)
        let chatTitle = chat?["title"] as? String ?? ""

        var rawMessages: [[String: Any]] = [msg]

        // 相册帖子：把同一个 media_album_id 的消息一起带上
        let albumId = msg.int64("media_album_id") ?? 0
        if albumId != 0 && info.bool("for_album") == true {
            progress("读取相册消息…")
            var seen = Set<Int64>()
            if let mid = msg.int64("id") { seen.insert(mid) }
            var combined: [[String: Any]] = []
            let calls: [(Int64, Int32)] = [(mid, 0), (mid, -9)]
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
                if m.int64("chat_id") == chatId && m.int64("media_album_id") == albumId {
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
            let p = try await td.requestChecked(["@type": "getMessageProperties", "chat_id": chatId, "message_id": mid], timeout: 15)
            guard p["@type"] as? String == "messageProperties" else {
                throw LinkError.messageUnavailable("暂时无法核对这条消息的转发权限。")
            }
            flags[mid] = (p.bool("can_be_forwarded") ?? false, p.bool("can_be_copied") ?? false)
        }

        let parsed = rawMessages.map { m -> LinkMessage in
            let mid = m.int64("id") ?? 0
            let f = flags[mid] ?? (false, false)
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

        let dest = try await td.requestChecked(["@type": "createPrivateChat", "user_id": savedId, "force": false], timeout: 30)
        guard dest.int64("id") == savedId else { throw LinkError.forwardFailed("收藏夹会话不可用") }
        let ids = messages.map { $0.messageId }.sorted()
        let direct = messages.allSatisfy { $0.canForward }
        guard direct || messages.allSatisfy({ $0.canCopy }) else {
            throw LinkError.forwardFailed("频道不允许转发或复制，未发送。")
        }
        progress(direct ? "转发到收藏夹…" : "复制到收藏夹…")
        let r = try await td.requestChecked(["@type": "forwardMessages", "chat_id": savedId,
            "from_chat_id": chatId, "message_ids": ids, "options": sendOptions(),
            "send_copy": !direct, "remove_caption": false], timeout: 90)
        guard let list = r["messages"] as? [[String: Any]], list.count == ids.count,
              list.allSatisfy({ $0.int64("chat_id") == savedId && $0.int64("id") != nil && $0.dict("sending_state")?["@type"] as? String != "messageSendingStateFailed" }) else {
            throw LinkError.forwardFailed("未收到完整回执；请先查看收藏夹，避免重复发送。")
        }
        return ForwardOutcome(mode: direct ? "转发" : "复制", detail: "Telegram 已受理（共 \(ids.count) 条），请到收藏夹核对。", count: ids.count)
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
