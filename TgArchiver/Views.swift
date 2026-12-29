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
                ApiSetupView(isInitial: true) { configured = true }
            } else if auth.isLoggedIn {
                ForwardView(auth: auth)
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

// MARK: - API 凭据设置（首次 / 设置页，回显已保存的值）

struct ApiSetupView: View {
    var isInitial: Bool = false
    var onDone: () -> Void = {}
    @State private var apiIdText = ""
    @State private var apiHash = ""
    @State private var initialized = false

    private var savedHashExists: Bool { !ApiCredentials.apiHash.isEmpty }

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
                    SecureField(savedHashExists ? "api_hash 已保存（留空保持不变）" : "api_hash", text: $apiHash)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if savedHashExists && apiHash.isEmpty {
                        Label("已保存 api_hash（不显示，留空则继续沿用）", systemImage: "checkmark.seal")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
                Section {
                    Button("保存") {
                        let id = apiIdText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let h = apiHash.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalHash = h.isEmpty ? ApiCredentials.apiHash : h
                        ApiCredentials.save(id: id, hash: finalHash)
                        onDone()
                    }
                    .disabled(saveDisabled)
                }
            }
            .navigationTitle(isInitial ? "初始设置" : "API 凭据")
            .toolbar {
                if !isInitial {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭") { onDone() }
                    }
                }
            }
            .onAppear {
                // 回显已保存的凭据（仅回显 api_id；api_hash 不显示具体值）
                if !initialized {
                    initialized = true
                    let savedId = ApiCredentials.apiId
                    if savedId > 0 { apiIdText = String(savedId) }
                }
            }
        }
    }

    private var saveDisabled: Bool {
        let id = Int(apiIdText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let h = apiHash.trimmingCharacters(in: .whitespacesAndNewlines)
        if id <= 0 { return true }
        return h.isEmpty && !savedHashExists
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
                    HStack(spacing: 8) {
                        if !auth.isLoggedIn {
                            ProgressView()
                        }
                        Text(statusText)
                            .font(.callout)
                    }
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

// MARK: - 转发到收藏夹主界面

struct ForwardView: View {
    @ObservedObject var auth: AuthController
    @StateObject private var vm = ForwardViewModel()
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            Form {
                Section("登录账号") {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(auth.myDisplayName?.isEmpty == false ? auth.myDisplayName! : "已登录")
                                .font(.callout)
                            Text(accountLine)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("频道消息链接") {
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

                if vm.fetching || vm.forwarding {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(vm.status).font(.caption)
                        }
                    }
                }

                if let f = vm.fetched {
                    Section("消息预览") {
                        LabeledContent("频道", value: f.chatTitle.isEmpty ? "id:\(f.chatId)" : f.chatTitle)
                        ForEach(f.messages) { m in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(m.dateString).font(.caption2).foregroundStyle(.secondary)
                                    Spacer()
                                    Label(m.canForward ? "可转发" : (m.canCopy ? "允许复制" : "不允许转发"),
                                          systemImage: m.canForwardDirectly ? "arrowshape.turn.up.right" : "lock")
                                        .font(.caption2)
                                        .foregroundStyle(m.canForwardDirectly ? Color.green : Color.orange)
                                }
                                if !m.displayText.isEmpty {
                                    Text(m.displayText).font(.callout).lineLimit(8)
                                }
                                if let kind = m.mediaKind {
                                    Text("\(kind) · \(m.fileName ?? "-") · \(sizeText(m.fileSize))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("纯文字消息").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Section {
                        Button {
                            Task { await vm.forward() }
                        } label: {
                            if vm.forwarding {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("转发中…")
                                }
                            } else {
                                Label("转发到收藏夹", systemImage: "paperplane.fill")
                            }
                        }
                        .disabled(vm.forwarding || vm.fetching)
                        Text(f.messages.allSatisfy { $0.canForward }
                             ? "会直接转发到当前账号的 Telegram「收藏夹」（Saved Messages），保留原频道来源。"
                             : (f.messages.allSatisfy { $0.canCopy }
                                ? "会复制到当前账号的 Telegram「收藏夹」，不带原频道来源。"
                                : "这条内容不允许转发：会先尝试复用原文件快速发送到收藏夹（不下载）；如果 Telegram 拒绝，再下载原始媒体重新上传（不带原频道来源，显示为你本人发送）。"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("Telegram 单个文件上传上限为 2 GB（普通账号）；受限内容会消耗较多流量。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if let o = vm.outcome {
                    Section("结果") {
                        Label("收藏夹请求已受理（\(o.mode)）", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(o.detail).font(.caption).foregroundStyle(.secondary)
                        Text("打开 Telegram 即可在 Saved Messages / 收藏夹里看到。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let e = vm.error {
                    Section {
                        Text(e).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("转发到收藏夹")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) {
                ApiSetupView(isInitial: false) { showSettings = false }
            }
        }
    }

    private var accountLine: String {
        var parts: [String] = []
        if let u = auth.myUsername, !u.isEmpty { parts.append("@\(u)") }
        if let id = auth.myId { parts.append("id:\(id)") }
        return parts.isEmpty ? "登录状态已保存" : parts.joined(separator: " · ")
    }

    private func sizeText(_ s: Int64?) -> String {
        guard let s = s, s > 0 else { return "大小未知" }
        return ByteCountFormatter.string(fromByteCount: s, countStyle: .file)
    }
}

@MainActor
final class ForwardViewModel: ObservableObject {
    @Published var linkText = ""
    @Published var fetching = false
    @Published var forwarding = false
    @Published var status = ""
    @Published var fetched: FetchedLinkMessage?
    @Published var outcome: ForwardOutcome?
    @Published var error: String?

    func parse() async {
        error = nil
        outcome = nil
        fetched = nil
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

    func forward() async {
        guard let f = fetched else { return }
        forwarding = true
        error = nil
        outcome = nil
        status = "转发中…"
        do {
            let o = try await ArchiveEngine.shared.forwardToSaved(fetched: f) { [weak self] msg in
                DispatchQueue.main.async { self?.status = msg }
            }
            outcome = o
        } catch {
            self.error = error.localizedDescription
        }
        forwarding = false
    }
}
