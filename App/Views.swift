import SwiftUI

@MainActor
struct RootView: View {
    @EnvironmentObject var store: LibraryStore

    var body: some View {
        TabView {
            NavigationStack { YDLibraryView() }
                .tabItem { Label("收片", systemImage: "rectangle.stack.fill") }
            NavigationStack { YDSearchView() }
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            NavigationStack { YDProgressView() }
                .tabItem { Label("进度", systemImage: "arrow.down.circle") }
            NavigationStack { YDSettingsView() }
                .tabItem { Label("设置", systemImage: "slider.horizontal.3") }
        }
        .tint(YDTheme.gold)
        // Use the system tab bar material. With the iOS 26 SDK this is
        // native Liquid Glass; older systems keep their standard tab bar.
        .toolbarBackground(.automatic, for: .tabBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = store.lastError {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(YDTheme.gold)
                    Text(error).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    Button { store.clearError() } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .accessibilityLabel("关闭错误提示")
                }
                .foregroundStyle(YDTheme.text)
                .padding(12)
                .background(YDTheme.elevated)
            }
        }
    }
}

@MainActor
private struct YDLibraryView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var showingAdd = false
    private let columns = [GridItem(.adaptive(minimum: 145), spacing: 18)]

    var body: some View {
        ZStack {
            YDBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    YDModeNotice(isDemo: store.isDemo)
                    if store.movies.isEmpty {
                        emptyLibrary
                    } else {
                        movieGrid
                    }
                }
                .padding(20)
            }
            .refreshable { await store.refresh() }
        }
        .navigationTitle("收片")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingAdd = true } label: { Image(systemName: "plus.circle.fill") }
                    .accessibilityLabel("新增收片")
            }
        }
        .sheet(isPresented: $showingAdd) {
            YDAddMovieView().environmentObject(store)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("YINGDAI / YOUR FILM POCKET")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(1.5)
                    .foregroundStyle(YDTheme.gold)
                Spacer(minLength: 8)
                if store.isDemo { YDBadge(text: "演示", symbol: "sparkles") }
            }
            Text("好电影，先收进口袋。")
                .font(.title2.weight(.bold))
                .foregroundStyle(YDTheme.text)
            HStack {
                Text("已收片 \(store.movies.count) 部")
                Text("·")
                Text("本地清单，不代表已入库")
            }
            .font(.caption)
            .foregroundStyle(YDTheme.muted)
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: 18) {
            YDEmptyState(symbol: "rectangle.stack.badge.plus", title: "给喜欢的电影留个位置", message: "添加片名与来源，建立你的待收清单。\n查库需要你主动操作；下载与解锁在搜索页确认。")
            Button { showingAdd = true } label: { Label("收下第一部", systemImage: "plus") }
                .buttonStyle(YDPrimaryButtonStyle())
            if store.isDemo {
                HStack(spacing: 18) {
                    YDPoster(title: "星际漫游", accent: 0, isDemo: true)
                    YDPoster(title: "海边的来信", accent: 1, isDemo: true)
                }
                .padding(.top, 12)
                .accessibilityLabel("视觉示例，不属于你的收片清单")
                Text("以上仅为封面样式示例，不计入收片清单。")
                    .font(.caption2).foregroundStyle(YDTheme.muted)
            }
        }
    }

    private var movieGrid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
            ForEach(store.movies) { movie in
                NavigationLink {
                    YDMovieDetailView(movie: movie)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        YDPoster(title: movie.title, accent: movie.accent, posterURL: movie.posterURL)
                        Text(movie.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(YDTheme.text)
                            .lineLimit(2)
                        Label(libraryText(movie.isInLibrary, precise: movie.tmdbID != nil), systemImage: librarySymbol(movie.isInLibrary))
                            .font(.caption2)
                            .foregroundStyle(movie.isInLibrary == true ? YDTheme.success : YDTheme.muted)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private func libraryText(_ value: Bool?, precise: Bool = false) -> String {
    guard let value else { return "尚未查库" }
    if precise { return value ? "TMDB ID 匹配已在库" : "未找到相同 TMDB ID" }
    return value ? "找到同名条目" : "未找到同名条目"
}

private func librarySymbol(_ value: Bool?) -> String {
    guard let value else { return "questionmark.circle" }
    return value ? "checkmark.circle" : "minus.circle"
}

@MainActor
private struct YDAddMovieView: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var source = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("电影名称", text: $title)
                        .submitLabel(.next)
                    TextField("来源链接或备注（可选）", text: $source, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(2...4)
                } header: { Text("收下一部电影") } footer: {
                    Text("仅新增本地收片记录，不会自动搜索、提交或下载。来源仅作文本保存，不会识别 TMDB 链接；请手动填写准确片名。")
                }
                .listRowBackground(YDTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(YDTheme.background)
            .navigationTitle("新增收片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("收下") { add() }
                        .fontWeight(.semibold)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .ydErrorAlert($error)
            .tint(YDTheme.gold)
        }
    }

    private func add() {
        do {
            try store.add(title: title.trimmingCharacters(in: .whitespacesAndNewlines), source: source.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor
private struct YDMovieDetailView: View {
    @EnvironmentObject var store: LibraryStore
    let movie: Movie
    @State private var checked: Bool?
    @State private var isChecking = false
    @State private var error: String?

    private var currentMovie: Movie {
        store.movies.first(where: { $0.id == movie.id }) ?? movie
    }

    var body: some View {
        ZStack {
            YDBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    artwork
                    Text(currentMovie.title)
                        .font(.title.bold())
                        .foregroundStyle(YDTheme.text)
                    YDModeNotice(isDemo: store.isDemo)
                    metadata
                    libraryCard
                    NavigationLink {
                        YDSearchView(initialQuery: currentMovie.title)
                    } label: {
                        Label("搜索这部电影的资源", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(YDPrimaryButtonStyle())
                    Text("进入搜索页后，点击搜索才会发起请求。收片不等于入库；真实资源提交与下载始终关闭。")
                        .font(.caption).foregroundStyle(YDTheme.muted)
                }
                .padding(20)
            }
        }
        .navigationTitle("收片详情")
        .navigationBarTitleDisplayMode(.inline)
        .ydErrorAlert($error)
        .onChange(of: store.isDemo) { _, _ in checked = nil }
    }

    @ViewBuilder private var artwork: some View {
        if let url = YDArtworkURL.trusted(currentMovie.backdropURL) {
            GeometryReader { proxy in
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    } else {
                        ZStack {
                            YDTheme.elevated
                            Image(systemName: "film.stack")
                                .font(.largeTitle).foregroundStyle(YDTheme.gold)
                        }
                    }
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .accessibilityLabel("\(currentMovie.title)，电影横图")
        } else {
            YDPoster(title: currentMovie.title, accent: currentMovie.accent,
                     large: true, posterURL: currentMovie.posterURL)
                .frame(maxWidth: 245)
                .frame(maxWidth: .infinity)
        }
    }

    private var metadata: some View {
        YDCard {
            VStack(alignment: .leading, spacing: 14) {
                Label("收片信息", systemImage: "bookmark")
                    .font(.headline).foregroundStyle(YDTheme.text)
                Text(currentMovie.addedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(YDTheme.muted)
                Divider().overlay(YDTheme.line)
                Text("来源").font(.caption).foregroundStyle(YDTheme.muted)
                Text(currentMovie.source.isEmpty ? "未填写来源" : currentMovie.source)
                    .font(.subheadline).foregroundStyle(YDTheme.text)
                    .textSelection(.enabled)
            }
        }
    }

    private var libraryCard: some View {
        YDCard {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Label("媒体库", systemImage: "externaldrive")
                        .font(.headline).foregroundStyle(YDTheme.text)
                    Spacer()
                    if store.isDemo { YDBadge(text: "演示不查库") }
                }
                Label(libraryText(checked ?? currentMovie.isInLibrary, precise: currentMovie.tmdbID != nil), systemImage: librarySymbol(checked ?? currentMovie.isInLibrary))
                    .font(.subheadline).foregroundStyle(YDTheme.muted)
                Button {
                    Task { await checkLibrary() }
                } label: {
                    HStack {
                        if isChecking { ProgressView().tint(YDTheme.background) }
                        Text(isChecking ? "正在查询…" : (store.isDemo ? "查库（需配置真实服务）" : "查询 Emby 媒体库"))
                    }
                }
                .buttonStyle(YDPrimaryButtonStyle())
                .disabled(isChecking)
                Text(currentMovie.tmdbID != nil
                     ? "通过 TMDB ID 精准核验 Emby，结果仅保存为本地快照，不修改媒体库。演示模式不查询真实库。"
                     : "此收片尚无 TMDB ID，回退按片名或原名严格匹配。同名匹配可能漏掉译名或年份差异，未找到同名条目不代表库内不存在。结果仅保存为本地快照，不修改 Emby。")
                    .font(.caption2).foregroundStyle(YDTheme.muted)
            }
        }
    }

    private func checkLibrary() async {
        guard !isChecking else { return }
        let demoAtStart = store.isDemo
        isChecking = true
        defer { isChecking = false }
        do {
            let result = try await store.checkLibrary(currentMovie)
            guard demoAtStart == store.isDemo else { return }
            checked = result
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor
private struct YDProgressView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var isRefreshing = false
    @State private var hasLoaded = false
    // 影袋提交（本机网关 /v1/submissions），与 OneStrm 订阅任务相互独立。
    @State private var submissionItems: [SubmissionSummary] = []
    @State private var submissionsLoaded = false
    @State private var submissionsError: String?
    @State private var refreshingSubmissionIDs: Set<String> = []
    @State private var submissionCardErrors: [String: String] = [:]
    // Token 化，避免旧请求覆盖新数据。
    @State private var generation = UUID()
    // 自动轮询：只刷新“状态”，不造百分比；页面可见且有需要跟踪的条目时才跑。
    @State private var isPageVisible = false
    @State private var pollTask: Task<Void, Never>?
    @State private var pollGeneration = UUID()
    @State private var lastSyncAt: Date?
    @State private var pollFailureCount = 0
    @State private var isPollingPaused = false

    var body: some View {
        ZStack {
            YDBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    YDModeNotice(isDemo: store.isDemo)
                    submissionGroup
                    subscriptionGroup
                    footerNotes
                }
                .padding(20)
            }
            .refreshable { await refreshAll() }
        }
        .navigationTitle("进度")
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            await refreshAll()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refreshAll() }
                } label: {
                    if isRefreshing { ProgressView().tint(YDTheme.gold) }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(isRefreshing)
                .accessibilityLabel("刷新影袋提交与订阅任务")
            }
        }
        .onAppear {
            // 页面可见：允许自动轮询（真正启动还要等有需要跟踪的条目）。
            isPageVisible = true
            startPolling()
        }
        .onChange(of: store.isDemo) { _, _ in
            // 模式切换：丢弃旧来源的数据，避免把真实记录当演示、或反之。
            stopPolling()
            generation = UUID()
            submissionItems = []
            submissionsLoaded = false
            submissionsError = nil
            submissionCardErrors = [:]
            refreshingSubmissionIDs = []
            pollFailureCount = 0
            isPollingPaused = false
            lastSyncAt = nil
            isRefreshing = false
            Task { await refreshAll() }
        }
        // 需要跟踪的条目出现/消失时启停轮询；全部进入终态后不再发请求。
        .onChange(of: hasTrackableSubmissions) { _, needsTracking in
            if needsTracking { startPolling() } else { stopPolling() }
        }
        // generation 变化（手动刷新 / 切模式 / 页面消失）时作废旧轮询循环。
        .onChange(of: generation) { _, _ in restartPolling() }
        .onChange(of: isPollingPaused) { _, paused in
            if paused { stopPolling() }
        }
        .onDisappear {
            // 页面消失（切 tab、返回上级）后不保留加载态，也不接受旧请求回写，并停止轮询。
            isPageVisible = false
            stopPolling()
            generation = UUID()
            isRefreshing = false
            refreshingSubmissionIDs = []
        }
    }

    // MARK: - 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("每一份期待，都有回响。")
                .font(.title2.weight(.bold)).foregroundStyle(YDTheme.text)
            HStack(alignment: .center, spacing: 8) {
                Text(countSummary)
                    .font(.subheadline).foregroundStyle(YDTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isPolling { liveIndicator }
            }
            Text("状态以服务返回为准；进度只读，影袋不会凭空推进。")
                .font(.caption).foregroundStyle(YDTheme.muted)
            Text("每 4 秒自动更新 · 仅状态，无百分比")
                .font(.caption2).foregroundStyle(YDTheme.muted)
        }
    }

    // 轮询进行中的低干扰指示：只占计数行右侧，不做全屏遮罩。
    private var liveIndicator: some View {
        HStack(spacing: 5) {
            ProgressView().controlSize(.mini).tint(YDTheme.gold)
            Text("自动更新中").font(.caption2).foregroundStyle(YDTheme.muted)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在自动更新状态")
    }

    private var countSummary: String {
        if store.isDemo { return "演示模式 · 影袋提交不查询真实数据 · OneStrm 订阅 \(store.tasks.count) 条示例" }
        return "影袋提交 \(submissionItems.count) 条 · OneStrm 订阅 \(store.tasks.count) 条"
    }

    // MARK: - 第一组：影袋提交

    private var submissionGroup: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("影袋提交", detail: "你自己的解锁 / 转存记录，来源与本机网关独立于 OneStrm 订阅")
            if store.isDemo {
                YDEmptyState(symbol: "sparkles", title: "演示模式不查询真实提交",
                             message: "关闭演示模式并配置网关后，这里会显示你提交过的任务。")
            } else {
                YDSubmissionTrackingBar(lastUpdated: lastSyncAt,
                                        failureCount: pollFailureCount,
                                        isPaused: isPollingPaused,
                                        isFinished: trackingFinished,
                                        isTracking: isPolling)
                if isPollingPaused {
                    Button("恢复自动刷新") { resumePolling() }
                        .font(.caption.weight(.semibold))
                        .tint(YDTheme.gold)
                        .buttonStyle(.bordered)
                        .accessibilityLabel("手动刷新并恢复自动更新")
                }
                if let submissionsError {
                    errorLine(submissionsError)
                }
                if submissionItems.isEmpty {
                    YDEmptyState(symbol: "tray", title: submissionsLoaded ? "还没有影袋提交记录" : "暂时读不到影袋提交",
                                 message: submissionsError == nil
                                     ? "提交解锁后会出现在这里。这里只读取服务记录，不会创建下载。"
                                     : "网络或网关异常。已保留上次内容；下拉刷新可重试。")
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(submissionItems) { item in
                            YDSubmissionCard(item: item,
                                             isRefreshing: refreshingSubmissionIDs.contains(item.taskId),
                                             errorText: submissionCardErrors[item.taskId],
                                             onRefresh: { Task { await refreshSubmission(item.taskId) } })
                        }
                    }
                }
                Text(submissionFootNote)
                    .font(.caption).foregroundStyle(YDTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 第二组：OneStrm 订阅

    private var subscriptionGroup: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("OneStrm 订阅", detail: "由 OneStrm 侧创建的订阅任务；影袋只读展示阶段信息")
            if store.tasks.isEmpty {
                YDEmptyState(symbol: "tray", title: "还没有订阅任务",
                             message: "这里只读展示服务已有任务，不会创建下载。\n下拉刷新或点击右上角获取最新状态。")
                if store.isDemo {
                    YDTaskRow(title: "星际漫游 · 进度样式预览", status: "演示中 · 非真实下载",
                              progress: 0.62, isDemo: true, phase: "downloading",
                              progressKnown: true, embyConfirmed: false)
                    Text("此卡片仅用于预览界面，不是实际任务。")
                        .font(.caption2).foregroundStyle(YDTheme.muted)
                }
            } else {
                LazyVStack(spacing: 14) {
                    ForEach(store.tasks) { task in
                        YDTaskRow(title: task.title, status: task.status,
                                  progress: task.progress, isDemo: store.isDemo,
                                  phase: task.phase, progressKnown: task.progressKnown,
                                  embyConfirmed: task.embyConfirmed)
                    }
                }
            }
            if let error = store.lastError {
                errorLine("最近请求失败；以下状态可能是上次保留的快照。\n\(error)")
            }
        }
    }

    // MARK: - 辅助视图

    private func sectionHeader(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).foregroundStyle(YDTheme.text)
            Text(detail).font(.caption).foregroundStyle(YDTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }

    /// Footer adapts to reality: an all-succeeded group must not repeat "已受理".
    private var submissionFootNote: String {
        let tracked = submissionItems.compactMap { $0.liveOutcome }
        if !tracked.isEmpty, tracked.allSatisfy({ $0 == "success" }) {
            return "以上任务已转存成功并落到 115；Emby 是否已入库需在收片页另行确认。"
        }
        if tracked.contains("failed") {
            return "存在转存失败的任务，请到 OneStrm 查看详情；不要为同一任务重复付费。"
        }
        return "「已受理」只表示服务接收了转存请求；下载完成与 Emby 入库以服务端为准。"
    }

    private func errorLine(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.caption).foregroundStyle(YDTheme.gold)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footerNotes: some View {
        Text("影袋不会凭空推进进度。真实模式仅展示服务提供的任务；演示模式不会实际下载。115 不提供下载百分比，因此这里不显示百分比。")
            .font(.caption).foregroundStyle(YDTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 自动轮询（只刷新状态，不含百分比）

    private var isPolling: Bool { pollTask != nil }

    /// “需要跟踪”：115 侧还在排队/处理，或提交链路尚未进入终态。
    private func submissionNeedsTracking(_ item: SubmissionSummary) -> Bool {
        let live = (item.liveStatus ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let status = item.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // 终态：115 已给出明确结局，或结果未知（需人工核查，轮询问不出更多）。
        if live == "success" || live == "failed" { return false }
        if status.hasSuffix("_unknown") { return false }
        if live == "pending" || live == "running" { return true }
        // liveStatus 为 nil / unknown（含没有 115 任务号）时，按提交链路状态判断。
        return status == "unlocking" || status == "submitting" || status == "accepted"
    }

    private var hasTrackableSubmissions: Bool {
        !store.isDemo && submissionItems.contains { submissionNeedsTracking($0) }
    }

    /// 全部进入终态：显示一行静态提示，不再发请求。
    private var trackingFinished: Bool {
        !store.isDemo && !submissionItems.isEmpty && !hasTrackableSubmissions
    }

    /// 启动 4 秒循环（不重复启动）。取消点：onDisappear / onAppear 前切 tab、isDemo、generation 变化。
    private func startPolling() {
        guard isPageVisible, !store.isDemo, !isPollingPaused, hasTrackableSubmissions else { return }
        guard pollTask == nil else { return }
        let token = UUID()
        pollGeneration = token
        pollTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, token == pollGeneration else { return }
                guard isPageVisible, !store.isDemo, !isPollingPaused, hasTrackableSubmissions else {
                    stopPolling()
                    return
                }
                // 手动刷新正在跑时让位，避免同一秒发两次相同请求。
                if isRefreshing { continue }
                let result = await loadSubmissions(token: generation, origin: .automatic)
                guard !Task.isCancelled, token == pollGeneration else { return }
                switch result {
                case .refreshed:
                    pollFailureCount = 0
                case .skipped:
                    stopPolling()
                    return
                case .failed:
                    // 静默失败：保留上次数据，只累计次数；连续 3 次暂停轮询。
                    pollFailureCount += 1
                    if pollFailureCount >= 3 {
                        isPollingPaused = true
                        stopPolling()
                        return
                    }
                }
                if !hasTrackableSubmissions {
                    stopPolling()
                    return
                }
            }
        }
    }

    private func stopPolling() {
        pollGeneration = UUID()
        pollTask?.cancel()
        pollTask = nil
    }

    private func restartPolling() {
        stopPolling()
        startPolling()
    }

    /// 暂停后的手动恢复：清计数、立即重启循环并手动刷新一次。
    private func resumePolling() {
        isPollingPaused = false
        pollFailureCount = 0
        restartPolling()
        Task { await refreshAll() }
    }

    // MARK: - 加载

    private func refreshAll() async {
        guard !isRefreshing else { return }
        let token = UUID()
        generation = token
        isRefreshing = true
        defer { if generation == token { isRefreshing = false } }
        // 两组相互独立：订阅失败只写 store.lastError，不会清空影袋提交。
        await store.refresh()
        guard token == generation else { return }
        let result = await loadSubmissions(token: token, origin: .manual)
        guard token == generation else { return }
        if result == .refreshed {
            // 手动刷新成功：清掉连续失败计数并解除暂停。
            pollFailureCount = 0
            isPollingPaused = false
        }
        startPolling()
    }

    @discardableResult
    private func loadSubmissions(token: UUID, origin: YDSubmissionLoadOrigin = .manual) async -> YDSubmissionLoadResult {
        guard !store.isDemo else {
            submissionItems = []
            submissionsLoaded = false
            submissionsError = nil
            submissionCardErrors = [:]
            return .skipped
        }
        let demoAtStart = store.isDemo
        do {
            let items = try await store.submissions()
            guard token == generation, !store.isDemo, demoAtStart == store.isDemo else { return .skipped }
            submissionItems = items
            submissionsLoaded = true
            submissionsError = nil
            lastSyncAt = Date()
            // 已消失的卡片错误不再保留。
            submissionCardErrors = submissionCardErrors.filter { entry in
                items.contains { $0.taskId == entry.key }
            }
            return .refreshed
        } catch {
            guard token == generation, !store.isDemo, demoAtStart == store.isDemo else { return .skipped }
            // 失败只提示，不清空列表、不弹窗。
            if origin == .manual {
                submissionsError = "影袋提交读取失败：\(error.localizedDescription)"
            }
            return .failed
        }
    }

    private func refreshSubmission(_ id: String) async {
        guard !store.isDemo, !refreshingSubmissionIDs.contains(id) else { return }
        refreshingSubmissionIDs.insert(id)
        let token = generation
        defer { refreshingSubmissionIDs.remove(id) }
        do {
            let receipt = try await store.submissionStatus(id)
            guard token == generation, !store.isDemo else { return }
            apply(receipt, fallbackID: id)
            submissionCardErrors[id] = nil
        } catch {
            guard token == generation, !store.isDemo else { return }
            // 保留旧数据，只在该卡片上提示。
            submissionCardErrors[id] = "刷新失败：\(error.localizedDescription)"
        }
    }

    private func apply(_ receipt: SubmissionReceipt, fallbackID: String) {
        let index = submissionItems.firstIndex(where: { $0.taskId == receipt.taskId })
            ?? submissionItems.firstIndex(where: { $0.taskId == fallbackID })
        guard let index else { return }
        let old = submissionItems[index]
        var next = submissionItems
        next[index] = SubmissionSummary(
            taskId: old.taskId,
            status: receipt.status,
            title: receipt.title.isEmpty ? old.title : receipt.title,
            destination: receipt.destination.path.isEmpty ? old.destination : receipt.destination,
            chargedPoints: receipt.chargedPoints ?? old.chargedPoints,
            remoteTaskId: receipt.remoteTaskId ?? old.remoteTaskId,
            message: receipt.message ?? old.message,
            // 单卡手动刷新同样要保留 115 实时状态，否则会把已显示的实时行抹掉。
            liveStatus: receipt.liveStatus ?? old.liveStatus,
            livePath: receipt.livePath ?? old.livePath,
            liveMessage: receipt.liveMessage ?? old.liveMessage,
            liveCheckedAt: receipt.liveCheckedAt ?? old.liveCheckedAt)
        submissionItems = next
    }
}

private struct YDSubmissionCard: View {
    let item: SubmissionSummary
    let isRefreshing: Bool
    let errorText: String?
    let onRefresh: () -> Void

    var body: some View {
        YDCard {
            VStack(alignment: .leading, spacing: 10) {
                heading
                // 115 实时状态：最高优先级，排在目录/阶段之前。
                YDSubmissionLiveRow(item: item)
                destinationLine
                if !item.hasLiveOutcome {
                    // 115 已有结论时，进展由实时行表达，不再重复“已受理”。
                    YDBadge(text: ydSubmissionStage(item.status), symbol: "circle.dotted",
                            color: ydSubmissionNeedsAttention(item.status) ? YDTheme.gold : YDTheme.muted)
                }
                if ydSubmissionNeedsAttention(item.status) {
                    Text("请先人工核查，不要重复提交或重复付费。")
                        .font(.caption2).foregroundStyle(YDTheme.gold)
                        .fixedSize(horizontal: false, vertical: true)
                }
                detailLines
                refreshButton
            }
        }
    }

    private var heading: some View {
        Text(item.title.isEmpty ? "未命名任务" : item.title)
            .font(.headline).foregroundStyle(YDTheme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var destinationLine: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.destination.label.isEmpty ? "未指定目录" : item.destination.label)
                .font(.subheadline.weight(.semibold)).foregroundStyle(YDTheme.text)
            if !item.destination.path.isEmpty {
                Text(item.destination.path)
                    .font(.caption.monospaced()).foregroundStyle(YDTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var detailLines: some View {
        if let charged = item.chargedPoints, charged > 0 {
            Label("已扣 \(ydPointsText(charged)) 积分", systemImage: "creditcard")
                .font(.caption).foregroundStyle(YDTheme.muted)
        }
        if let remote = item.remoteTaskId, !remote.isEmpty {
            Label("115 任务：\(remote)", systemImage: "number")
                .font(.caption2).foregroundStyle(YDTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        if let message = item.message, !message.isEmpty, !item.hidesAcceptedNotice {
            Text(message).font(.caption2).foregroundStyle(YDTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let errorText {
            Label(errorText, systemImage: "exclamationmark.circle")
                .font(.caption2).foregroundStyle(YDTheme.gold)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var refreshButton: some View {
        Button(action: onRefresh) {
            HStack(spacing: 8) {
                if isRefreshing { ProgressView().tint(YDTheme.gold) }
                Text(isRefreshing ? "正在刷新状态…" : "刷新状态")
            }
        }
        .font(.subheadline.weight(.semibold))
        .tint(YDTheme.gold)
        .buttonStyle(.bordered)
        .disabled(isRefreshing)
        .accessibilityLabel(isRefreshing ? "正在刷新任务状态" : "刷新任务状态")
    }
}

// 服务状态到中文阶段文案；未知状态原样显示，不做乐观推断。
private extension SubmissionSummary {
    /// Normalised 115 outcome from the gateway: success / failed / running / pending / unknown / nil.
    var liveOutcome: String? {
        guard let raw = liveStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty, raw != "unknown" else { return nil }
        return raw
    }
    /// True once 115 has a verdict, so the "已受理" wording must step aside.
    var hasLiveOutcome: Bool { liveOutcome == "success" || liveOutcome == "failed" }
    var hidesAcceptedNotice: Bool { liveOutcome == "success" }
}

private func ydSubmissionStage(_ status: String) -> String {
    let raw = status.trimmingCharacters(in: .whitespacesAndNewlines)
    switch raw.lowercased() {
    case "unlocking": return "正在解锁 · 请勿重复提交"
    case "unlocked": return "已解锁 · 待转存"
    case "submitting": return "正在提交转存 · 请勿重复提交"
    case "accepted": return "已受理 · 不代表下载完成"
    case "unlock_unknown": return "解锁结果未知 · 请人工核查"
    case "submit_unknown": return "已解锁但转存结果未知 · 请人工核查"
    default: return raw.isEmpty ? "状态未知" : raw
    }
}

private func ydSubmissionNeedsAttention(_ status: String) -> Bool {
    let raw = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return raw == "unlock_unknown" || raw == "submit_unknown" || raw.hasSuffix("_unknown")
}

private func ydPointsText(_ value: Double) -> String {
    guard value.isFinite, value > 0 else { return "0" }
    let rounded = (value * 100).rounded() / 100
    guard rounded < 1_000_000, rounded == rounded.rounded() else { return String(rounded) }
    return String(Int(rounded))
}

// 115 实时状态行：只陈述服务返回的状态，不显示百分比、速度或剩余时间。
private struct YDSubmissionLiveRow: View {
    let item: SubmissionSummary

    private var live: String {
        (item.liveStatus ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var shortRemoteID: String? {
        let raw = (item.remoteTaskId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : String(raw.prefix(8))
    }

    private var headline: String? {
        switch live {
        case "success": return "115 已转存成功"
        case "failed": return "115 转存失败"
        case "running": return shortRemoteID.map { "115 正在处理 (#\($0))" } ?? "115 正在处理"
        case "pending": return "115 排队中"
        // unknown / 空 / 其他：不显示这一行。
        default: return nil
        }
    }

    private var detail: String? {
        switch live {
        case "success":
            let path = (item.livePath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return path.isEmpty ? nil : "保存到 \(path)"
        case "failed":
            let message = (item.liveMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return message.isEmpty ? "请到 OneStrm 查看详情" : message
        default:
            return nil
        }
    }

    private var symbol: String {
        switch live {
        case "success": return "checkmark.circle"
        case "failed": return "exclamationmark.octagon"
        default: return "arrow.triangle.2.circlepath"
        }
    }

    private var tint: Color {
        switch live {
        case "success": return YDTheme.success
        case "failed": return YDTheme.gold
        default: return YDTheme.muted
        }
    }

    var body: some View {
        if let headline = headline {
            VStack(alignment: .leading, spacing: 3) {
                Label(headline, systemImage: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = detail {
                    Text(detail)
                        .font(.caption2).foregroundStyle(YDTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// 自动刷新状态的一行说明：进行中 / 失败重试 / 已暂停 / 已结束跟踪。
private struct YDSubmissionTrackingBar: View {
    let lastUpdated: Date?
    let failureCount: Int
    let isPaused: Bool
    let isFinished: Bool
    let isTracking: Bool

    private var clock: String? {
        guard let updated = lastUpdated else { return nil }
        return "上次更新 \(updated.formatted(date: .omitted, time: .standard))"
    }

    private var symbol: String {
        if isPaused { return "pause.circle" }
        if isFinished { return "checkmark.circle" }
        return isTracking ? "arrow.triangle.2.circlepath" : "clock"
    }

    private var tint: Color {
        (isPaused || failureCount > 0) ? YDTheme.gold : YDTheme.muted
    }

    private var title: String {
        if isPaused { return "自动刷新已暂停，可手动刷新（连续失败 \(failureCount) 次）" }
        if isFinished { return "已结束跟踪 · 任务均已进入终态，不再自动请求" }
        if failureCount > 0 { return "自动更新失败 \(failureCount) 次 · 已保留上次数据，仍在重试" }
        return isTracking ? "自动刷新已开启（每 4 秒）· 仅状态" : "等待可跟踪的任务"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.caption2).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2).foregroundStyle(tint)
                    .fixedSize(horizontal: false, vertical: true)
                if let clock = clock {
                    Text(clock).font(.caption2).foregroundStyle(YDTheme.muted)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// 提交列表读取来源：自动轮询失败必须静默（不弹窗、不清空），只由调用方计数。
private enum YDSubmissionLoadOrigin: Equatable { case manual, automatic }
private enum YDSubmissionLoadResult: Equatable { case refreshed, failed, skipped }

private struct YDTaskRow: View {
    let title: String
    let status: String
    let progress: Double
    let isDemo: Bool
    var phase: String? = nil
    var progressKnown: Bool? = nil
    var embyConfirmed: Bool? = nil

    // Missing metadata is unknown, never an implicit 0% or completed state.
    private var hasProgress: Bool { progressKnown == true && progress.isFinite }
    private var boundedProgress: Double { min(max(progress.isFinite ? progress : 0, 0), 1) }
    private var isConfirmed: Bool { embyConfirmed == true }
    private var stage: String {
        let cleanPhase = phase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = (cleanPhase.isEmpty ? status : cleanPhase)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch raw.lowercased() {
        case "queued", "pending": return "排队中"
        case "submitted": return "已提交 · 等待服务处理"
        case "searching": return "搜索中"
        case "resolving": return "解析资源中"
        case "downloading": return "下载中"
        case "downloaded", "completed", "complete", "done": return "下载阶段已完成"
        case "transferring": return "转存中"
        case "organizing": return "整理中"
        case "organized": return "整理阶段已完成"
        case "scanning", "importing": return "媒体库扫描中"
        case "failed", "error": return "处理失败"
        case "paused": return "已暂停"
        case "cancelled", "canceled": return "已取消"
        default:
            if raw.isEmpty { return "阶段未知" }
            // Unverified server claims are not presented as confirmed library imports.
            if !isConfirmed && (raw.contains("入库") || raw.lowercased().contains("emby")
                || raw.lowercased() == "imported" || raw.lowercased() == "in_library") {
                return "服务报告已处理 · 入库待核验"
            }
            return raw
        }
    }

    var body: some View {
        YDCard {
            VStack(alignment: .leading, spacing: 15) {
                heading
                YDBadge(text: stage, symbol: "circle.dotted", color: YDTheme.muted)
                progressSection
                confirmationSection
            }
        }
    }

    private var heading: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isConfirmed ? "checkmark.shield" : "arrow.triangle.2.circlepath")
                .font(.title2.weight(.light))
                .foregroundStyle(isConfirmed ? YDTheme.success : YDTheme.gold)
            Text(title)
                .font(.headline).foregroundStyle(YDTheme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isDemo { YDBadge(text: "演示 · 非真实任务") }
        }
    }

    @ViewBuilder private var progressSection: some View {
        if hasProgress {
            ProgressView(value: boundedProgress, total: 1).tint(YDTheme.gold)
            Text("阶段进度 \(Int((boundedProgress * 100).rounded()))%")
                .font(.system(.caption, design: .monospaced).weight(.medium))
                .foregroundStyle(YDTheme.gold)
        } else {
            Label("服务未提供可量化进度", systemImage: "minus.circle")
                .font(.caption).foregroundStyle(YDTheme.muted)
        }
    }

    private var confirmationSection: some View {
        Label(isConfirmed ? (isDemo ? "演示：Emby 确认入库（非真实）" : "Emby 已确认入库")
                          : "Emby 入库未确认 · 完成或整理不等于入库",
              systemImage: isConfirmed ? "checkmark.shield" : "questionmark.circle")
            .font(.caption2)
            .foregroundStyle(isConfirmed ? YDTheme.success : YDTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
private struct YDSettingsView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var embyToken = ""
    @State private var gatewayToken = ""
    @State private var tokensLoaded = false
    @State private var error: String?
    @State private var saved = false
    @State private var confirmingLiveMode = false
    @AppStorage("appearance") private var appearance = "system"
    @State private var isTestingConnection = false
    @State private var connectionLines: [String] = []
    @State private var capabilities: GatewayCapabilities?
    @State private var capabilityError: String?
    @State private var connectionGeneration = UUID()

    // Bind each field through the published value type; no detached settings copy.
    private var demoBinding: Binding<Bool> {
        Binding(
            get: { store.isDemo },
            set: { enabled in
                if enabled {
                    store.isDemo = true
                } else {
                    confirmingLiveMode = true
                }
            }
        )
    }

    var body: some View {
        Form {
            brandingSection
            appearanceSection
            modeSection
            embySection
            gatewaySection
            connectionSection
            capabilitiesSection
            securitySection
            saveSection
            importSection
            aboutSection
        }
        .scrollContentBackground(.hidden)
        .background(YDTheme.background)
        .navigationTitle("设置")
        .tint(YDTheme.gold)
        .ydErrorAlert($error)
        .alert("切换到真实服务？", isPresented: $confirmingLiveMode) {
            Button("取消", role: .cancel) {}
            Button("切换") { store.isDemo = false }
        } message: {
            Text("后续查库、搜索和任务读取将连接已配置的服务；解锁与转存需在搜索页手动确认。未配置的服务会返回错误。")
        }
        .alert("已保存", isPresented: $saved) {
            Button("好", role: .cancel) {}
        } message: {
            Text("连接设置已保存，令牌已写入系统 Keychain。保存不等于连接验证，可通过查库或搜索检查服务。")
        }
        .onAppear {
            guard !tokensLoaded else { return }
            embyToken = KeychainStore.read("embyToken")
            gatewayToken = KeychainStore.read("gatewayToken")
            tokensLoaded = true
        }
        .onChange(of: store.isDemo) { _, _ in resetConnectionReport() }
        .onChange(of: store.settings.embyURL) { _, _ in resetConnectionReport() }
        .onChange(of: store.settings.embyUserID) { _, _ in resetConnectionReport() }
        .onChange(of: store.settings.gatewayURL) { _, _ in resetConnectionReport() }
        .onChange(of: store.settings.allowInsecureHTTP) { _, _ in resetConnectionReport() }
    }

    private var brandingSection: some View {
        Section {
            HStack(spacing: 15) {
                Image(systemName: "film.stack.fill")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(YDTheme.gold)
                    .frame(width: 58, height: 58)
                    .background(YDTheme.gold.opacity(0.1), in: RoundedRectangle(cornerRadius: 17))
                VStack(alignment: .leading, spacing: 5) {
                    Text("影袋").font(.title2.bold()).foregroundStyle(YDTheme.text)
                    Text("把期待，收进口袋。")
                        .font(.caption).foregroundStyle(YDTheme.muted)
                }
            }
            .padding(.vertical, 7)
        }
        .listRowBackground(YDTheme.surface)
    }

    private var appearanceSection: some View {
        Section {
            Picker("显示外观", selection: $appearance) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }
        } header: { Text("外观") } footer: {
            Text("暖白与深海蓝随你的选择切换；外观设置自动保存。")
        }
        .listRowBackground(YDTheme.surface)
    }

    private var connectionSection: some View {
        Section {
            Button { Task { await testConnection() } } label: {
                HStack(spacing: 10) {
                    if isTestingConnection { ProgressView().tint(YDTheme.gold) }
                    else { Image(systemName: "network") }
                    Text(isTestingConnection ? "正在测试只读连接…" : "测试连接")
                }
            }
            .disabled(isTestingConnection)
            connectionStatusRow("library · 媒体库", keywords: ["emby", "library", "媒体库"], capability: capabilities?.library)
            connectionStatusRow("search · 影片搜索", keywords: ["影片搜索", "search"], capability: capabilities?.search)
            connectionStatusRow("tasks · 任务读取", keywords: ["任务", "tasks"], capability: nil)
            if !connectionLines.isEmpty {
                DisclosureGroup("完整只读测试报告") {
                    ForEach(Array(connectionLines.enumerated()), id: \.offset) { line in
                        Text(line.element).font(.caption).foregroundStyle(YDTheme.muted)
                            .textSelection(.enabled)
                    }
                }
            }
        } header: { Text("连接诊断 · 各接口独立") } footer: {
            Text("先保存令牌再测试。测试只执行能力查询、查库、搜索与任务读取，不扣费、不提交；真实解锁与转存需在搜索页二次确认。某一接口成功不代表其他接口可用。")
        }
        .listRowBackground(YDTheme.surface)
    }

    private func connectionStatusRow(_ title: String, keywords: [String], capability: Bool?) -> some View {
        let matched = connectionLines.filter { line in
            keywords.contains { line.lowercased().contains($0.lowercased()) }
        }
        let fallback = capability.map { $0 ? "网关声明可读 · 尚未独立验证" : "网关未声明支持" } ?? "尚未测试"
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(YDTheme.text)
            Text(isTestingConnection ? "检测中…" : (matched.isEmpty ? fallback : matched.joined(separator: "\n")))
                .font(.caption).foregroundStyle(YDTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
    }

    private var capabilitiesSection: some View {
        Section {
            if let capabilities {
                LabeledContent("查库读取", value: capabilities.library ? "网关声明支持" : "未声明支持")
                LabeledContent("资源搜索", value: capabilities.search ? "网关声明支持" : "未声明支持")
                LabeledContent("任务进度能力", value: capabilities.progress)
                if let version = capabilities.version { LabeledContent("网关版本", value: version) }
                LabeledContent("网关提交声明", value: capabilities.submit ? "服务支持 · 本应用禁用" : "不支持")
                LabeledContent("付费解锁声明", value: capabilities.paidUnlock ? "服务支持 · 本应用禁用" : "不支持")
            } else {
                Text(capabilityError ?? "点击测试连接后，读取网关 capabilities。")
                    .font(.caption).foregroundStyle(YDTheme.muted)
            }
            Label("真实下载始终关闭", systemImage: "lock.shield")
                .font(.subheadline.weight(.semibold)).foregroundStyle(YDTheme.gold)
        } header: { Text("服务能力 · 只读展示") } footer: {
            Text("可读不等于可提交。即使服务声明 submit 或 paidUnlock 可用，本版本也不执行生产提交、付费解锁、下载或媒体库写入。")
        }
        .listRowBackground(YDTheme.surface)
    }

    private func testConnection() async {
        guard !isTestingConnection else { return }
        let generation = UUID()
        connectionGeneration = generation
        let demoAtStart = store.isDemo
        isTestingConnection = true
        connectionLines = []
        capabilities = nil
        capabilityError = nil
        defer { if connectionGeneration == generation { isTestingConnection = false } }
        let report = await store.connectionReport()
        guard generation == connectionGeneration, demoAtStart == store.isDemo else { return }
        connectionLines = report
        do {
            let result = try await store.capabilities()
            guard generation == connectionGeneration, demoAtStart == store.isDemo else { return }
            capabilities = result
        } catch {
            guard generation == connectionGeneration, demoAtStart == store.isDemo else { return }
            capabilityError = "能力读取失败：\(error.localizedDescription)"
        }
    }

    private func resetConnectionReport() {
        connectionGeneration = UUID()
        isTestingConnection = false
        connectionLines = []
        capabilities = nil
        capabilityError = nil
    }

    private var modeSection: some View {
        Section {
            Toggle(isOn: demoBinding) {
                Label("演示模式", systemImage: "sparkles")
            }
            YDModeNotice(isDemo: store.isDemo)
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 12, trailing: 12))
        } header: { Text("运行模式") } footer: {
            Text("演示内容仅用于体验界面，不代表实际媒体库、可用资源或真实下载状态。")
        }
        .listRowBackground(YDTheme.surface)
    }

    private var embySection: some View {
        Section {
            TextField("服务地址，如 https://emby.example.com", text: $store.settings.embyURL)
                .keyboardType(.URL)
                .textContentType(.URL)
                .accessibilityLabel("Emby 服务地址")
            TextField("Emby 用户 ID", text: $store.settings.embyUserID)
                .accessibilityLabel("Emby 用户 ID")
            SecureField("Emby API Token", text: $embyToken)
                .accessibilityLabel("Emby API 令牌")
        } header: {
            Label("Emby 媒体库", systemImage: "externaldrive")
        } footer: {
            Text("有 TMDB ID 的影片使用精准核验；旧片单无 ID 时回退片名匹配。服务地址可保留 /emby 等子路径；令牌只保存到系统 Keychain。")
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .listRowBackground(YDTheme.surface)
    }

    private var gatewaySection: some View {
        Section {
            TextField("网关地址，如 https://gateway.example.com", text: $store.settings.gatewayURL)
                .keyboardType(.URL)
                .textContentType(.URL)
                .accessibilityLabel("资源网关地址")
            SecureField("Gateway Token", text: $gatewayToken)
                .accessibilityLabel("网关令牌")
        } header: {
            Label("资源与任务网关", systemImage: "network")
        } footer: {
            Text("搜索、能力查询和任务读取使用此连接。真实提交、付费解锁与下载始终关闭。")
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .listRowBackground(YDTheme.surface)
    }

    private var securitySection: some View {
        Section {
            Toggle("允许不安全的 HTTP", isOn: $store.settings.allowInsecureHTTP)
            if store.settings.allowInsecureHTTP {
                Label("HTTP 不加密，令牌与请求可能被窃听。仅建议用于可信局域网。", systemImage: "exclamationmark.shield")
                    .font(.caption).foregroundStyle(YDTheme.gold)
            }
        } header: { Text("连接安全") } footer: {
            Text("HTTP 默认拒绝，仅显式开启此开关后允许。建议始终使用 HTTPS；HTTP 是否可连接还取决于 App 的 ATS 配置。")
        }
        .listRowBackground(YDTheme.surface)
    }

    private var saveSection: some View {
        Section {
            Button { save() } label: {
                Label("保存连接与令牌", systemImage: "lock.shield")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 5)
            }
        } footer: {
            Text("字段编辑立即更新当前会话；点击保存后持久化。留空令牌并保存会覆盖原令牌。")
        }
        .listRowBackground(YDTheme.elevated)
    }

    private var importSection: some View {
        Section {
            Button { store.importShares() } label: {
                Label("导入共享收片", systemImage: "square.and.arrow.down")
            }
        } header: { Text("本地收片") } footer: {
            Text("读取共享收片队列；结果与错误由数据层返回。不会自动搜索或提交资源。")
        }
        .listRowBackground(YDTheme.surface)
    }

    private var aboutSection: some View {
        Section {
            Label("原生 SwiftUI · iOS 17+", systemImage: "iphone")
            Label("TMDB 安全图片 · 失败回退本地封面", systemImage: "paintpalette")
            Label("仅获取你拥有合法权利的内容", systemImage: "checkmark.shield")
        } header: { Text("关于影袋") }
            .font(.caption)
            .foregroundStyle(YDTheme.muted)
            .listRowBackground(YDTheme.surface)
    }

    private func save() {
        do {
            try KeychainStore.write(embyToken.trimmingCharacters(in: .whitespacesAndNewlines), for: "embyToken")
            try KeychainStore.write(gatewayToken.trimmingCharacters(in: .whitespacesAndNewlines), for: "gatewayToken")
            try store.saveSettings()
            saved = true
        } catch {
            self.error = "保存未全部完成，请检查后重试。部分令牌可能已写入 Keychain。\n\(error.localizedDescription)"
        }
    }
}
