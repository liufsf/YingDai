import Foundation
import Combine

@MainActor final class LibraryStore: ObservableObject {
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
        do {
            let fetched: [DownloadTask] = try await APIClient(settings: settings).gateway(path: ["v1", "tasks"])
            guard !isDemo else { return }
            tasks = fetched
        } catch { tasks = []; lastError = error.localizedDescription }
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
        guard !isDemo else { throw AppError.message("演示模式不查询真实媒体库；请到设置关闭演示并配置 Emby") }
        let found = try await APIClient(settings: settings).checkLibrary(title: movie.title)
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
    private struct SharedDraft: Codable { let title: String; let source: String }
    private static let demoTasks = [
        DownloadTask(id: "demo-task-1", title: "星际穿越（示例）", status: "演示 · 下载中", progress: 0.68),
        DownloadTask(id: "demo-task-2", title: "沙丘（示例）", status: "演示 · 已入库", progress: 1)
    ]
}
