import SwiftUI
import UIKit
import Foundation

// iOS 17+, Swift 5. Submission writes require an explicit final user confirmation.
@MainActor
struct YDSearchView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var query: String
    @State private var kind: MediaKind = .movie        // 电影 / 剧集（分段控件）
    @State private var season: Int?                    // nil = 全部季（仅剧集有效）
    @State private var recent = Array((UserDefaults.standard.stringArray(forKey: "YD.search.recent") ?? []).prefix(10))
    @State private var candidates: [MediaInfo] = []
    @State private var movie: MediaInfo?
    @State private var resources: [SearchResult] = []
    @State private var searched = false
    @State private var searching = false
    @State private var loadingDetails = false
    @State private var loadingResources = false
    @State private var checking = false
    @State private var checked: Bool?
    @State private var saved = false
    @State private var detailError: String?
    @State private var resourceError: String?
    @State private var error: String?
    @State private var notice: String?
    @State private var selectedResource: SearchResult?
    @State private var selectedResourceMediaID: Int?
    @State private var submissionInFlight = false
    @State private var resolution = "全部"
    @State private var pan = "全部"
    @State private var freeOnly = false
    @State private var sort = "默认"
    @State private var generation = UUID()
    @State private var resourceGeneration = UUID()
    @State private var candidateTask: Task<Void, Never>?
    @State private var detailTask: Task<Void, Never>?
    @State private var resourceTask: Task<Void, Never>?
    @State private var checkTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    init(initialQuery: String = "") { _query = State(initialValue: initialQuery) }

    var body: some View {
        ZStack {
            YDBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    kindPicker
                    searchBox
                    Label(store.isDemo ? "演示模式 · 示例数据，图片及服务均不联网" : "只读搜索 · 仅保存本地目录，本版本禁止提交",
                          systemImage: store.isDemo ? "sparkles" : "lock.shield")
                        .font(.caption).foregroundStyle(YDTheme.gold)
                    if let notice { Text(notice).font(.caption).foregroundStyle(YDTheme.success) }
                    if searching { ProgressView("正在搜索 TMDB 候选…").tint(YDTheme.gold) }
                    if let movie {
                        Button { backToCandidates() } label: { Label("返回候选（\(candidates.count)）", systemImage: "chevron.left") }
                            .tint(YDTheme.gold)
                        movieSection(movie)
                        resourcesSection
                    } else if !candidates.isEmpty { candidateList }
                    else if searched && !searching {
                        YDEmptyState(symbol: kind == .movie ? "film" : "tv",
                                     title: kind == .movie ? "未找到影片" : "未找到剧集",
                                     message: "请尝试原名、其他译名或更短的片名。")
                    } else if !searching { recentSection }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(YDTheme.text)
        .navigationTitle(kind == .movie ? "搜索影片" : "搜索剧集")
        .navigationBarTitleDisplayMode(.large)
        .ydErrorAlert($error)
        .sheet(item: $selectedResource) { result in
            YDResourceDestinationSheet(mediaID: movie?.id ?? 0, resource: result, inFlight: $submissionInFlight) { message in notice = message }
                .environmentObject(store)
        }
        .onChange(of: store.isDemo) { _, _ in reset() }
        .onChange(of: store.settings.gatewayURL) { _, _ in reset() }
        .onChange(of: store.settings.embyURL) { _, _ in reset() }
        .onChange(of: store.settings.embyUserID) { _, _ in reset() }
        .onDisappear { cancelWork() }
    }

    private var kindPicker: some View {
        Picker("内容类型", selection: kindBinding) {
            ForEach(MediaKind.allCases) { option in
                Text(option.label).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("内容类型")
    }

    private var searchBox: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("寻找下一场光影。").font(.title2.bold())
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(YDTheme.gold)
                TextField(kind == .movie ? "片名 / 原名" : "剧名 / 原名", text: $query)
                    .focused($focused).submitLabel(.search).autocorrectionDisabled()
                    .onSubmit { search() }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("清空搜索词")
                }
            }
            .padding(14).background(YDTheme.surface, in: RoundedRectangle(cornerRadius: 14))
            Button(action: search) { Text(searchButtonTitle) }
                .buttonStyle(YDPrimaryButtonStyle())
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var searchButtonTitle: String {
        if searching { return "重新搜索" }
        return kind == .movie ? "搜索影片" : "搜索剧集"
    }

    // 切换电影 / 剧集：取消旧任务并清空候选，绝不把上一个模式的结果留在界面上。
    private var kindBinding: Binding<MediaKind> {
        Binding(get: { kind }, set: { next in
            guard next != kind else { return }
            kind = next
            switchKind()
        })
    }

    private func switchKind() {
        season = nil
        guard !submissionInFlight else { return }  // 提交弹窗进行中不打断（此时界面被弹窗遮挡）
        reset()
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近搜索").font(.headline)
                Spacer()
                Button("清空", role: .destructive) {
                    recent = []; UserDefaults.standard.removeObject(forKey: "YD.search.recent")
                }.disabled(recent.isEmpty)
            }
            ForEach(recent, id: \.self) { term in
                Button { query = term; search() } label: {
                    HStack { Image(systemName: "clock"); Text(term); Spacer(); Image(systemName: "arrow.up.left") }
                        .font(.subheadline).padding(.vertical, 6)
                }.tint(YDTheme.muted)
            }
            if recent.isEmpty { Text("输入片名后搜索；单个候选自动打开，多个候选由你确认。").font(.subheadline).foregroundStyle(YDTheme.muted) }
        }
    }

    private var candidateList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind == .movie ? "选择正确影片 · \(candidates.count) 部" : "选择正确剧集 · \(candidates.count) 部")
                .font(.headline)
            ForEach(candidates) { item in
                Button { choose(item) } label: {
                    YDCard {
                        HStack(alignment: .top) {
                            Image(systemName: isTV(item) ? "tv" : "film").foregroundStyle(YDTheme.gold)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(item.title).font(.headline)
                                    if isTV(item) { YDBadge(text: MediaKind.tv.label) }
                                }
                                if let original = item.originalTitle, !original.isEmpty { Text(original).font(.caption) }
                                Text(candidateMeta(item)).font(.caption).foregroundStyle(YDTheme.muted)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                        }
                    }
                }.buttonStyle(.plain)
            }
        }
    }

    private func candidateMeta(_ item: MediaInfo) -> String {
        let year: String
        if let value = item.year, !value.isEmpty { year = value } else { year = "年份未知" }
        return isTV(item) ? "首播 \(year) · TMDB \(item.id)" : "\(year) · TMDB \(item.id)"
    }

    private func movieSection(_ item: MediaInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            YDSearchBackdrop(rawURL: item.backdropURL, isDemo: store.isDemo)
            YDSearchMovieInfo(movie: item).id(item.id)
            if isTV(item), let seasons = item.seasons, !seasons.isEmpty {
                seasonSection(item, seasons: seasons)
            }
            if loadingDetails { ProgressView(isTV(item) ? "正在加载剧集详情…" : "正在加载影片详情…") }
            if let detailError {
                Text(detailError).font(.caption).foregroundStyle(YDTheme.muted)
                Button(isTV(item) ? "重试剧集详情" : "重试影片详情") { loadDetails(item) }.tint(YDTheme.gold)
            }
            HStack(spacing: 12) {
                Button(saved ? "已收片到本地" : "收片到本地") {
                    guard !store.isDemo else { error = "演示资料不会写入真实收藏片单"; return }
                    do { try store.saveMedia(item); saved = true; notice = "已收片到本地，未提交下载" }
                    catch { self.error = YDSearchFormat.message(error) }
                }.buttonStyle(.bordered).disabled(store.isDemo || saved || loadingDetails || detailError != nil)
                Button(checking ? "正在查库…" : "TMDB 精准查库") { check(item) }
                    .buttonStyle(.bordered).disabled(store.isDemo || checking || loadingDetails || detailError != nil)
            }.tint(YDTheme.gold)
            if store.isDemo {
                Text("演示资料不写入真实片单，不查询真实媒体库。").font(.caption).foregroundStyle(YDTheme.muted)
            }
            Text("影片资料与图片来自 TMDB，本应用未经 TMDB 认可或认证。")
                .font(.caption2).foregroundStyle(YDTheme.muted)
            if let checked {
                Text(store.isDemo ? "示例查库结果：\(checked ? "库内已有" : "库内未找到")，未查询真实媒体库"
                     : (checked ? "TMDB 精准匹配：库内已有" : "TMDB 精准匹配：库内未找到"))
                    .font(.caption).foregroundStyle(YDTheme.muted)
            }
        }
    }

    // 剧集专用：选择季（.menu）。切换季即用新的 season 重新加载资源。
    private func seasonSection(_ item: MediaInfo, seasons: [SeasonInfo]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("选择季", selection: seasonBinding) {
                Text("全部季").tag(Int?.none)
                ForEach(seasons) { info in
                    Text(seasonTitle(info)).tag(Int?.some(info.number))
                }
            }
            .pickerStyle(.menu)
            .tint(YDTheme.gold)
            Text(seasonSummary(seasons)).font(.caption).foregroundStyle(YDTheme.muted)
        }
        .id(item.id)
    }

    private var seasonBinding: Binding<Int?> {
        Binding(get: { season }, set: { next in
            guard next != season else { return }
            season = next
            guard let current = movie, isTV(current) else { return }
            loadResources(current.id)
        })
    }

    private func seasonTitle(_ info: SeasonInfo) -> String {
        let base: String
        if let name = info.name, !name.isEmpty { base = name } else { base = "第 \(info.number) 季" }
        var parts: [String] = []
        if let episodes = info.episodes { parts.append("\(episodes) 集") }
        if let year = info.airYear, !year.isEmpty { parts.append(year) }
        return parts.isEmpty ? base : "\(base)（\(parts.joined(separator: ", "))）"
    }

    private func seasonSummary(_ seasons: [SeasonInfo]) -> String {
        let suffix: String
        if let season { suffix = " · 当前第 \(season) 季，切换后会重新加载该季资源" }
        else { suffix = " · 当前为全部季，切换后会重新加载该季资源" }
        return "共 \(seasons.count) 季" + suffix
    }

    private func isTV(_ item: MediaInfo) -> Bool { (item.kind ?? kind) == .tv }

    private var activeKind: MediaKind {
        guard let movie else { return kind }
        return movie.kind ?? kind
    }

    private var filteredResources: [SearchResult] {
        let filtered = resources.enumerated().filter { _, r in
            let resolutions = (r.resolution ?? []) + [r.quality]
            let matchesResolution = resolution == "全部" || resolutions.contains { YDSearchFormat.resolution($0) == resolution }
            let matchesPan = pan == "全部" || YDSearchFormat.pan(r.panType) == pan
            return matchesResolution && matchesPan && (!freeOnly || r.unlockPoints == 0)
        }
        guard sort != "默认" else { return filtered.map(\.element) }
        return filtered.sorted { a, b in
            let x = YDSearchFormat.size(a.element), y = YDSearchFormat.size(b.element)
            switch (x, y) {
            case let (x?, y?) where x != y: return sort == "大小升序" ? x < y : x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    private var resourcesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("可用资源").font(.headline)
                Spacer()
                if let movie {
                    Button(activeKind == .tv ? "刷新资源 · \(seasonLabel)" : "刷新资源") { loadResources(movie.id) }
                        .disabled(loadingResources)
                }
            }.tint(YDTheme.gold)
            resourceFilters
            if loadingResources {
                ProgressView(activeKind == .tv ? "正在加载剧集资源（不影响剧集详情）…" : "正在加载资源（不影响影片详情）…")
            } else if let resourceError {
                Text(resourceError).font(.subheadline).foregroundStyle(YDTheme.muted)
                Button("单独重试资源") { if let movie { loadResources(movie.id) } }.tint(YDTheme.gold)
            } else if filteredResources.isEmpty {
                Text(resources.isEmpty ? emptyResourceText : "没有符合筛选条件的资源，可调整筛选。")
                    .font(.subheadline).foregroundStyle(YDTheme.muted)
            } else {
                Text("\(filteredResources.count) / \(resources.count) 个版本").font(.caption).foregroundStyle(YDTheme.muted)
                LazyVStack(spacing: 12) {
                    ForEach(filteredResources) { result in
                        YDSearchResourceCard(result: result, isDemo: store.isDemo) { selectedResource = result }
                    }
                }
            }
        }
    }

    private var seasonLabel: String { season.map { "第 \($0) 季" } ?? "全部季" }

    private var emptyResourceText: String {
        activeKind == .tv
            ? "该剧集暂无可用资源（\(seasonLabel)）。TMDB 剧集候选不是下载资源。"
            : "该影片暂无可用资源。TMDB 影片候选不是下载资源。"
    }

    private var resourceFilters: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("分辨率", selection: $resolution) { ForEach(["全部", "4K", "1080p"], id: \.self) { Text($0).tag($0) } }
                Picker("网盘 / 协议", selection: $pan) { ForEach(["全部", "115", "magnet"], id: \.self) { Text($0).tag($0) } }
                Picker("大小排序", selection: $sort) { ForEach(["默认", "大小升序", "大小降序"], id: \.self) { Text($0).tag($0) } }
            }.pickerStyle(.menu).tint(YDTheme.gold)
            Toggle("仅已知 0 积分", isOn: $freeOnly).font(.caption).tint(YDTheme.gold)
            Text("未知积分不视为免费；未知大小始终排在末尾。筛选仅使用明确字段。")
                .font(.caption2).foregroundStyle(YDTheme.muted)
        }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        reset(); focused = false; searching = true
        recent.removeAll { $0.caseInsensitiveCompare(text) == .orderedSame }
        recent.insert(text, at: 0); recent = Array(recent.prefix(10))
        UserDefaults.standard.set(recent, forKey: "YD.search.recent")
        let token = generation, demo = store.isDemo, mode = kind
        candidateTask = Task {
            defer { if generation == token { searching = false } }
            do {
                let found: [MediaInfo]
                if mode == .movie { found = try await store.movieCandidates(text) }
                else { found = try await store.tvCandidates(text) }
                guard valid(token, demo), kind == mode else { return }
                candidates = found; searched = true
                if found.count == 1, let first = found.first { choose(first) }
            } catch {
                guard valid(token, demo), kind == mode else { return }
                self.error = YDSearchFormat.message(error)
            }
        }
    }

    private func choose(_ item: MediaInfo) {
        cancelWork(); movie = item; resources = []; checked = nil; saved = false
        detailError = nil; resourceError = nil; notice = nil
        season = nil  // 新打开的内容默认「全部季」，避免沿用上一条目的季
        loadDetails(item); loadResources(item.id)
    }

    private func loadDetails(_ item: MediaInfo) {
        detailTask?.cancel(); loadingDetails = true; detailError = nil
        let token = generation, demo = store.isDemo, mode = item.kind ?? kind
        detailTask = Task {
            defer { if valid(token, demo), movie?.id == item.id { loadingDetails = false } }
            do {
                let details: MediaInfo
                if mode == .movie { details = try await store.movieDetails(item.id) }
                else { details = try await store.tvDetails(item.id) }
                guard valid(token, demo), movie?.id == item.id else { return }
                guard details.id == item.id else {
                    throw AppError.message(mode == .movie ? "影片详情 TMDB ID 不一致，已拒绝展示" : "剧集详情 TMDB ID 不一致，已拒绝展示")
                }
                movie = details
            } catch {
                guard valid(token, demo), movie?.id == item.id else { return }
                detailError = YDSearchFormat.message(error)
            }
        }
    }

    private func loadResources(_ id: Int) {
        resourceTask?.cancel(); resourceGeneration = UUID()
        let resourceToken = resourceGeneration, token = generation, demo = store.isDemo
        let mode = activeKind
        let seasonValue: Int? = mode == .tv ? season : nil
        loadingResources = true; resourceError = nil; resources = []
        resourceTask = Task {
            defer { if valid(token, demo), resourceToken == resourceGeneration { loadingResources = false } }
            do {
                let found: [SearchResult]
                if mode == .movie { found = try await store.movieResources(id) }
                else { found = try await store.tvResources(id, season: seasonValue) }
                guard valid(token, demo), resourceToken == resourceGeneration,
                      movie?.id == id, mode == .movie || season == seasonValue else { return }
                resources = found
            } catch {
                guard valid(token, demo), resourceToken == resourceGeneration, movie?.id == id else { return }
                resourceError = YDSearchFormat.message(error)
            }
        }
    }

    private func check(_ item: MediaInfo) {
        guard !checking else { return }
        checking = true; checked = nil
        let token = generation, demo = store.isDemo
        checkTask = Task {
            defer { if valid(token, demo) { checking = false } }
            do {
                let result = try await store.checkMedia(item)
                guard valid(token, demo), movie?.id == item.id else { return }
                checked = result
            } catch {
                guard valid(token, demo) else { return }
                self.error = YDSearchFormat.message(error)
            }
        }
    }

    private func valid(_ token: UUID, _ demo: Bool) -> Bool {
        generation == token && store.isDemo == demo && !Task.isCancelled
    }

    private func cancelWork() {
        generation = UUID(); resourceGeneration = UUID()
        candidateTask?.cancel(); detailTask?.cancel(); resourceTask?.cancel(); checkTask?.cancel()
        if loadingDetails { detailError = "详情加载已取消，可单独重试。" }
        if loadingResources { resourceError = "资源加载已取消，可单独重试。" }
        searching = false; loadingDetails = false; loadingResources = false; checking = false
    }

    private func backToCandidates() {
        cancelWork(); movie = nil; resources = []; selectedResource = nil; notice = nil; season = nil
    }

    private func reset() {
        guard !submissionInFlight else { return }  // Never drop a sheet mid-submit.
        cancelWork(); candidates = []; movie = nil; resources = []; searched = false
        selectedResource = nil; error = nil; notice = nil; checked = nil; saved = false
        detailError = nil; resourceError = nil; season = nil
    }
}

