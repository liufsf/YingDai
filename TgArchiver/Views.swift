//
//  Views.swift
//  TgChannelArchiver
//

import SwiftUI

// MARK: - 主入口

struct ContentView: View {
    @StateObject private var auth = AuthController()
    @ObservedObject private var engine = ArchiveEngine.shared
    @State private var configured = ApiCredentials.isConfigured

    var body: some View {
        Group {
            if !configured {
                ApiSetupView { configured = true }
            } else if auth.isLoggedIn {
                ChannelListView(auth: auth)
            } else {
                LoginFlowView(auth: auth)
            }
        }
        .onAppear { if configured { auth.boot() } }
        .onChange(of: configured) { _, new in
            if new { auth.boot() }
        }
    }
}

// MARK: - 首次设置：api_id / api_hash

struct ApiSetupView: View {
    var onDone: () -> Void
    @State private var apiIdText = ""
    @State private var apiHash = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("需要先在 my.telegram.org 用你的 Telegram 手机号登录 → API development tools 创建一个应用，把得到的 api_id 和 api_hash 填到下面。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("API 凭据") {
                    TextField("api_id（纯数字）", text: $apiIdText)
                        .keyboardType(.numberPad)
                    SecureField("api_hash", text: $apiHash)
                }
                Section {
                    Button("保存并开始登录") {
                        ApiCredentials.save(id: apiIdText, hash: apiHash)
                        onDone()
                    }
                    .disabled(Int(apiIdText) ?? 0 <= 0 || apiHash.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("初始设置")
        }
    }
}

// MARK: - 登录流

struct LoginFlowView: View {
    @ObservedObject var auth: AuthController
    @State private var phone = ""
    @State private var code = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.tint)
                Text("Telegram 频道归档器")
                    .font(.title2.bold())
                Text(statusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if auth.phoneNumberPrompt {
                    TextField("手机号（含国家码，如 +8613800000000）", text: $phone)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.phonePad)
                    Button("发送验证码") {
                        Task { await auth.submitPhone(phone) }
                    }
                    .buttonStyle(.borderedProminent)
                }

                if auth.codePrompt {
                    TextField("验证码", text: $code)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                    Button("提交验证码") {
                        Task { await auth.submitCode(code) }
                    }
                    .buttonStyle(.borderedProminent)
                }

                if auth.passwordPrompt {
                    SecureField("两步验证密码", text: $password)
                        .textFieldStyle(.roundedBorder)
                    Button("提交密码") {
                        Task { await auth.submitPassword(password) }
                    }
                    .buttonStyle(.borderedProminent)
                }

                if let err = auth.errorMessage {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            }
            .padding(28)
        }
    }

    private var statusText: String {
        switch auth.state {
        case "authorizationStateWaitPhoneNumber": return "请输入手机号登录"
        case "authorizationStateWaitCode": return "请输入收到的验证码"
        case "authorizationStateWaitPassword": return "请输入两步验证密码"
        case "authorizationStateReady": return "已登录"
        default: return "正在初始化…"
        }
    }
}

// MARK: - 频道列表

struct ChannelListView: View {
    @ObservedObject var auth: AuthController
    @StateObject private var vm = ChannelListViewModel()

    var body: some View {
        NavigationStack {
            Group {
                if vm.loading && vm.channels.isEmpty {
                    ProgressView("正在加载频道…")
                } else if vm.channels.isEmpty {
                    ContentUnavailableView("没有频道", systemImage: "tray",
                                           description: Text("请先加入一些频道，或点右上角手动解析"))
                } else {
                    List(vm.channels) { ch in
                        NavigationLink(destination: ChannelDetailView(channel: ch)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ch.displayName).font(.body)
                                Text(ch.handle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .refreshable { await vm.reload() }
                }
            }
            .navigationTitle("我的频道")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await vm.reload() }
                    } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .task { await vm.reload() }
        }
    }
}

@MainActor
final class ChannelListViewModel: ObservableObject {
    @Published var channels: [Channel] = []
    @Published var loading = false

    func reload() async {
        loading = true
        defer { loading = false }
        do {
            channels = try await ArchiveEngine.shared.loadChannels()
        } catch {
            // 失败保留旧数据
        }
    }
}

// MARK: - 频道详情 / 归档

struct ChannelDetailView: View {
    let channel: Channel
    @StateObject private var vm = ChannelDetailViewModel()
    @ObservedObject private var engine = ArchiveEngine.shared

    var body: some View {
        List {
            Section("频道信息") {
                LabeledContent("名称", value: channel.displayName)
                LabeledContent("标识", value: channel.handle)
                LabeledContent("成员", value: "\(channel.memberCount)")
                if channel.isPrivate {
                    Text("私密频道（仅成员可见）").font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("归档") {
                Stepper("消息条数上限：\(vm.limit)", value: $vm.limit, in: 50...5000, step: 50)
                Toggle("同时下载媒体文件", isOn: $vm.downloadMedia)
                Button {
                    Task { await vm.start(channel: channel) }
                } label: {
                    Label(vm.running ? "归档中…" : "开始归档", systemImage: "arrow.down.circle")
                }
                .disabled(vm.running)

                if !vm.progress.isEmpty {
                    Text(vm.progress).font(.caption).foregroundStyle(.secondary)
                }
                if let err = vm.error {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            }

            if !engine.tasks.isEmpty {
                Section("下载任务") {
                    ForEach(engine.tasks.prefix(20)) { task in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(task.fileName).font(.caption).lineLimit(1)
                                Spacer()
                                Text(task.state.rawValue).font(.caption2).foregroundStyle(.secondary)
                            }
                            if task.state == .running {
                                ProgressView(value: task.progress)
                            }
                            if let e = task.error {
                                Text(e).font(.caption2).foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(channel.displayName)
        .onAppear { vm.syncPrevious(channel: channel) }
    }
}

@MainActor
final class ChannelDetailViewModel: ObservableObject {
    @Published var limit = 500
    @Published var downloadMedia = true
    @Published var running = false
    @Published var progress = ""
    @Published var error: String?

    private var ownerChatId: Int64?

    func syncPrevious(channel: Channel) {
        ownerChatId = channel.id
    }

    func start(channel: Channel) async {
        running = true
        error = nil
        progress = "启动中…"
        await ArchiveEngine.shared.archive(channel: channel, limit: limit,
                                           downloadMedia: downloadMedia) { msg in
            DispatchQueue.main.async { self.progress = msg }
        }
        running = false
        if let e = ArchiveEngine.shared.lastError { error = e }
    }
}
