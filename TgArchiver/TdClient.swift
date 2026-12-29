//
//  TdClient.swift
//  TgChannelArchiver
//
//  TDLib 的 C/JSON 桥接层。通过 tdjson 的同步 API 收发 JSON 字符串。
//  TDLib 的 client_id 是 int32，请求用 td_send，回复通过 td_receive 轮询得到。
//

import Foundation
import Combine

// MARK: - C API 声明（libtdjson）

@_silgen_name("td_json_client_create")
func td_json_client_create() -> UnsafeMutableRawPointer?

@_silgen_name("td_json_client_send")
func td_json_client_send(_ client: UnsafeMutableRawPointer, _ query: UnsafePointer<CChar>)

@_silgen_name("td_json_client_receive")
func td_json_client_receive(_ client: UnsafeMutableRawPointer, _ timeout: Double) -> UnsafeMutablePointer<CChar>?

@_silgen_name("td_json_client_execute")
func td_json_client_execute(_ client: UnsafeMutableRawPointer?, _ query: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

@_silgen_name("td_json_client_destroy")
func td_json_client_destroy(_ client: UnsafeMutableRawPointer)

@_silgen_name("td_set_log_message_callback")
func td_set_log_message_callback(_ max_verbosity_level: Int32, _ callback: @convention(c) (Int32, UnsafePointer<CChar>?) -> Void)

// MARK: - 错误

enum TdError: LocalizedError {
    case notReady
    case timeout
    case backend(message: String)

    var errorDescription: String? {
        switch self {
        case .notReady: return "TDLib 尚未就绪"
        case .timeout: return "请求超时"
        case .backend(let m): return m
        }
    }
}

struct TdUpdate {
    let type: String
    let raw: [String: Any]
}

// MARK: - 客户端

final class TdClient: ObservableObject {

    static let shared = TdClient()

    private var client: UnsafeMutableRawPointer?
    private let queue = DispatchQueue(label: "best.liu.tgarchiver.td", qos: .utility)
    private var running = false
    private var pollThread: Thread?
    private let lock = NSLock()

    // 收到「请求回复」时按 @extra 匹配的 continuation
    private var pending: [String: CheckedContinuation<[String: Any], Error>] = [:]
    // 收到非请求类 update 时广播
    let updates = PassthroughSubject<TdUpdate, Never>()

    @Published var state = "waitingForParameters"

    private init() {}

    // MARK: 启动

    func start(databaseDirectory: String) {
        lock.lock()
        if client != nil { lock.unlock(); return }
        let c = td_json_client_create()
        client = c
        lock.unlock()

        guard c != nil else {
            DispatchQueue.main.async { self.state = "failedToCreateClient" }
            return
        }

        // 设置较高日志级别，但只输出 error 以上，避免刷屏
        _ = execute([
            "@type": "setLogVerbosityLevel",
            "new_verbosity_level": 1
        ])

        // 数据库目录：TDLib 需要可写目录
        let db = databaseDirectory
        try? FileManager.default.createDirectory(atPath: db, withIntermediateDirectories: true)

        // 关键：异步启动 TD 的 update 循环线程
        running = true
        let t = Thread { [weak self] in self?.receiveLoop() }
        t.name = "td-receive"
        t.stackSize = 1 << 20
        t.start()
        pollThread = t
    }

    private func receiveLoop() {
        guard let c = client else { return }
        while running {
            let resp = td_json_client_receive(c, 0.5)
            guard let r = resp else { continue }
            let str = String(cString: r)
            guard let data = str.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["@type"] as? String
            else { continue }

            if let extra = obj["@extra"] as? String {
                lock.lock()
                let cont = pending.removeValue(forKey: extra)
                lock.unlock()
                if let cont = cont {
                    cont.resume(returning: obj)
                    continue
                }
            }

            // 普通 update
            if type.hasPrefix("update") {
                DispatchQueue.main.async {
                    if type == "updateAuthorizationState", let s = obj["authorization_state"] as? [String: Any],
                       let st = s["@type"] as? String {
                        self.state = st
                    }
                }
                updates.send(TdUpdate(type: type, raw: obj))
            } else if type == "error" {
                // 无 @extra 的错误，记录但不崩溃
                #if DEBUG
                print("[TD] error:", obj["message"] ?? "")
                #endif
            }
        }
    }

    // MARK: 发送与等待

    @discardableResult
    private func execute(_ obj: [String: Any]) -> [String: Any]? {
        guard let c = client,
              let data = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: data, encoding: .utf8) else { return nil }
        let resp = str.withCString { td_json_client_execute(c, $0) }
        guard let r = resp else { return nil }
        let out = String(cString: r)
        return (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any]
    }

    /// 异步请求：分配 @extra，等待回复
    /// 请求并把 TDLib 的 error 对象转成 throw
    func requestChecked(_ raw: [String: Any], timeout: TimeInterval = 60) async throws -> [String: Any] {
        let r = try await request(raw, timeout: timeout)
        if (r["@type"] as? String) == "error" {
            let msg = r["message"] as? String ?? "TDLib error \(r["code"] ?? "")"
            throw TdError.backend(message: msg)
        }
        return r
    }

    func request(_ raw: [String: Any], timeout: TimeInterval = 60) async throws -> [String: Any] {
        var obj = raw
        let extra = UUID().uuidString
        obj["@extra"] = extra

        guard let c = client,
              let data = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: data, encoding: .utf8)
        else { throw TdError.notReady }

        return try await withCheckedThrowingContinuation { cont in
            lock.lock()
            pending[extra] = cont
            lock.unlock()

            queue.async { [weak self] in
                guard let c = self?.client else { return }
                str.withCString { td_json_client_send(c, $0) }
            }

            // 超时兜底
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let cont = self.pending.removeValue(forKey: extra)
                self.lock.unlock()
                cont?.resume(throwing: TdError.timeout)
            }
        }
    }

    // MARK: 便捷方法

    func isAuthorized() async -> Bool {
        do {
            let r = try await request(["@type": "getAuthorizationState"], timeout: 10)
            return (r["@type"] as? String) == "authorizationStateReady"
        } catch { return false }
    }

    func close() async {
        running = false
        lock.lock()
        let c = client
        client = nil
        lock.unlock()
        if let c = c { td_json_client_destroy(c) }
    }
}

