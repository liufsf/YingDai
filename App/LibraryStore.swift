import Foundation
import Combine

@MainActor final class LibraryStore: ObservableObject {
    /// Single instance shared by the app and Shortcuts actions so both see one state.
    static let shared = LibraryStore()
    @Published private(set) var movies: [Movie] = []
    @Published var settings = AppSettings()
    @Published private(set) var tasks: [DownloadTask] = []
    @Published var isDemo: Bool = true {
        didSet {
            UserDefaults.standard.set(isDemo, forKey: "demo")
            tasks = isDemo ? Self.demoTasks : []
        }
    }
    @Published var lastError: String?
    private let directory: URL
    private var movieFile: URL { directory.appendingPathComponent("movies.json") }
    private var settingsFile: URL { directory.appendingPathComponent("settings.json") }
    private var storageReadable = true
    private var imported: Set<String> = []
    private let groupID = "group.best.liu.yingdai"
    init() {
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YingDai", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: movieFile.path) {
                movies = try JSONDecoder().decode([Movie].self, from: Data(contentsOf: movieFile))
            }
            if FileManager.default.fileExists(atPath: settingsFile.path) {
                settings = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: settingsFile))
            }
        } catch {
            storageReadable = false
            lastError = "本地数据读取失败，已锁定写入以保留原文件：\(error.localizedDescription)"
        }
        if UserDefaults.standard.object(forKey: "demo") != nil {
            isDemo = UserDefaults.standard.bool(forKey: "demo")
        }
        imported = Set(UserDefaults.standard.stringArray(forKey: "importedShares") ?? [])
        tasks = isDemo ? Self.demoTasks : []
    }
    func add(title: String, source: String) throws {
        guard storageReadable else { throw AppError.message("原始数据读取异常，已禁止覆盖。请先备份并恢复数据。") }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw AppError.message("请填写片名") }
        guard clean.count <= 500, source.count <= 8000 else { throw AppError.message("分享内容过长，请精简后再保存") }
        var next = movies
        next.insert(Movie(title: clean, source: source, accent: movies.count % 4), at: 0)
        try JSONEncoder().encode(next).write(to: movieFile, options: [.atomic, .completeFileProtection])
        movies = next
    }
    func saveSettings() throws {
        guard storageReadable else { throw AppError.message("原始数据读取异常，已禁止覆盖。请先备份并恢复数据。") }
        try JSONEncoder().encode(settings).write(to: settingsFile, options: [.atomic, .completeFileProtection])
    }
    func clearError() { lastError = nil }
    func importShares() {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else { return }
        let inbox = container.appendingPathComponent("Inbox", isDirectory: true)
        guard FileManager.default.fileExists(atPath: inbox.path) else { return }
        do {
            let files = try FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "json" && !imported.contains(file.lastPathComponent) {
                let draft = try JSONDecoder().decode(SharedDraft.self, from: Data(contentsOf: file))
                try add(title: draft.title, source: draft.source)
                imported.insert(file.lastPathComponent)
                UserDefaults.standard.set(Array(imported), forKey: "importedShares")
            }
        } catch { lastError = "导入分享失败：\(error.localizedDescription)" }
    }
    func refresh() async {
        if isDemo { tasks = Self.demoTasks; return }
        let currentSettings = settings
        do {
            let fetched: [DownloadTask] = try await APIClient(settings: currentSettings).gateway(path: ["v1", "tasks"])
            guard !isDemo else { return }
            tasks = fetched
        } catch { lastError = "刷新失败，已保留上次任务快照：\(error.localizedDescription)" }
    }
    func search(_ query: String) async throws -> [SearchResult] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }
        if isDemo {
            return [SearchResult(id: "demo-1", title: clean + " · 示例资源", quality: "2160p · HDR", size: "18.6 GB", provider: "演示数据（不可下载）"),
                SearchResult(id: "demo-2", title: clean + " · 示例资源", quality: "1080p", size: "5.2 GB", provider: "演示数据（不可下载）")]
        }
        return try await APIClient(settings: settings).gateway(path: ["v1", "search"], query: [.init(name: "q", value: clean)])
    }
    func checkLibrary(_ movie: Movie) async throws -> Bool {
        guard storageReadable else { throw AppError.message("片单读取异常，已禁止覆盖原文件") }
        guard !isDemo else { throw AppError.message("演示模式不查询真实媒体库；请到设置关闭演示并配置 Emby") }
        let api = APIClient(settings: settings)
        let found: Bool
        if let tmdbID = movie.tmdbID { found = try await api.checkMedia(id: tmdbID) }
        else { found = try await api.checkLibrary(title: movie.title) }
        guard !isDemo else { throw AppError.message("模式已切换，请重新查询") }
        if let index = movies.firstIndex(where: { $0.id == movie.id }) {
            var next = movies
            next[index].isInLibrary = found
            try JSONEncoder().encode(next).write(to: movieFile, options: [.atomic, .completeFileProtection])
            movies = next
        }
        return found
    }
    func submit(_ result: SearchResult) async throws {
        guard !isDemo, !result.id.hasPrefix("demo-") else { throw AppError.message("这是示例资源，不会触发下载。请先配置真实资源网关") }
        let task = try await APIClient(settings: settings).submit(resourceID: result.id)
        if !isDemo, !tasks.contains(where: { $0.id == task.id }) { tasks.insert(task, at: 0) }
    }
    func movieCandidates(_ query: String) async throws -> [MediaInfo] {
        if isDemo { return [Self.demoMedia] }
        return try await APIClient(settings: settings).gateway(path: ["v1", "movies", "search"], query: [.init(name: "q", value: query)])
    }
    func movieDetails(_ id: Int) async throws -> MediaInfo {
        if isDemo { return Self.demoMedia }
        return try await APIClient(settings: settings).gateway(path: ["v1", "movies", String(id)])
    }
    func movieResources(_ id: Int) async throws -> [SearchResult] {
        if isDemo {
            return [SearchResult(id: "demo-upgrade-1", title: "演示资源 · 非真实下载", quality: "2160p", size: "18.6 GB", provider: "演示 · 不可提交", panType: "115", resolution: ["2160p"], sourceTags: ["演示"], unlockPoints: 0, sizeGiB: 18.6),
                    SearchResult(id: "demo-upgrade-2", title: "演示资源 · 非真实下载", quality: "1080p", size: "5.2 GB", provider: "演示 · 不可提交", panType: "magnet", resolution: ["1080p"], unlockPoints: nil, sizeGiB: 5.2)]
        }
        return try await APIClient(settings: settings).gateway(path: ["v1", "movies", String(id), "resources"])
    }
    func checkMedia(_ media: MediaInfo) async throws -> Bool {
        guard !isDemo else { throw AppError.message("演示模式不访问真实媒体库") }
        return try await APIClient(settings: settings).checkMedia(id: media.id)
    }
    func saveMedia(_ media: MediaInfo) throws {
        guard !isDemo else { throw AppError.message("演示资料不会写入真实收藏片单") }
        guard storageReadable else { throw AppError.message("原始数据读取异常，禁止覆盖片单") }
        guard !movies.contains(where: { $0.tmdbID == media.id && ($0.kind ?? .movie) == (media.kind ?? .movie) }) else { throw AppError.message("这部影片已在影袋中") }
        var next = movies
        let kind = media.kind ?? .movie
        next.insert(Movie(title: media.title, source: "https://www.themoviedb.org/\(kind.rawValue)/\(media.id)", kind: kind, tmdbID: media.id, backdropURL: media.backdropURL, posterURL: media.posterURL), at: 0)
        try JSONEncoder().encode(next).write(to: movieFile, options: [.atomic, .completeFileProtection])
        movies = next
    }
    func capabilities() async throws -> GatewayCapabilities {
        if isDemo { return GatewayCapabilities(library: false, search: true, submit: false, paidUnlock: false, progress: "demo", version: "演示") }
        return try await APIClient(settings: settings).gateway(path: ["v1", "capabilities"])
    }
    func prepareSubmission(mediaID: Int, resourceID: String, destinationID: String) async throws -> SubmissionQuote {
        guard !isDemo else { throw AppError.message("演示模式禁止真实报价和提交") }
        return try await APIClient(settings: settings).prepareSubmission(mediaID: mediaID, resourceID: resourceID, destinationID: destinationID)
    }
    func confirmSubmission(quote: SubmissionQuote, requestID: String) async throws -> SubmissionReceipt {
        guard !isDemo else { throw AppError.message("演示模式禁止真实提交") }
        guard quote.points.isFinite, quote.points >= 0, quote.expiresAt > Date().timeIntervalSince1970 else { throw AppError.message("报价已过期或费用无效，请重新核对") }
        return try await APIClient(settings: settings).confirmSubmission(quote: quote, requestID: requestID)
    }
    func submissionStatus(_ id: String) async throws -> SubmissionReceipt {
        guard !isDemo else { throw AppError.message("演示模式不查询真实任务") }
        return try await APIClient(settings: settings).submissionStatus(id)
    }
    func submissions() async throws -> [SubmissionSummary] {
        guard !isDemo else { throw AppError.message("演示模式不查询真实提交") }
        return try await APIClient(settings: settings).submissions()
    }
    func tvCandidates(_ query: String) async throws -> [MediaInfo] {
        if isDemo { return [Self.demoTV] }
        return try await APIClient(settings: settings).tvSearch(query)
    }
    func tvDetails(_ id: Int) async throws -> MediaInfo {
        if isDemo { return Self.demoTV }
        return try await APIClient(settings: settings).tvDetails(id)
    }
    func tvResources(_ id: Int, season: Int?) async throws -> [SearchResult] {
        if isDemo { return try await movieResources(id) }
        return try await APIClient(settings: settings).tvResources(id, season: season)
    }
    // MARK: - Shortcuts helpers

    func libraryContainsForIntent(title: String) async throws -> Bool {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw AppError.message("片名不能为空") }
        guard !isDemo else { throw AppError.message("演示模式不查询真实媒体库") }
        return try await APIClient(settings: settings).checkLibrary(title: clean)
    }

    /// Resolve one title to its best match plus the current resource list (read-only).
    func resolveForIntent(query: String, kind: MediaKind, season: Int?) async throws -> (media: MediaInfo, items: [SearchResult]) {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw AppError.message("片名不能为空") }
        guard !isDemo else { throw AppError.message("演示模式不能用于快捷指令的搜索与提交") }
        let candidates = kind == .tv ? try await tvCandidates(clean) : try await movieCandidates(clean)
        guard let best = candidates.first else { throw AppError.message("没有找到匹配的\(kind.label)：\(clean)") }
        let items = kind == .tv ? try await tvResources(best.id, season: season) : try await movieResources(best.id)
        guard !items.isEmpty else { throw AppError.message("\(best.title) 暂无可用资源") }
        return (best, items)
    }

    func confirmSubmission(quoteID: String, points: Double, requestID: String) async throws -> SubmissionReceipt {
        guard !isDemo else { throw AppError.message("演示模式禁止真实提交") }
        guard points.isFinite, points >= 0 else { throw AppError.message("费用无效，已拒绝提交") }
        return try await APIClient(settings: settings).confirmSubmission(quoteID: quoteID, points: points, requestID: requestID)
    }

    func connectionReport() async -> [String] {
        guard !isDemo else { return ["演示模式：未连接真实服务"] }
        let api = APIClient(settings: settings)
        var report: [String] = []
        do { let c = try await capabilities(); report.append("网关：\(c.version ?? "旧版") · 查库\(c.library ? "可用" : "不可用") · 搜索\(c.search ? "可用" : "不可用") · 提交关闭") }
        catch { report.append("网关连接失败：\(error.localizedDescription)") }
        do { let _: [DownloadTask] = try await api.gateway(path: ["v1", "tasks"]); report.append("任务：读取成功") }
        catch { report.append("任务读取失败：\(error.localizedDescription)") }
        do { let _: Bool = try await api.checkLibrary(title: "星际穿越"); report.append("Emby：授权查询成功（不代表该影片存在）") }
        catch { report.append("Emby查询失败：\(error.localizedDescription)") }
        do { let _: [MediaInfo] = try await api.gateway(path: ["v1", "movies", "search"], query: [.init(name: "q", value: "星际穿越")]); report.append("影片搜索：读取成功") }
        catch { report.append("影片搜索失败：\(error.localizedDescription)") }
        return report
    }
    private static let demoTV = MediaInfo(id: 1396, title: "绝命毒师（演示）", originalTitle: "Breaking Bad", year: "2008", overview: "界面演示用的剧集资料，用于预览季选择与剧集资源，不会请求网络或提交下载。", kind: .tv, seasons: [SeasonInfo(number: 1, name: "第 1 季", episodes: 7, airYear: "2008"), SeasonInfo(number: 2, name: "第 2 季", episodes: 13, airYear: "2009")])
    private static let demoMedia = MediaInfo(id: 157336, title: "星际穿越（演示）", originalTitle: "Interstellar", year: "2014", overview: "这是一份界面演示资料，用于预览横向封面、影片简介和资源筛选，不会请求网络或提交下载。真实电影资料将在关闭演示并连接网关后获取。", rating: nil, runtime: nil, genres: ["演示"])
    private struct SharedDraft: Codable { let title: String; let source: String }
    private static let demoTasks = [
        DownloadTask(id: "demo-task-1", title: "星际穿越（示例）", status: "演示 · 下载中", progress: 0.68),
        DownloadTask(id: "demo-task-2", title: "沙丘（示例）", status: "演示 · 已入库", progress: 1)
    ]
}
