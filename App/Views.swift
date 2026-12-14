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
        .preferredColorScheme(.dark)
        .toolbarBackground(YDTheme.background, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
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
            YDEmptyState(symbol: "rectangle.stack.badge.plus", title: "给喜欢的电影留个位置", message: "添加片名与来源，建立你的待收清单。\n查库与资源提交都需要你主动操作。")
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
                        YDPoster(title: movie.title, accent: movie.accent)
                        Text(movie.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(YDTheme.text)
                            .lineLimit(2)
                        Label(libraryText(movie.isInLibrary), systemImage: librarySymbol(movie.isInLibrary))
                            .font(.caption2)
                            .foregroundStyle(movie.isInLibrary == true ? YDTheme.success : YDTheme.muted)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private func libraryText(_ value: Bool?) -> String {
    guard let value else { return "尚未查库" }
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
        .preferredColorScheme(.dark)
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
                    YDPoster(title: currentMovie.title, accent: currentMovie.accent, large: true)
                        .frame(maxWidth: 245)
                        .frame(maxWidth: .infinity)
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
                    Text("进入搜索页后，点击搜索才会发起请求。收片不等于入库；提交资源前还会再次确认。")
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
                Label(libraryText(checked ?? currentMovie.isInLibrary), systemImage: librarySymbol(checked ?? currentMovie.isInLibrary))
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
                Text("结果保存为本地快照，不修改 Emby。仅按片名或原名严格匹配，不做 TMDB ID 核验；同名匹配可能漏掉译名或年份差异，未找到同名条目不代表库内不存在。演示模式不查询真实库。")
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
private struct YDSearchView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var query: String
    @State private var results: [SearchResult] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var error: String?
    @State private var selectedResult: SearchResult?
    @State private var submittingID: String?
    @State private var successMessage: String?
    @State private var generation = UUID()
    @State private var lastQuery = ""
    @FocusState private var queryFocused: Bool

    init(initialQuery: String = "") {
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
        ZStack {
            YDBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    intro
                    searchBox
                    YDModeNotice(isDemo: store.isDemo)
                    if let successMessage {
                        Label(successMessage, systemImage: "checkmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(YDTheme.success)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(YDTheme.success.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    }
                    resultsSection
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.large)
        .ydErrorAlert($error)
        .confirmationDialog(
            store.isDemo ? "演示提交资源？" : "确认向网关提交资源？",
            isPresented: Binding(
                get: { selectedResult != nil },
                set: { if !$0 { selectedResult = nil } }
            ), titleVisibility: .visible
        ) {
            if let result = selectedResult {
                Button(store.isDemo ? "演示提交（不下载）" : "确认提交") {
                    selectedResult = nil
                    Task { await submit(result) }
                }
            }
            Button("取消", role: .cancel) { selectedResult = nil }
        } message: {
            Text(confirmationMessage)
        }
        .onChange(of: store.isDemo) { _, _ in resetResults() }
    }

    private var confirmationMessage: String {
        let title = selectedResult?.title ?? "所选资源"
        return store.isDemo
            ? "\(title)\n仅演示提交流程，不会发起实际下载。"
            : "\(title)\n提交至已配置的网关；服务可能据此创建实际下载任务。请确认有权获取此资源。"
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("寻找下一场光影。")
                .font(.title2.weight(.bold)).foregroundStyle(YDTheme.text)
            Text("输入片名，搜索可用资源；每次提交都由你决定。")
                .font(.subheadline).foregroundStyle(YDTheme.muted)
        }
    }

    private var searchBox: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(YDTheme.gold)
                TextField("搜索电影名称", text: $query)
                    .font(.body)
                    .foregroundStyle(YDTheme.text)
                    .focused($queryFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { launchSearch() }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(YDTheme.muted)
                    }
                    .accessibilityLabel("清空搜索词")
                }
            }
            .padding(15)
            .background(YDTheme.surface, in: RoundedRectangle(cornerRadius: 14))
            Button { launchSearch() } label: {
                HStack(spacing: 8) {
                    if isSearching { ProgressView().tint(YDTheme.background) }
                    Text(isSearching ? "正在搜索…" : "搜索资源")
                }
            }
            .buttonStyle(YDPrimaryButtonStyle())
            .disabled(isSearching || submittingID != nil || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder private var resultsSection: some View {
        if isSearching {
            VStack(spacing: 12) {
                ProgressView().tint(YDTheme.gold)
                Text(store.isDemo ? "正在读取演示资源…" : "正在向服务请求资源…")
                    .font(.caption).foregroundStyle(YDTheme.muted)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 40)
        } else if !results.isEmpty {
            HStack {
                Text("“\(lastQuery)”的资源").font(.headline)
                Spacer()
                Text("\(results.count) 项").font(.caption).foregroundStyle(YDTheme.muted)
            }
            .foregroundStyle(YDTheme.text)
            LazyVStack(spacing: 12) {
                ForEach(results) { result in
                    YDSearchResultCard(result: result, isDemo: store.isDemo, isSubmitting: submittingID == result.id) {
                        selectedResult = result
                    }
                    .disabled(submittingID != nil)
                }
            }
        } else if hasSearched {
            YDEmptyState(symbol: "magnifyingglass", title: "没有找到匹配资源", message: "试试更短的片名，或检查服务配置后重新搜索。")
        } else {
            YDEmptyState(symbol: "sparkle.magnifyingglass", title: "从一个片名开始", message: "不会自动搜索，不会后台提交。\n演示模式的搜索结果均为示例。")
        }
    }

    private func launchSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSearching, submittingID == nil else { return }
        queryFocused = false
        isSearching = true
        hasSearched = false
        results = []
        successMessage = nil
        lastQuery = text
        let requestID = UUID()
        generation = requestID
        Task {
            defer { if generation == requestID { isSearching = false } }
            do {
                let found = try await store.search(text)
                guard generation == requestID else { return }
                results = found
                hasSearched = true
            } catch {
                guard generation == requestID else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func submit(_ result: SearchResult) async {
        guard submittingID == nil else { return }
        let demoAtStart = store.isDemo
        submittingID = result.id
        defer { submittingID = nil }
        do {
            try await store.submit(result)
            guard demoAtStart == store.isDemo else { return }
            successMessage = demoAtStart ? "演示提交已完成，未触发实际下载。" : "资源已提交至网关，请在进度页查看服务返回的状态。"
        } catch { self.error = error.localizedDescription }
    }

    private func resetResults() {
        generation = UUID()
        results = []
        selectedResult = nil
        successMessage = nil
        hasSearched = false
        isSearching = false
    }
}

private struct YDSearchResultCard: View {
    let result: SearchResult
    let isDemo: Bool
    let isSubmitting: Bool
    let onSubmit: () -> Void

    var body: some View {
        YDCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "film.stack")
                        .font(.title2).foregroundStyle(YDTheme.gold)
                        .frame(width: 36, height: 40)
                    Text(result.title)
                        .font(.headline).foregroundStyle(YDTheme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isDemo { YDBadge(text: "示例") }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { tags }
                    VStack(alignment: .leading, spacing: 8) { tags }
                }
                Button(action: onSubmit) {
                    HStack {
                        if isSubmitting { ProgressView().tint(YDTheme.gold) }
                        Text(isSubmitting ? "正在提交…" : (isDemo ? "演示提交" : "提交资源"))
                        Spacer()
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 4)
                }
                .disabled(isSubmitting)
                .tint(YDTheme.gold)
            }
        }
    }

    @ViewBuilder private var tags: some View {
        YDBadge(text: result.quality.isEmpty ? "画质未知" : result.quality)
        YDBadge(text: result.size.isEmpty ? "大小未知" : result.size, color: YDTheme.muted)
        YDBadge(text: result.provider.isEmpty ? "来源未知" : result.provider, symbol: "externaldrive", color: YDTheme.muted)
    }
}

@MainActor
private struct YDProgressView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var isRefreshing = false
    @State private var hasLoaded = false

    var body: some View {
        ZStack {
            YDBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("每一份期待，都有回响。")
                            .font(.title2.weight(.bold)).foregroundStyle(YDTheme.text)
                        Text("\(store.tasks.count) 个任务 · 状态以服务返回为准")
                            .font(.subheadline).foregroundStyle(YDTheme.muted)
                    }
                    YDModeNotice(isDemo: store.isDemo)
                    if store.tasks.isEmpty {
                        YDEmptyState(symbol: "tray", title: "还没有任务", message: "搜索资源并确认提交后，可在这里查看进度。\n下拉刷新或点击右上角获取最新状态。")
                        if store.isDemo {
                            YDTaskRow(title: "星际漫游 · 进度样式预览", status: "演示中 · 非真实下载", progress: 0.62, isDemo: true)
                            Text("此卡片仅用于预览界面，不是实际任务。")
                                .font(.caption2).foregroundStyle(YDTheme.muted)
                        }
                    } else {
                        LazyVStack(spacing: 14) {
                            ForEach(store.tasks) { task in
                                YDTaskRow(title: task.title, status: task.status, progress: task.progress, isDemo: store.isDemo)
                            }
                        }
                    }
                    Text("影袋不会凭空推进进度。真实模式仅展示服务提供的任务；演示模式不会实际下载。")
                        .font(.caption).foregroundStyle(YDTheme.muted)
                }
                .padding(20)
            }
            .refreshable { await refresh() }
        }
        .navigationTitle("进度")
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            await refresh()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refresh() }
                } label: {
                    if isRefreshing { ProgressView().tint(YDTheme.gold) }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(isRefreshing)
                .accessibilityLabel("刷新任务进度")
            }
        }
    }

    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await store.refresh()
    }
}

