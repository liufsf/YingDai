//
//  Views.swift
//  TgChannelArchiver
//

import SwiftUI
import UIKit

// MARK: - 根视图

struct ContentView: View {
    @StateObject private var auth = AuthController()
    @State private var configured = ApiCredentials.isConfigured

    var body: some View {
        Group {
            if !configured {
                ApiSetupView { configured = true }
            } else if auth.isLoggedIn {
                LinkDownloadView()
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
    var onDone: () -> Void = {}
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
                        .autocorrectionDisabled()
                    SecureField("api_hash", text: $apiHash)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                Section {
                    Button("保存") {
                        ApiCredentials.save(id: apiIdText, hash: apiHash)
                        onDone()
                    }
                    .disabled(Int(apiIdText.trimmingCharacters(in: .whitespaces)) ?? 0 <= 0 || apiHash.trimmingCharacters(in: .whitespaces).isEmpty)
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
            Form {
                Section("状态") {
                    Text(statusText)
                        .font(.callout)
                }

                if auth.phoneNumberPrompt {
                    Section("手机号") {
                        TextField("含国家码，如 +8613800000000", text: $phone)
                            .keyboardType(.phonePad)
                            .autocorrectionDisabled()
                        Button("发送验证码") {
                            Task { await auth.submitPhone(phone) }
                        }
                        .disabled(phone.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                if auth.codePrompt {
                    Section("登录验证码") {
                        TextField("Telegram 发来的验证码", text: $code)
                            .keyboardType(.numberPad)
                            .autocorrectionDisabled()
                        Button("提交验证码") {
                            Task { await auth.submitCode(code) }
                        }
                        .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                if auth.passwordPrompt {
                    Section("两步验证密码") {
                        SecureField("密码", text: $password)
                        Button("提交密码") {
                            Task { await auth.submitPassword(password) }
                        }
                        .disabled(password.isEmpty)
                    }
                }

                if let e = auth.errorMessage {
                    Section {
                        Text(e).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("登录 Telegram")
        }
    }

    private var statusText: String {
        switch auth.state {
        case "authorizationStateWaitTdlibParameters": return "初始化中…"
        case "authorizationStateWaitPhoneNumber": return "请输入手机号登录"
        case "authorizationStateWaitCode": return "请输入验证码"
        case "authorizationStateWaitPassword": return "需要两步验证密码"
        case "authorizationStateReady": return "已登录"
        default: return "等待中…"
        }
    }
}

// MARK: - 链接下载主界面

struct LinkDownloadView: View {
    @StateObject private var vm = LinkDownloadViewModel()
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            Form {
                Section("消息链接") {
                    TextField("https://t.me/频道名/123", text: $vm.linkText, axis: .vertical)
                        .lineLimit(1...3)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    HStack {
                        Button("粘贴") {
                            if let s = UIPasteboard.general.string {
                                vm.linkText = s.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        }
                        Spacer()
                        Button(vm.fetching ? "解析中…" : "解析") {
                            Task { await vm.parse() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(vm.fetching || vm.linkText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                if vm.fetching {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(vm.status).font(.caption)
                        }
                    }
                }

                if let f = vm.fetched {
                    Section("消息") {
                        LabeledContent("频道", value: f.chatTitle.isEmpty ? "id:\(f.chatId)" : f.chatTitle)
                        ForEach(f.messages) { m in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(m.dateString).font(.caption2).foregroundStyle(.secondary)
                                if !m.displayText.isEmpty {
                                    Text(m.displayText).font(.callout).lineLimit(8)
                                }
                                if let kind = m.mediaKind {
                                    Text("\(kind) · \(m.fileName ?? "-") · \(sizeText(m.fileSize))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("无媒体").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if !f.mediaMessages.isEmpty {
                        Section {
                            Button {
                                Task { await vm.download() }
                            } label: {
                                if vm.downloading {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                        Text("下载中 \(Int(vm.progress * 100))%")
                                    }
                                } else {
                                    Label("下载媒体", systemImage: "arrow.down.circle")
                                }
                            }
                            .disabled(vm.downloading)
                            if vm.downloading {
                                ProgressView(value: vm.progress)
                            }
                        }
                    } else {
                        Section {
                            Text("这条消息没有可下载的媒体").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                if !vm.saved.isEmpty {
                    Section("已保存（「文件」App → 我的 iPhone → 频道归档器）") {
                        ForEach(vm.saved, id: \.self) { url in
                            ShareLink(item: url) {
                                Label(url.lastPathComponent, systemImage: "doc")
                            }
                        }
                    }
                }

                if let e = vm.error {
                    Section {
                        Text(e).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("链接下载")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) {
                ApiSetupView { showSettings = false }
            }
        }
    }

    private func sizeText(_ s: Int64?) -> String {
        guard let s = s, s > 0 else { return "大小未知" }
        return ByteCountFormatter.string(fromByteCount: s, countStyle: .file)
    }
}

@MainActor
final class LinkDownloadViewModel: ObservableObject {
    @Published var linkText = ""
    @Published var fetching = false
    @Published var status = ""
    @Published var fetched: FetchedLinkMessage?
    @Published var downloading = false
    @Published var progress: Double = 0
    @Published var saved: [URL] = []
    @Published var error: String?

    func parse() async {
        error = nil
        saved = []
        fetched = nil
        progress = 0
        guard let link = ArchiveEngine.shared.parseMessageLink(linkText) else {
            error = LinkError.invalidLink.errorDescription
            return
        }
        fetching = true
        status = "解析中…"
        do {
            let f = try await ArchiveEngine.shared.fetchMessage(link: link) { [weak self] msg in
                DispatchQueue.main.async { self?.status = msg }
            }
            fetched = f
        } catch {
            self.error = error.localizedDescription
        }
        fetching = false
    }

    func download() async {
        guard let f = fetched else { return }
        downloading = true
        progress = 0
        error = nil
        do {
            let urls = try await ArchiveEngine.shared.downloadAll(fetched: f) { [weak self] p in
                DispatchQueue.main.async { self?.progress = p }
            }
            saved = urls
        } catch {
            self.error = error.localizedDescription
        }
        downloading = false
    }
}