// MARK: - API 凭据（my.telegram.org 申请，用户自填）

enum ApiCredentials {
    private static var fileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("api_credentials.json")
    }

    private static func fileValues() -> (String, String) {
        guard let data = try? Data(contentsOf: fileURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return ("", "") }
        return (obj["api_id"] as? String ?? "", obj["api_hash"] as? String ?? "")
    }

    static var apiId: Int {
        if let s = UserDefaults.standard.string(forKey: "tg_api_id"), let v = Int(s), v > 0 { return v }
        if let v = Int(fileValues().0), v > 0 { return v }
        let s = Bundle.main.object(forInfoDictionaryKey: "TdApiId") as? String ?? ""
        return Int(s) ?? 0
    }

    static var apiHash: String {
        if let s = UserDefaults.standard.string(forKey: "tg_api_hash"), !s.isEmpty { return s }
        let f = fileValues().1
        if !f.isEmpty { return f }
        return Bundle.main.object(forInfoDictionaryKey: "TdApiHash") as? String ?? ""
    }

    static var isConfigured: Bool { apiId > 0 && !apiHash.isEmpty }

    static func save(id: String, hash: String) {
        let i = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let h = hash.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(i, forKey: "tg_api_id")
        UserDefaults.standard.set(h, forKey: "tg_api_hash")
        UserDefaults.standard.synchronize()
        // 额外落一份文件到 Documents，UserDefaults 异常时不至于丢
        let obj: [String: Any] = ["api_id": i, "api_hash": h]
        if let data = try? JSONSerialization.data(withJSONObject: obj) {
            try? data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }
    }
}

// MARK: - 授权流程辅助

final class AuthController: ObservableObject {

    @Published var state: String = "waitingForParameters"
    @Published var phoneNumberPrompt: Bool = false
    @Published var codePrompt: Bool = false
    @Published var passwordPrompt: Bool = false
    @Published var isLoggedIn: Bool = false
    @Published var errorMessage: String?
    @Published var myId: Int64?
    @Published var myUsername: String?
    @Published var myDisplayName: String?

    private let td = TdClient.shared
    private var cancellables = Set<AnyCancellable>()

