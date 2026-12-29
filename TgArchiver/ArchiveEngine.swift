//
//  ArchiveEngine.swift
//  TgChannelArchiver
//
//  输入 Telegram 频道消息链接 → 把这条消息（含相册）转发到当前账号的收藏夹（Saved Messages）。
//
//  转发策略：
//   1) 普通频道消息：forwardMessages(send_copy=false) 直接转发，保留来源频道。
//   2) 不可直接转发但可复制（can_be_copied）：forwardMessages(send_copy=true)。
//   3) 若两者都不允许（受保护频道）：下载原始媒体后用当前账号重新上传到收藏夹。
//      在收藏夹里显示为本人发送的消息，不保留原频道来源。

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
        let copy = messages.allSatisfy { $0.canCopy }
        if !direct && !copy {
            return try await reupload(fetched: fetched, savedId: savedId, progress: progress)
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

    // MARK: 受限内容：先复用文件引用快速发送，被拒再下载重传

    private enum SendError: LocalizedError {
        case rejected(String)
        case indeterminate(String)
        var errorDescription: String? {
            switch self {
            case .rejected(let m): return m
            case .indeterminate(let m): return m
            }
        }
    }

    private func reupload(fetched: FetchedLinkMessage,
                          savedId: Int64,
                          progress: @escaping (String) -> Void) async throws -> ForwardOutcome {
        let messages = fetched.messages
        let total = messages.count
        var sentCount = 0
        var fastNote = ""

        // 快速通道：用原消息已上传的文件（file_id）直接向收藏夹发新消息，不下载也不重传。
        var remaining: [LinkMessage] = []
        var fastDone = true
        for (idx, m) in messages.enumerated() {
            let label = total > 1 ? "[\(idx + 1)/\(total)] " : ""
            progress("\(label)尝试快速复制（不下载）…")
            do {
                let content = buildContent(message: m, file: quickFile(m))
                try await sendUploaded(content: content, savedId: savedId, label: label,
                                       waitSeconds: 120, progress: progress)
                sentCount += 1
            } catch let e as SendError {
                switch e {
                case .indeterminate(let why):
                    throw LinkError.forwardFailed("\(why)；为避免重复发送，请先到收藏夹核对，确认没有收到再重试。")
                case .rejected(let why):
                    fastDone = false
                    fastNote = why
                    remaining = Array(messages[idx...])
                }
            } catch {
                fastDone = false
                fastNote = error.localizedDescription
                remaining = Array(messages[idx...])
            }
            if !fastDone { break }
        }
        if fastDone {
            return ForwardOutcome(mode: "快速复制",
                                  detail: "复用原文件直接发送成功（共 \(sentCount) 条），并已核对收藏夹历史确认；收藏夹里显示为你本人发送的消息，不带原帖来源；未下载文件。",
                                  count: sentCount)
        }

        // 慢速兜底：下载原始媒体后重新上传。
        var uploadDirs: [URL] = []
        defer { for dir in uploadDirs { try? fm.removeItem(at: dir) } }
        for (off, m) in remaining.enumerated() {
            let idx = sentCount + off
            let label = total > 1 ? "[\(idx + 1)/\(total)] " : ""
            var localPath: String? = nil
            if let fid = m.fileId {
                progress("\(label)快速通道被拒（\(fastNote)），改为下载原始媒体…")
                let cached = try await downloadToCache(fileId: Int32(fid), label: label, progress: progress)
                localPath = try prepareUploadFile(cachedPath: cached, name: m.fileName ?? "\(m.messageId).bin", dirs: &uploadDirs)
            }
            let content = buildContent(message: m, file: localPath.map { ["@type": "inputFileLocal", "path": $0] })
            progress("\(label)上传到收藏夹…")
            do {
                try await sendUploaded(content: content, savedId: savedId, label: label,
                                       waitSeconds: 7200, progress: progress)
            } catch {
                let tail = sentCount > 0 ? "（此前已发送 \(sentCount) 条，请查看收藏夹）" : ""
                throw LinkError.forwardFailed("\(error.localizedDescription)\(tail)")
            }
            sentCount += 1
        }

        let note = total == 1 ? "受限内容已通过下载后重新上传保存到收藏夹，并已核对收藏夹历史确认" : "受限内容共 \(sentCount) 条已下载后重新上传到收藏夹，并已核对收藏夹历史确认"
        return ForwardOutcome(mode: "下载后重新上传",
                              detail: "\(note)；快速复制未成功（\(fastNote)）。在收藏夹里显示为你本人发送的消息，不带原帖来源。",
                              count: sentCount)
    }

    private func quickFile(_ m: LinkMessage) -> [String: Any]? {
        guard let fid = m.fileId else { return nil }
        return ["@type": "inputFileId", "id": fid]
    }

    /// 发送并独立确认：不信任 sendMessage 返回的即时状态；
    /// 轮询 getMessage，发送态消失后还要在收藏夹历史里查到这条消息，并稳定 2 秒才算成功。
    private func sendUploaded(content: [String: Any], savedId: Int64, label: String,
                              waitSeconds: Int, progress: @escaping (String) -> Void) async throws {
        let r = try await td.requestChecked([
            "@type": "sendMessage",
            "chat_id": savedId,
            "topic_id": NSNull(),
            "reply_to": NSNull(),
            "options": sendOptions(),
            "reply_markup": NSNull(),
            "input_message_content": content
        ], timeout: 120)
        guard r["@type"] as? String == "message", let sid = r.int64("id"), r.int64("chat_id") == savedId else {
            throw SendError.rejected("发送未被受理")
        }
        if let failed = failedState(r) {
            throw SendError.rejected("发送失败：\(failed)")
        }

        var everReadable = false
        var stableSince: Date? = nil
        let deadline = Date().addingTimeInterval(TimeInterval(waitSeconds))
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let cur = try? await td.request(["@type": "getMessage", "chat_id": savedId, "message_id": sid], timeout: 15) else {
                stableSince = nil
                continue
            }
            if let failed = failedState(cur) {
                throw SendError.rejected("发送失败：\(failed)")
            }
            let st = cur["sending_state"]
            let pending = st != nil && !(st is NSNull)
            if pending {
                stableSince = nil
                progress("\(label)发送中…")
                continue
            }
            // 发送态已消失：再查收藏夹历史，确认这条消息真的在服务端列表里
            guard let hist = try? await td.request(["@type": "getChatHistory", "chat_id": savedId,
                                                    "from_message_id": sid, "offset": 0, "limit": 5,
                                                    "only_local": false], timeout: 15),
                  let list = hist["messages"] as? [[String: Any]],
                  let found = list.first(where: { $0.int64("id") == sid }) else {
                stableSince = nil
                continue
            }
            if let failed = failedState(found) {
                throw SendError.rejected("发送失败：\(failed)")
            }
            everReadable = true
            if let since = stableSince {
                if Date().timeIntervalSince(since) >= 2 {
                    return
                }
            } else {
                stableSince = Date()
            }
        }
        if everReadable {
            throw SendError.indeterminate("发送状态尚未稳定，无法确认已经到达收藏夹")
        }
        throw SendError.indeterminate("等待超时，无法确认消息是否已发送")
    }

    private func failedState(_ msg: [String: Any]) -> String? {
        guard let st = msg.dict("sending_state"),
              st["@type"] as? String == "messageSendingStateFailed" else { return nil }
        if let err = st.dict("error") {
            let code = err.int64("code") ?? 0
            let text = err["message"] as? String ?? "未知错误"
            return "\(code) \(text)"
        }
        return "Telegram 拒绝了这次上传"
    }

    private func downloadToCache(fileId: Int32, label: String,
                                 progress: @escaping (String) -> Void) async throws -> String {
        var file = try await td.requestChecked([
            "@type": "downloadFile", "file_id": fileId, "priority": 32,
            "offset": 0, "limit": 0, "synchronous": false
        ], timeout: 30)
        var lastPct = -1
        for _ in 0..<7200 {
            let local = file.dict("local") ?? [:]
            if (local.bool("is_downloading_completed") ?? false),
               let p = local["path"] as? String, !p.isEmpty, fm.fileExists(atPath: p) {
                return p
            }
            let dl = local.int64("downloaded_size") ?? 0
            let total = file.int64("size") ?? 0
            let pct = total > 1024 ? Int(dl * 100 / total) : -1
            if pct >= 0 {
                if pct != lastPct { lastPct = pct; progress("\(label)下载受限媒体 \(pct)%") }
            } else {
                progress("\(label)下载受限媒体…")
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            file = try await td.requestChecked(["@type": "getFile", "file_id": fileId], timeout: 15)
        }
        throw LinkError.downloadFailed("等待下载超时")
    }

    private func prepareUploadFile(cachedPath: String, name: String, dirs: inout [URL]) throws -> String {
        let safe = sanitize(name)
        let dir = fm.temporaryDirectory.appendingPathComponent("tg-up-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        let dest = dir.appendingPathComponent(safe)
        do { try fm.linkItem(atPath: cachedPath, toPath: dest.path) }
        catch { try fm.copyItem(atPath: cachedPath, toPath: dest.path) }
        return dest.path
    }

    private func formattedText(_ s: String) -> [String: Any] {
        ["@type": "formattedText", "text": s, "entities": []]
    }

    private func buildContent(message m: LinkMessage, file: [String: Any]?) -> [String: Any] {
        guard let lf = file else {
            return ["@type": "inputMessageText",
                    "text": formattedText(m.displayText),
                    "link_preview_options": NSNull(),
                    "clear_draft": false]
        }
        let caption = formattedText(m.caption)
        switch m.contentType {
        case "messagePhoto":
            return ["@type": "inputMessagePhoto",
                    "photo": ["@type": "inputPhoto", "photo": lf, "thumbnail": NSNull(),
                              "video": NSNull(), "added_sticker_file_ids": [Int](),
                              "width": m.width, "height": m.height],
                    "caption": caption, "show_caption_above_media": false,
                    "self_destruct_type": NSNull(), "has_spoiler": false]
        case "messageVideo":
            return ["@type": "inputMessageVideo",
                    "video": ["@type": "inputVideo", "video": lf, "thumbnail": NSNull(),
                              "cover": NSNull(), "start_timestamp": 0,
                              "added_sticker_file_ids": [Int](), "duration": m.duration,
                              "width": m.width, "height": m.height, "supports_streaming": true],
                    "caption": caption, "show_caption_above_media": false,
                    "self_destruct_type": NSNull(), "has_spoiler": false]
        case "messageAnimation":
            return ["@type": "inputMessageAnimation",
                    "animation": ["@type": "inputAnimation", "animation": lf, "thumbnail": NSNull(),
                                  "added_sticker_file_ids": [Int](), "duration": m.duration,
                                  "width": m.width, "height": m.height],
                    "caption": caption, "show_caption_above_media": false, "has_spoiler": false]
        case "messageAudio":
            return ["@type": "inputMessageAudio",
                    "audio": ["@type": "inputAudio", "audio": lf, "album_cover_thumbnail": NSNull(),
                              "duration": m.duration, "title": m.audioTitle, "performer": m.audioPerformer],
                    "caption": caption]
        case "messageVoiceNote":
            return ["@type": "inputMessageVoiceNote",
                    "voice_note": ["@type": "inputVoiceNote", "voice_note": lf,
                                   "duration": m.duration, "waveform": m.waveform],
                    "caption": caption, "self_destruct_type": NSNull()]
        case "messageVideoNote":
            return ["@type": "inputMessageVideoNote",
                    "video_note": ["@type": "inputVideoNote", "video_note": lf, "thumbnail": NSNull(),
                                   "duration": m.duration, "length": m.width],
                    "self_destruct_type": NSNull()]
        default:
            return ["@type": "inputMessageDocument",
                    "document": ["@type": "inputDocument", "document": lf, "thumbnail": NSNull(),
                                 "disable_content_type_detection": false],
                    "caption": caption]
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
        var duration = 0
        var width = 0
        var height = 0
        var audioTitle = ""
        var audioPerformer = ""
        var waveform = ""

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
                width = Int(s.int64("width") ?? 0)
                height = Int(s.int64("height") ?? 0)
            }
        case "messageVideo":
            caption = textOf(content["caption"])
            kind = "视频"
            if let v = content["video"] as? [String: Any] {
                fileInfo(v, fallbackExt: "mp4")
                duration = Int(v.int64("duration") ?? 0)
                width = Int(v.int64("width") ?? 0)
                height = Int(v.int64("height") ?? 0)
            }
        case "messageAnimation":
            caption = textOf(content["caption"])
            kind = "动图"
            if let a = content["animation"] as? [String: Any] {
                fileInfo(a, fallbackExt: "mp4")
                duration = Int(a.int64("duration") ?? 0)
                width = Int(a.int64("width") ?? 0)
                height = Int(a.int64("height") ?? 0)
            }
        case "messageDocument":
            caption = textOf(content["caption"])
            kind = "文件"
            if let d = content["document"] as? [String: Any] { fileInfo(d, fallbackExt: "bin") }
        case "messageAudio":
            caption = textOf(content["caption"])
            kind = "音频"
            if let a = content["audio"] as? [String: Any] {
                fileInfo(a, fallbackExt: "mp3")
                duration = Int(a.int64("duration") ?? 0)
                audioTitle = a["title"] as? String ?? ""
                audioPerformer = a["performer"] as? String ?? ""
            }
        case "messageVoiceNote":
            caption = textOf(content["caption"])
            kind = "语音"
            if let v = content["voice_note"] as? [String: Any] {
                fileInfo(v, fallbackExt: "ogg")
                duration = Int(v.int64("duration") ?? 0)
                waveform = v["waveform"] as? String ?? ""
            }
        case "messageVideoNote":
            kind = "圆视频"
            if let v = content["video_note"] as? [String: Any] {
                fileInfo(v, fallbackExt: "mp4")
                duration = Int(v.int64("duration") ?? 0)
                width = Int(v.int64("length") ?? 0)
            }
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
                           canForward: canForward, canCopy: canCopy,
                           contentType: type, duration: duration, width: width, height: height,
                           audioTitle: audioTitle, audioPerformer: audioPerformer, waveform: waveform)
    }

    private func sanitize(_ s: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = s.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "file" : String(cleaned.prefix(120))
    }
}
