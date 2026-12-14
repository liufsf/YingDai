import AppIntents
import Foundation

// MARK: - Shared vocabulary

enum YDMediaKind: String, AppEnum {
    case movie
    case tv

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "类型")
    static var caseDisplayRepresentations: [YDMediaKind: DisplayRepresentation] = [
        .movie: "电影",
        .tv: "剧集"
    ]
    var mediaKind: MediaKind { self == .movie ? .movie : .tv }
}

enum YDDestination: String, AppEnum {
    case chineseMovies = "chinese-movies"
    case foreignMovies = "foreign-movies"
    case animatedMovies = "animated-movies"
    case chineseTV = "chinese-tv"
    case westernTV = "western-tv"
    case asianTV = "asian-tv"
    case documentaries = "documentaries"
    case variety = "variety"

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "保存目录")
    static var caseDisplayRepresentations: [YDDestination: DisplayRepresentation] = [
        .chineseMovies: "华语电影",
        .foreignMovies: "外语电影",
        .animatedMovies: "动画电影",
        .chineseTV: "国产剧",
        .westernTV: "欧美剧",
        .asianTV: "日韩剧",
        .documentaries: "纪录片",
        .variety: "综艺"
    ]
}

private func ydPointsText(_ value: Double) -> String {
    value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
}

// MARK: - 收片

struct AddToPocketIntent: AppIntent {
    static var title: LocalizedStringResource = "收进影袋"
    static var description = IntentDescription("把片名与来源链接加入影袋的收片清单，不会搜索、解锁或下载。")
    static var openAppWhenRun = false

    @Parameter(title: "片名") var title: String
    @Parameter(title: "来源链接") var source: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = LibraryStore.shared
        try store.add(title: title, source: source ?? "")
        return .result(dialog: "已收进影袋：\(title)")
    }
}

// MARK: - 查库

struct CheckLibraryIntent: AppIntent {
    static var title: LocalizedStringResource = "查库"
    static var description = IntentDescription("查询这部片是否已在 Emby 媒体库中，只读。")
    static var openAppWhenRun = false

    @Parameter(title: "片名") var title: String

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = LibraryStore.shared
        guard !store.isDemo else {
            return .result(dialog: "当前是演示模式，快捷指令不会查库。请先在影袋设置里关闭演示模式。")
        }
        let found = try await store.libraryContainsForIntent(title: title)
        let verdict = found ? "已在 Emby 库中：\(title)" : "库里还没有：\(title)"
        return .result(dialog: "\(verdict)")
    }
}

// MARK: - 搜资源

struct SearchResourcesIntent: AppIntent {
    static var title: LocalizedStringResource = "搜资源"
    static var description = IntentDescription("按片名列出可用资源与所需积分，只读，不会解锁或扣费。")
    static var openAppWhenRun = false

    @Parameter(title: "片名") var query: String
    @Parameter(title: "类型") var kind: YDMediaKind?
    @Parameter(title: "季（仅剧集，留空为全部季）") var season: Int?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = LibraryStore.shared
        let chosen: YDMediaKind = kind ?? .movie
        let resolved = try await store.resolveForIntent(query: query, kind: chosen.mediaKind, season: chosen == .tv ? season : nil)
        let lines = resolved.items.prefix(8).enumerated().map { index, item -> String in
            var parts = ["\(index + 1).", item.quality.isEmpty ? "未知画质" : item.quality]
            if !item.size.isEmpty { parts.append(item.size) }
            if let points = item.unlockPoints { parts.append("需 \(ydPointsText(points)) 积分") }
            let pan = item.panType ?? ""
            parts.append(pan.isEmpty ? "未知网盘" : pan)
            return parts.joined(separator: " · ")
        }
        let summary = "\(resolved.media.title) 共 \(resolved.items.count) 个资源：\n" + lines.joined(separator: "\n")
        return .result(dialog: "\(summary)")
    }
}

// MARK: - 获取报价（只读，不解锁）

struct QuoteSubmissionIntent: AppIntent {
    static var title: LocalizedStringResource = "获取报价"
    static var description = IntentDescription("向服务端核对该资源的当前费用，返回报价文本；此步不会扣费。把返回文本作为“确认提交”的输入。")
    static var openAppWhenRun = false

