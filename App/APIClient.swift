import Foundation

/// Does not follow redirects: never forward auth headers to a different origin.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
struct APIClient {
    private struct ServerFailure: Decodable { let error: String? }
    let settings: AppSettings
    private func endpoint(_ base: String, path: [String], query: [URLQueryItem] = []) throws -> URL {
        guard var url = URL(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              parts.host != nil, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else {
            throw AppError.message("请在设置中填写有效服务地址，例如 https://media.example.com；不要在地址内填写密钥或查询参数")
        }
        if scheme == "http" && !settings.allowInsecureHTTP {
            throw AppError.message("当前地址使用明文 HTTP。建议 HTTPS；仅可信私网可在设置中允许 HTTP")
        }
        for part in path { url.appendPathComponent(part) }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw AppError.message("服务地址无效") }
        if !query.isEmpty { components.queryItems = query }
        guard let final = components.url else { throw AppError.message("无法生成请求地址") }
        return final
    }
    private func send<T: Decodable>(_ url: URL, token: String, header: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 25) async throws -> T {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError.message("请先在设置中填写服务凭据") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(header == "Authorization" ? "Bearer \(token)" : token, forHTTPHeaderField: header)
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw AppError.message("服务没有返回 HTTP 响应") }
        guard (200..<300).contains(response.statusCode) else {
            let code = response.statusCode
            // Surface the gateway's own reason (no secrets) before generic text.
            if let failure = try? JSONDecoder().decode(ServerFailure.self, from: data),
               let text = failure.error, !text.isEmpty, text.count <= 200 {
                throw AppError.message(text)
            }
            let message = [401: "凭据无效或已过期", 403: "没有访问权限", 404: "接口不存在，请检查地址及网关版本", 429: "请求过于频繁，请稍后再试"]
            throw AppError.message(message[code] ?? "请求失败（HTTP \(code)），请检查服务状态")
        }
        guard data.count < 8 * 1024 * 1024 else { throw AppError.message("响应过大，已拒绝解析") }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw AppError.message("响应格式不符合接口约定；请检查是否连接到兼容的影袋网关") }
    }
    func gateway<T: Decodable>(path: [String], query: [URLQueryItem] = []) async throws -> T {
        try await send(endpoint(settings.gatewayURL, path: path, query: query),
                       token: KeychainStore.read("gatewayToken"), header: "Authorization")
    }
    func prepareSubmission(mediaID: Int, resourceID: String, destinationID: String) async throws -> SubmissionQuote {
        struct Body: Encodable { let mediaID: Int; let resourceID: String; let destinationID: String }
        let data = try JSONEncoder().encode(Body(mediaID: mediaID, resourceID: resourceID, destinationID: destinationID))
        return try await send(endpoint(settings.gatewayURL, path: ["v1", "submission-quotes"]), token: KeychainStore.read("gatewayToken"), header: "Authorization", method: "POST", body: data)
    }
    func confirmSubmission(quote: SubmissionQuote, requestID: String) async throws -> SubmissionReceipt {
        try await confirmSubmission(quoteID: quote.quoteId, points: quote.points, requestID: requestID)
    }
    func confirmSubmission(quoteID: String, points: Double, requestID: String) async throws -> SubmissionReceipt {
        struct Body: Encodable { let quoteId: String; let requestId: String; let confirmedPoints: Double }
        let data = try JSONEncoder().encode(Body(quoteId: quoteID, requestId: requestID, confirmedPoints: points))
        // The server may spend time unlocking and submitting; do not cut it off early.
        return try await send(endpoint(settings.gatewayURL, path: ["v1", "submissions"]), token: KeychainStore.read("gatewayToken"), header: "Authorization", method: "POST", body: data, timeout: 90)
    }
    func submissionStatus(_ id: String) async throws -> SubmissionReceipt {
        try await gateway(path: ["v1", "submissions", id])
    }
    func submissions() async throws -> [SubmissionSummary] {
        try await gateway(path: ["v1", "submissions"])
    }
    func tvSearch(_ query: String) async throws -> [MediaInfo] {
        try await gateway(path: ["v1", "tv", "search"], query: [.init(name: "q", value: query)])
    }
    func tvDetails(_ id: Int) async throws -> MediaInfo {
        try await gateway(path: ["v1", "tv", String(id)])
    }
    func tvResources(_ id: Int, season: Int?) async throws -> [SearchResult] {
        let query = season.map { [URLQueryItem(name: "season", value: String($0))] } ?? []
        return try await gateway(path: ["v1", "tv", String(id), "resources"], query: query)
    }
    func submit(resourceID: String) async throws -> DownloadTask {
        throw AppError.message("真实下载尚未启用。本次只保存目录选择，不会解锁、扣积分或提交任务。")
    }
    func checkMedia(id: Int) async throws -> Bool {
        struct Result: Decodable { let exists: Bool }
        let result: Result = try await gateway(path: ["v1", "library"], query: [.init(name: "tmdb_id", value: String(id))])
        return result.exists
    }
    func checkLibrary(title: String) async throws -> Bool {
        let userID = settings.embyUserID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userID.isEmpty else { throw AppError.message("请先填写 Emby 用户 ID") }
        struct Item: Decodable { let Name: String; let OriginalTitle: String? }
        struct Page: Decodable { let Items: [Item] }
        let url = try endpoint(settings.embyURL, path: ["Users", userID, "Items"], query: [
            .init(name: "SearchTerm", value: title), .init(name: "Recursive", value: "true"),
            .init(name: "IncludeItemTypes", value: "Movie,Series"), .init(name: "Fields", value: "OriginalTitle"),
            .init(name: "Limit", value: "100")])
        let page: Page = try await send(url, token: KeychainStore.read("embyToken"), header: "X-Emby-Token")
        let normalize: (String) -> String = { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).trimmingCharacters(in: .whitespacesAndNewlines) }
        return page.Items.contains { normalize($0.Name) == normalize(title) || ($0.OriginalTitle.map(normalize) == normalize(title)) }
    }
}