private struct YDSearchMovieInfo: View {
    let movie: MediaInfo
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(movie.title).font(.title2.bold())
            if let original = movie.originalTitle, !original.isEmpty { Text(original).font(.subheadline).foregroundStyle(YDTheme.muted) }
            Text([movie.year ?? "年份未知", movie.genres?.isEmpty == false ? movie.genres!.joined(separator: " / ") : "类型未知",
                  movie.runtime.map { "\($0) 分钟" } ?? "片长未知",
                  movie.rating.map { "TMDB \(String(format: "%.1f", $0))" } ?? "评分未知"].joined(separator: " · "))
                .font(.caption).foregroundStyle(YDTheme.muted)
            Text(movie.overview?.isEmpty == false ? movie.overview! : "暂无简介")
                .font(.subheadline).lineSpacing(4).lineLimit(expanded ? nil : 4)
            if movie.overview?.isEmpty == false {
                Button(expanded ? "收起简介" : "展开简介") { expanded.toggle() }.font(.caption).tint(YDTheme.gold)
            }
        }
    }
}

private struct YDSearchResourceCard: View {
    let result: SearchResult
    let isDemo: Bool
    let choose: () -> Void
    @State private var expanded = false
    @State private var copied = false
    var body: some View {
        YDCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Text(result.title).font(.headline).lineLimit(expanded ? nil : 2)
                    Spacer(minLength: 0)
                    if isDemo { YDBadge(text: "示例") }
                }
                HStack {
                    Button(expanded ? "收起标题" : "展开标题") { expanded.toggle() }
                    Spacer()
                    Button {
                        UIPasteboard.general.string = result.title; copied = true
                    } label: { Label(copied ? "已复制标题" : "复制标题", systemImage: "doc.on.doc") }
                }.font(.caption).tint(YDTheme.gold)
                Text("画质：\(YDSearchFormat.quality(result)) · 大小：\(YDSearchFormat.sizeLabel(result))")
                Text("来源：\(result.provider.isEmpty ? "未知" : result.provider) · 类型：\(result.panType ?? "未知")")
                Text("解锁费用：\(YDSearchFormat.cost(result.unlockPoints))")
                if let tags = result.sourceTags, !tags.isEmpty { Text("来源标签：" + tags.joined(separator: " · ")) }
                if let languages = result.subtitleLanguages, !languages.isEmpty { Text("字幕：" + languages.joined(separator: " / ")) }
                Button(action: choose) { Label("选择版本与保存目录", systemImage: "folder.badge.plus") }
                    .font(.subheadline.weight(.semibold)).tint(YDTheme.gold)
            }
            .font(.caption).foregroundStyle(YDTheme.muted)
        }
    }
}