    @Parameter(title: "片名") var query: String
    @Parameter(title: "类型") var kind: YDMediaKind?
    @Parameter(title: "季（仅剧集，留空为全部季）") var season: Int?
    @Parameter(title: "第几个资源", default: 1) var index: Int
    @Parameter(title: "保存目录") var destination: YDDestination

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let store = LibraryStore.shared
        let chosen: YDMediaKind = kind ?? .movie
        let resolved = try await store.resolveForIntent(query: query, kind: chosen.mediaKind, season: chosen == .tv ? season : nil)
        guard index >= 1, index <= resolved.items.count else {
            return .result(value: "", dialog: "资源序号超出范围：只有 \(resolved.items.count) 个资源。")
        }
        let item = resolved.items[index - 1]
        let quote = try await store.prepareSubmission(mediaID: resolved.media.id, resourceID: item.id,
                                                      destinationID: destination.rawValue)
        let text = """
        报价 quoteId=\(quote.quoteId) points=\(ydPointsText(quote.points))
        \(quote.title) → \(quote.destination.label)（\(quote.destination.path)）
        费用 \(ydPointsText(quote.points)) 积分 · \(quote.alreadyUnlocked ? "该资源已解锁，本次不再扣费" : "确认后将扣除积分")
        有效期至 \(Date(timeIntervalSince1970: quote.expiresAt).formatted(date: .omitted, time: .standard))
        """
        return .result(value: text, dialog: "\(quote.title) → \(quote.destination.label)，费用 \(ydPointsText(quote.points)) 积分。确认后再运行“确认提交”。")
    }
}

// MARK: - 确认提交（唯一会扣费的动作）

struct SubmitQuoteIntent: AppIntent {
    static var title: LocalizedStringResource = "确认提交"
    static var description = IntentDescription("使用“获取报价”返回的文本提交转存。积分必须与报价完全一致，否则拒绝执行；同一报价不会重复扣费。")
    static var openAppWhenRun = false

    @Parameter(title: "报价文本") var quoteText: String
    @Parameter(title: "确认扣除积分") var confirmedPoints: Double

    private func parse(_ text: String) -> (quoteId: String, points: Double)? {
        let parts = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
        var id: String?
        var points: Double?
        for part in parts {
            if part.hasPrefix("quoteId=") {
                let value = String(part.dropFirst("quoteId=".count))
                if !value.isEmpty { id = value }
            } else if part.hasPrefix("points=") {
                points = Double(String(part.dropFirst("points=".count)))
            }
        }
        guard let quoteId = id, let quotePoints = points, quotePoints.isFinite, quotePoints >= 0 else { return nil }
        return (quoteId, quotePoints)
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = LibraryStore.shared
        guard let parsed = parse(quoteText) else {
            return .result(dialog: "没有读到有效报价。请先运行“获取报价”，把它的输出作为这里的输入。")
        }
        guard confirmedPoints.isFinite, confirmedPoints >= 0, abs(confirmedPoints - parsed.points) < 0.001 else {
            return .result(dialog: "积分与报价不一致（报价 \(ydPointsText(parsed.points))），已拒绝提交，未产生任何扣费。")
        }
        let receipt = try await store.confirmSubmission(quoteID: parsed.quoteId, points: parsed.points,
                                                        requestID: UUID().uuidString)
        return .result(dialog: "\(receipt.title) 已提交到 \(receipt.destination.label)。任务号 \(String(receipt.taskId.prefix(8)))，可在影袋进度页自动跟踪。")
    }
}

// MARK: - 查任务状态

struct TaskStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "查任务状态"
    static var description = IntentDescription("按任务号或请求 ID 查询 115 的真实转存状态，只读。")
    static var openAppWhenRun = false

    @Parameter(title: "任务号或请求 ID") var identifier: String

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = LibraryStore.shared
        let receipt = try await store.submissionStatus(identifier.trimmingCharacters(in: .whitespacesAndNewlines))
        let stage: String
        switch receipt.liveStatus {
        case "success": stage = "115 已转存成功" + (receipt.livePath.map { " · 保存到 \($0)" } ?? "")
        case "failed": stage = "115 转存失败" + (receipt.liveMessage.map { " · \($0)" } ?? "")
        case "running": stage = "115 正在处理"
        case "pending": stage = "115 排队中"
        default: stage = receipt.status
        }
        return .result(dialog: "\(receipt.title)：\(stage)")
    }
}

// MARK: - Shortcuts / Siri 短语

struct YingDaiShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddToPocketIntent(),
                    phrases: ["用\(.applicationName)收片", "用\(.applicationName)收进影袋"],
                    shortTitle: "收进影袋",
                    systemImageName: "bookmark")
        AppShortcut(intent: CheckLibraryIntent(),
                    phrases: ["用\(.applicationName)查库"],
                    shortTitle: "查库",
                    systemImageName: "magnifyingglass")
        AppShortcut(intent: SearchResourcesIntent(),
                    phrases: ["用\(.applicationName)搜资源"],
                    shortTitle: "搜资源",
                    systemImageName: "list.bullet")
        AppShortcut(intent: TaskStatusIntent(),
                    phrases: ["用\(.applicationName)查任务状态"],
                    shortTitle: "查任务状态",
                    systemImageName: "arrow.triangle.2.circlepath")
    }
}