private struct YDTaskRow: View {
    let title: String
    let status: String
    let progress: Double
    let isDemo: Bool

    private var boundedProgress: Double {
        progress.isFinite ? min(max(progress, 0), 1) : 0
    }

    var body: some View {
        YDCard {
            VStack(alignment: .leading, spacing: 15) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: boundedProgress >= 1 ? "checkmark.circle" : "arrow.down.circle")
                        .font(.title2.weight(.light))
                        .foregroundStyle(boundedProgress >= 1 ? YDTheme.success : YDTheme.gold)
                    Text(title)
                        .font(.headline).foregroundStyle(YDTheme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isDemo { YDBadge(text: "演示") }
                }
                ProgressView(value: boundedProgress, total: 1)
                    .tint(YDTheme.gold)
                HStack {
                    Text(status.isEmpty ? "状态未知" : status)
                        .font(.caption).foregroundStyle(YDTheme.muted)
                    Spacer()
                    Text("\(Int((boundedProgress * 100).rounded()))%")
                        .font(.system(.caption, design: .monospaced).weight(.medium))
                        .foregroundStyle(YDTheme.gold)
                }
            }
        }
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
            modeSection
            embySection
            gatewaySection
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
            Text("后续查库、搜索和确认提交将连接已配置的服务。切换本身不会创建下载任务；未配置的服务会返回错误。")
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
            Text("用于按片名或原名严格匹配同名条目，不做 TMDB ID 核验。服务地址可保留 /emby 等子路径；令牌只保存到系统 Keychain。")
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
            Text("搜索、提交和任务状态使用此连接。真实提交前会再次确认，不会因保存设置而下载。")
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
            Label("本地渐变封面 · 无网络图片", systemImage: "paintpalette")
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