    private let dbDir: String = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("tddb").path
    }()

    private var booted = false
    private var paramsSent = false

    func boot() {
        guard !booted else { return }
        booted = true

        // 修复：先订阅 update，再启动 TDLib；否则启动瞬间的 updateAuthorizationState 可能丢失，
        // 导致已登录的会话看起来“变回未登录”。
        td.updates
            .sink { [weak self] u in self?.handle(u) }
            .store(in: &cancellables)

        td.start(databaseDirectory: dbDir)

        // 主动轮询授权状态：会话存在 Documents/tddb 里，重启后应直接是 authorizationStateReady
        Task { [weak self] in
            guard let self = self else { return }
            for _ in 0..<600 {
                if let t = await self.currentAuthorizationState() {
                    DispatchQueue.main.async { self.apply(t) }
                }
                let done = await MainActor.run { self.isLoggedIn }
                if done { break }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            _ = try? await self?.td.request([
                "@type": "setOption",
                "name": "online",
                "value": ["@type": "optionValueBoolean", "value": true] as [String: Any]
            ])
        }
    }

    private func currentAuthorizationState() async -> String? {
        guard let r = try? await td.request(["@type": "getAuthorizationState"], timeout: 10),
              let t = r["@type"] as? String
        else { return nil }
        return t
    }

    private func handle(_ u: TdUpdate) {
        guard u.type == "updateAuthorizationState",
              let s = u.raw["authorization_state"] as? [String: Any],
              let t = s["@type"] as? String
        else { return }
        DispatchQueue.main.async { self.apply(t) }
    }

    private func apply(_ t: String) {
        state = t
        switch t {
        case "authorizationStateWaitTdlibParameters":
            phoneNumberPrompt = false; codePrompt = false; passwordPrompt = false; isLoggedIn = false
            Task { await self.sendParameters() }
        case "authorizationStateWaitPhoneNumber":
            phoneNumberPrompt = true; codePrompt = false; passwordPrompt = false
        case "authorizationStateWaitCode":
            phoneNumberPrompt = false; codePrompt = true; passwordPrompt = false
        case "authorizationStateWaitPassword":
            passwordPrompt = true
        case "authorizationStateReady":
            isLoggedIn = true
            phoneNumberPrompt = false; codePrompt = false; passwordPrompt = false
            errorMessage = nil
            Task { await self.loadMe() }
        default:
            break
        }
    }

    @MainActor
    private func sendParameters() async {
        guard !paramsSent else { return }
        paramsSent = true
        let apiId = ApiCredentials.apiId
        let apiHash = ApiCredentials.apiHash
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dbPath = docs.appendingPathComponent("tddb").path
        try? FileManager.default.createDirectory(atPath: dbPath, withIntermediateDirectories: true)
        let files = docs.appendingPathComponent("tdfiles").path
        try? FileManager.default.createDirectory(atPath: files, withIntermediateDirectories: true)

        let req: [String: Any] = [
            "@type": "setTdlibParameters",
            "use_test_dc": false,
            "database_directory": dbPath,
            "files_directory": files,
            "database_encryption_key": "",
            "use_file_database": true,
            "use_chat_info_database": true,
            "use_message_database": true,
            "use_secret_chats": false,
            "api_id": apiId,
            "api_hash": apiHash,
            "system_language_code": "en",
            "device_model": "iPhone",
            "system_version": "iOS",
            "application_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3"
        ]
        do {
            let r = try await td.request(req, timeout: 30)
            if (r["@type"] as? String) == "error" {
                let m = r["message"] as? String ?? "TDLib 参数错误"
                if m.lowercased().contains("already") {
                    // 重复设置，忽略
                } else {
                    paramsSent = false
                    await MainActor.run { self.errorMessage = m }
                }
            }
        } catch {
            paramsSent = false
        }
    }

    private func loadMe() async {
        guard let r = try? await td.request(["@type": "getMe"], timeout: 15),
              (r["@type"] as? String) != "error"
        else { return }
        let id = r.int64("id")
        var uname: String?
        if let u = r["username"] as? String, !u.isEmpty {
            uname = u
        } else if let us = r["usernames"] as? [String: Any],
                  let active = us["active_usernames"] as? [String], let first = active.first {
            uname = first
        }
        let first = r["first_name"] as? String ?? ""
        let last = r["last_name"] as? String ?? ""
        let name = "\(first) \(last)".trimmingCharacters(in: .whitespaces)
        await MainActor.run {
            self.myId = id
            self.myUsername = uname
            self.myDisplayName = name
        }
    }

    func submitPhone(_ phone: String) async {
        await MainActor.run { self.errorMessage = nil }
        do {
            let r = try await td.request(["@type": "setAuthenticationPhoneNumber",
                                          "phone_number": phone.trimmingCharacters(in: .whitespacesAndNewlines)])
            if let m = r["message"] as? String { await MainActor.run { self.errorMessage = m } }
        } catch {
            await MainActor.run { self.errorMessage = error.localizedDescription }
        }
    }

    func submitCode(_ code: String) async {
        await MainActor.run { self.errorMessage = nil }
        do {
            let r = try await td.request(["@type": "checkAuthenticationCode",
                                          "code": code.trimmingCharacters(in: .whitespacesAndNewlines)])
            if let m = r["message"] as? String { await MainActor.run { self.errorMessage = m } }
        } catch {
            await MainActor.run { self.errorMessage = error.localizedDescription }
        }
    }

    func submitPassword(_ pw: String) async {
        await MainActor.run { self.errorMessage = nil }
        do {
            let r = try await td.request(["@type": "checkAuthenticationPassword", "password": pw])
            if let m = r["message"] as? String { await MainActor.run { self.errorMessage = m } }
        } catch {
            await MainActor.run { self.errorMessage = error.localizedDescription }
        }
    }
}
