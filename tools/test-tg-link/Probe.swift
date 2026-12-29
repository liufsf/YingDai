import Foundation

private enum Case: String, CaseIterable {
    case single, privateAlbum, missing, nullMessage, emptyObject

    var link: String {
        self == .privateAlbum ? "https://t.me/c/314159265/2154" :
            "https://t.me/fictional_probe_channel/2154?single"
    }
}

// Deliberately neither the public post number nor (2154 << 20).
private let anchor: Int64 = 8_912_371_712
private let peer: Int64 = -1_000_987_654_321 // not derived from the /c/ component
private let sibling = anchor + 1_048_576
private let album: Int64 = 73
private let title = "Offline fixture channel"

private func check(_ ok: Bool, _ reason: String) {
    guard !ok else { return }
    FileHandle.standardError.write(Data("FAIL: \(reason)\n".utf8))
    exit(1)
}

private func message(_ id: Int64, _ group: Int64) -> [String: Any] {
    ["@type": "message", "id": id, "chat_id": peer, "media_album_id": String(group),
     "content": ["@type": "messagePhoto", "photo": ["@type": "photo", "sizes": []],
                 "caption": ["@type": "formattedText", "text": "fixture", "entities": []]] as [String: Any]]
}

// Linked in place of TdClient.swift. Unexpected requests fail even inside an engine `try?`.
actor TdClient {
    static let shared = TdClient()
    private var scenario = Case.single
    private var calls: [String] = []
    private var properties: [Int64] = []

    fileprivate func start(_ value: Case) {
        scenario = value
        calls = []
        properties = []
    }

    func request(_ raw: [String: Any], timeout: TimeInterval = 60) async throws -> [String: Any] {
        let type = raw["@type"] as? String ?? "<missing @type>"
        calls.append(type)
        let label = "\(scenario.rawValue): \(type)"
        if type != "getMessageLinkInfo" {
            check(raw.int64("chat_id") == peer, "\(label): expected TDLib chat_id")
        }
        switch type {
        case "getMessageLinkInfo":
            check(raw["url"] as? String == scenario.link, "\(label): full URL changed")
            var info: [String: Any] = ["@type": "messageLinkInfo", "chat_id": peer,
                                       "for_album": scenario == .privateAlbum]
            switch scenario {
            case .single, .privateAlbum: info["message"] = message(anchor, album)
            case .missing: break
            case .nullMessage: info["message"] = NSNull()
            case .emptyObject: info["message"] = [String: Any]()
            }
            return info
        case "getChat":
            return ["@type": "chat", "id": peer, "title": title]
        case "getChatHistory":
            check(scenario == .privateAlbum, "\(label): must not scan history for a single link")
            check(raw.int64("from_message_id") == anchor, "\(label): expected internal anchor ID")
            return ["@type": "messages", "messages": [message(sibling, album), message(anchor, album),
                                                       message(anchor - 1_048_576, album + 1)]]
        case "getMessageProperties":
            let id = raw.int64("message_id") ?? 0
            check(id == anchor || (scenario == .privateAlbum && id == sibling),
                  "\(label): wrong internal ID \(id)")
            properties.append(id)
            return ["@type": "messageProperties", "can_be_forwarded": id == sibling,
                    "can_be_copied": id == anchor]
        default:
            check(false, "\(label): unexpected request")
            return [:]
        }
    }

    func requestChecked(_ raw: [String: Any], timeout: TimeInterval = 60) async throws -> [String: Any] {
        try await request(raw, timeout: timeout) // All scripted replies are TDLib success envelopes.
    }

    fileprivate func verify(_ ids: [Int64]) {
        check(calls.filter { $0 == "getMessageLinkInfo" }.count == 1, "\(scenario): expected one link lookup")
        check(properties.sorted() == ids.sorted(), "\(scenario): property lookups \(properties)")
        if !ids.isEmpty { check(calls.contains("getChat"), "\(scenario): no chat title lookup") }
        check(calls.contains("getChatHistory") == (scenario == .privateAlbum), "\(scenario): history gate")
    }
}

@main
private enum Probe {
    static func main() async {
        let engine = ArchiveEngine.shared
        for test in Case.allCases {
            await TdClient.shared.start(test)
            guard let link = engine.parseMessageLink(test.link) else {
                check(false, "\(test): parser rejected fixture URL"); return
            }
            let ids: [Int64]
            switch test {
            case .single: ids = [anchor]
            case .privateAlbum: ids = [anchor, sibling]
            case .missing, .nullMessage, .emptyObject: ids = []
            }
            do {
                let result = try await engine.fetchMessage(link: link)
                check(!ids.isEmpty, "\(test): empty message incorrectly reported success")
                check(result.chatId == peer && result.chatTitle == title, "\(test): wrong chat or title")
                check(result.messages.map(\.messageId).sorted() == ids, "\(test): incorrect message IDs or duplicates")
                for m in result.messages {
                    check(m.chatId == peer && m.canForward == (m.messageId == sibling) &&
                          m.canCopy == (m.messageId == anchor), "\(test): wrong permissions or chat for \(m.messageId)")
                }
            } catch {
                check(ids.isEmpty, "\(test): unexpected error: \(error)")
            }
            await TdClient.shared.verify(ids)
            print("PASS \(test.rawValue)")
        }
    }
}