@MainActor
struct YDResourceDestinationSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let mediaID: Int
    let resource: SearchResult
    @Binding var inFlight: Bool
    let onNotice: (String) -> Void

    @State private var selectedID: String?
    @State private var capability: GatewayCapabilities?
    @State private var capabilityMessage = "正在读取网关能力…"
    @State private var quote: SubmissionQuote?
    @State private var requestID: String?
    @State private var receipt: SubmissionReceipt?
    @State private var unknown = false
    @State private var working = false
    @State private var error: String?
    @State private var showPayConfirm = false

    init(mediaID: Int, resource: SearchResult, inFlight: Binding<Bool>, onNotice: @escaping (String) -> Void) {
        self.mediaID = mediaID
        self.resource = resource
        self._inFlight = inFlight
        self.onNotice = onNotice
        let remembered = UserDefaults.standard.string(forKey: "YD.search.destination")
        _selectedID = State(initialValue: SaveDestination.presets.first(where: { $0.id == remembered })?.id)
    }

    private var canSubmit: Bool { capability?.submit == true && !store.isDemo && mediaID > 0 }

    var body: some View {
        NavigationStack {
            ZStack {
                YDBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        destinations
                        if let quote { quoteCard(quote) } else if !unknown { fetchButton }
                        if unknown { unknownCard }
                        if let receipt { receiptCard(receipt) }
                        Text(capabilityMessage).font(.caption).foregroundStyle(YDTheme.gold)
                        Text("提交后进入 115 离线任务；「已受理」不等于下载完成，也不等于已入库。费用以服务端复核为准，超时不自动重试。")
                            .font(.caption2).foregroundStyle(YDTheme.muted)
                    }.padding(20)
                }
            }
            .foregroundStyle(YDTheme.text)
            .navigationTitle("选择目录并提交")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }.tint(YDTheme.gold).disabled(working)
                }
            }
            .interactiveDismissDisabled(working)
            .ydErrorAlert($error)
            .task(id: "\(store.isDemo)|\(store.settings.gatewayURL)") { await readCapabilities() }
            .confirmationDialog("确认支付并提交？", isPresented: $showPayConfirm, titleVisibility: .visible) {
                Button(payTitle, role: .destructive) { submit() }
                Button("取消", role: .cancel) {}
            } message: {
                if let quote {
                    Text("将从影巢额度扣除 \(fee(quote)) 并转存到「\(quote.destination.label)」\n\(quote.destination.path)\n此操作不会自动重试。")
                }
            }
        }
        .onChange(of: working) { _, value in inFlight = value }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if store.isDemo { YDBadge(text: "演示模式 · 不联网") }
            Text(resource.title).font(.headline).textSelection(.enabled)
            Text("搜索结果标注费用：\(YDSearchFormat.cost(resource.unlockPoints))").font(.subheadline)
            Text("未知费用不视为免费，未知费用无法提交。").font(.caption).foregroundStyle(YDTheme.muted)
        }
    }

    private var destinations: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PureBot 预设目录 · \(SaveDestination.presets.count) 项").font(.headline)
            ForEach(SaveDestination.presets) { destination in
                Button {
                    guard selectedID != destination.id else { return }
                    selectedID = destination.id
                    quote = nil
                    receipt = nil
                    unknown = false
                } label: {
                    YDCard {
                        HStack(alignment: .top) {
                            Image(systemName: selectedID == destination.id ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(YDTheme.gold)
                            VStack(alignment: .leading, spacing: 7) {
                                Text(destination.label).font(.subheadline.bold())
                                Text(destination.path).font(.caption.monospaced())
                                    .foregroundStyle(YDTheme.muted).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }.buttonStyle(.plain).disabled(working)
            }
        }
    }

    private var fetchButton: some View {
        Button(working ? "正在获取费用…" : "获取费用并核对") { Task { await fetchQuote() } }
            .buttonStyle(YDPrimaryButtonStyle())
            .disabled(!canSubmit || selectedID == nil || working)
    }

    private func quoteCard(_ quote: SubmissionQuote) -> some View {
        YDCard {
            VStack(alignment: .leading, spacing: 9) {
                Text(quote.title).font(.subheadline.bold())
                Text(quote.alreadyUnlocked ? "已解锁过，本次不再扣费" : "预计扣除 \(fee(quote))")
                    .font(.headline).foregroundStyle(YDTheme.gold)
                Text("\(quote.destination.label) · \(quote.destination.path)")
                    .font(.caption.monospaced()).foregroundStyle(YDTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(expiryText(quote)).font(.caption).foregroundStyle(YDTheme.muted)
                Button(payTitle) { showPayConfirm = true }
                    .buttonStyle(YDPrimaryButtonStyle()).disabled(working)
                Button("重新获取费用") { Task { await fetchQuote() } }
                    .font(.caption).tint(YDTheme.gold).disabled(working)
            }
        }
    }

    private var unknownCard: some View {
        YDCard {
            VStack(alignment: .leading, spacing: 9) {
                Text("结果未知").font(.headline).foregroundStyle(YDTheme.gold)
                Text("上一次提交的结果无法确认。请勿再次付费；先查询，必要时到 OneStrm 核对。")
                    .font(.caption).foregroundStyle(YDTheme.muted)
                Button(working ? "正在查询…" : "按请求 ID 查询结果") { Task { await refreshStatus() } }
                    .buttonStyle(.bordered).tint(YDTheme.gold)
                    .disabled(working || (receipt?.taskId ?? requestID) == nil)
            }
        }
    }

    private func receiptCard(_ receipt: SubmissionReceipt) -> some View {
        YDCard {
            VStack(alignment: .leading, spacing: 9) {
                Text(statusText(receipt.status)).font(.headline)
                if let charged = receipt.chargedPoints, charged > 0 {
                    Text("已扣 \(String(format: "%g", charged)) 积分").font(.caption)
                }
                Text("\(receipt.destination.label) · \(receipt.destination.path)")
                    .font(.caption.monospaced()).foregroundStyle(YDTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if let remote = receipt.remoteTaskId { Text("115 任务：\(remote)").font(.caption2).foregroundStyle(YDTheme.muted) }
                if let message = receipt.message { Text(message).font(.caption2).foregroundStyle(YDTheme.muted) }
                Button(working ? "正在查询…" : "刷新任务状态") { Task { await refreshStatus() } }
                    .buttonStyle(.bordered).tint(YDTheme.gold).disabled(working)
            }
        }
    }

    private var payTitle: String {
        guard let quote else { return "确认并提交" }
        return quote.alreadyUnlocked || quote.points == 0 ? "确认解锁并提交" : "确认支付 \(fee(quote)) 并提交"
    }

    private func fee(_ quote: SubmissionQuote) -> String {
        quote.points == 0 ? "0 积分" : "\(String(format: "%g", quote.points)) 积分"
    }

    private func expiryText(_ quote: SubmissionQuote) -> String {
        let remaining = quote.expiresAt - Date().timeIntervalSince1970
        guard remaining > 0 else { return "报价已过期，请重新获取" }
        return "报价 \(Int(remaining / 60) + 1) 分钟内有效；过期需重新核对"
    }

    private func statusText(_ status: String) -> String {
        switch status {
        case "unlocking": return "正在解锁 · 请勿重复提交"
        case "unlocked": return "已解锁 · 等待转存"
        case "submitting": return "正在提交转存 · 请勿重复提交"
        case "accepted": return "已提交转存 · 进度页会自动跟踪"
        case "unlock_unknown": return "解锁结果未知 · 请人工核查"
        case "submit_unknown": return "已解锁，转存结果未知 · 请人工核查"
        default: return status
        }
    }

    private func remember(_ requestID: String) {
        // Only the opaque request identifier and the gateway origin; never a link or token.
        UserDefaults.standard.set("\(store.settings.gatewayURL)|\(requestID)", forKey: "YD.submit.request")
    }

    private func fetchQuote() async {
        guard let destinationID = selectedID, canSubmit else { return }
        working = true; error = nil; quote = nil; receipt = nil; unknown = false
        do {
            let fresh = try await store.prepareSubmission(mediaID: mediaID, resourceID: resource.id, destinationID: destinationID)
            guard fresh.mediaID == mediaID, fresh.resourceID == resource.id, fresh.destination.id == destinationID else {
                throw AppError.message("报价与所选影片或目录不一致，已拒绝")
            }
            guard fresh.points.isFinite, fresh.points >= 0 else { throw AppError.message("服务端费用未知，无法提交") }
            quote = fresh
            requestID = UUID().uuidString  // One request id per quote: stable for safe retries.
            UserDefaults.standard.set(destinationID, forKey: "YD.search.destination")
        } catch {
            self.error = YDSearchFormat.message(error)
        }
        working = false
    }

    private func submit() {
        guard let quote, let requestID else { return }
        remember(requestID)
        working = true; error = nil; unknown = false
        Task {
            do {
                let result = try await store.confirmSubmission(quote: quote, requestID: requestID)
                receipt = result
                self.quote = nil
                onNotice("已提交到「\(result.destination.label)」· \(statusText(result.status))")
            } catch {
                // A failed or timed-out POST may still have charged. Never resend.
                unknown = true
                self.error = "提交结果未知，请勿重复提交。可点「按请求 ID 查询结果」核对。\n" + YDSearchFormat.message(error)
            }
            working = false
        }
    }

    private func refreshStatus() async {
        guard let id = receipt?.taskId ?? requestID else { return }
        working = true; error = nil
        do {
            let result = try await store.submissionStatus(id)
            receipt = result
            unknown = false
        } catch {
            self.error = YDSearchFormat.message(error)
        }
        working = false
    }

    private func readCapabilities() async {
        guard !store.isDemo else { capabilityMessage = "演示模式不读取远端能力，提交不可用。"; return }
        let gateway = store.settings.gatewayURL
        capabilityMessage = "正在读取网关能力…"
        do {
            let value = try await store.capabilities()
            guard !Task.isCancelled, !store.isDemo, gateway == store.settings.gatewayURL else { return }
            capability = value
            capabilityMessage = value.submit
                ? "网关已开放真实提交（版本 \(value.version ?? "未知")）。"
                : "网关未开放提交（capabilities.submit = false）：只能选择目录，无法解锁或提交。"
        } catch {
            guard !Task.isCancelled, !store.isDemo, gateway == store.settings.gatewayURL else { return }
            capabilityMessage = "无法确认网关能力：\(YDSearchFormat.message(error))。提交不可用。"
        }
    }
}

// A separate unauthenticated session: no gateway headers, cookies or redirects.
private final class YDArtworkRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor
private enum YDSearchArtworkCache {
    static let images: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>(); cache.totalCostLimit = 32 * 1024 * 1024; return cache
    }()
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.urlCache = URLCache(memoryCapacity: 24 * 1024 * 1024, diskCapacity: 0, diskPath: nil)
        config.requestCachePolicy = .useProtocolCachePolicy
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config, delegate: YDArtworkRedirectGuard(), delegateQueue: nil)
    }()
    static func safeURL(_ raw: String?) -> URL? {
        guard let raw, let c = URLComponents(string: raw), c.scheme?.lowercased() == "https",
              c.host?.lowercased() == "image.tmdb.org", c.user == nil, c.password == nil,
              c.port == nil || c.port == 443, c.query == nil, c.fragment == nil,
              c.path.hasPrefix("/t/p/"), !c.path.contains("..") else { return nil }
        return c.url
    }
    static func image(_ url: URL) async throws -> UIImage {
        if let cached = images.object(forKey: url as NSURL) { return cached }
        let (data, response) = try await session.data(for: URLRequest(url: url))
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.url == url, data.count <= 20 * 1024 * 1024,
              http.mimeType?.hasPrefix("image/") == true, let image = UIImage(data: data) else {
            throw AppError.message("横图暂不可用")
        }
        images.setObject(image, forKey: url as NSURL, cost: data.count)
        return image
    }
}

@MainActor
private struct YDSearchBackdrop: View {
    let rawURL: String?
    let isDemo: Bool
    @State private var image: UIImage?
    @State private var loading = false
    var body: some View {
        Rectangle().fill(YDTheme.elevated)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    } else {
                        VStack(spacing: 8) {
                            if loading { ProgressView().tint(YDTheme.gold) }
                            else { Image(systemName: "photo").font(.title) }
                            Text(isDemo ? "演示模式 · 16:9 横图占位" : (loading ? "正在加载影片横图…" : "暂无可用影片横图"))
                                .font(.caption)
                        }.foregroundStyle(YDTheme.muted)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .accessibilityLabel("影片 16:9 横向背景图")
            .task(id: "\(isDemo)|\(rawURL ?? "")") {
                image = nil; loading = false
                guard !isDemo, let url = YDSearchArtworkCache.safeURL(rawURL) else { return }
                loading = true
                do {
                    let loaded = try await YDSearchArtworkCache.image(url)
                    guard !Task.isCancelled else { return }
                    image = loaded; loading = false
                } catch { if !Task.isCancelled { loading = false } }
            }
    }
}

private enum YDSearchFormat {
    static func quality(_ result: SearchResult) -> String {
        let values = (result.resolution ?? []) + (result.quality.isEmpty ? [] : [result.quality])
        return values.isEmpty ? "未知" : values.joined(separator: " · ")
    }
    static func sizeLabel(_ result: SearchResult) -> String {
        if !result.size.isEmpty { return result.size }
        if let value = result.sizeGiB, value.isFinite, value >= 0 { return "\(String(format: "%g", value)) GiB" }
        return "未知"
    }
    static func message(_ error: Error) -> String {
        let text = error.localizedDescription
        if text.contains("404") || text.contains("接口不存在") || text.contains("网关版本") {
            return "当前网关缺少新版影片接口，请升级影袋网关后重试；不会回落为自动订阅。"
        }
        if (error as NSError).domain == NSURLErrorDomain {
            return "无法连接服务，请检查网络、网关地址及授权后重试。"
        }
        return text
    }
    static func resolution(_ value: String) -> String? {
        let text = value.lowercased()
        if text.range(of: #"(^|[^a-z0-9])(4k|2160p)([^a-z0-9]|$)"#, options: .regularExpression) != nil { return "4K" }
        if text.range(of: #"(^|[^a-z0-9])1080p([^a-z0-9]|$)"#, options: .regularExpression) != nil { return "1080p" }
        return nil
    }
    static func pan(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["115", "magnet"].contains(value ?? "") ? value : nil
    }
    static func cost(_ points: Double?) -> String {
        guard let points, points.isFinite, points >= 0 else { return "未知（不视为免费）" }
        return points == 0 ? "0 积分" : "\(String(format: "%g", points)) 积分"
    }
    static func size(_ result: SearchResult) -> Double? {
        if let value = result.sizeGiB, value.isFinite, value >= 0 { return value }
        let text = result.size.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let regex = try? NSRegularExpression(pattern: #"^([0-9]+(?:\.[0-9]+)?)\s*(B|KB|MB|GB|TB|KIB|MIB|GIB|TIB)$"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let numberRange = Range(match.range(at: 1), in: text), let unitRange = Range(match.range(at: 2), in: text),
              let value = Double(text[numberRange]), value.isFinite else { return nil }
        let units: [String: Double] = ["B": 1, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12,
                                       "KIB": 1024, "MIB": 1048576, "GIB": 1073741824, "TIB": 1099511627776]
        guard let multiplier = units[String(text[unitRange])] else { return nil }
        let gib = value * multiplier / 1073741824
        return gib.isFinite ? gib : nil
    }
}
