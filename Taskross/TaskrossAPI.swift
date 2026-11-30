import CryptoKit
import Foundation

private struct Envelope<Value: Decodable>: Decodable { let data: Value }
private struct FetchResult: Decodable { let items: [TopicDetail] }
private struct WriteResult<Record: Decodable>: Decodable {
    struct Item: Decodable { let record: Record }
    let items: [Item]
}
private struct V1Page<Record: Decodable>: Decodable { let items: [Record]; let nextCursor: String? }
private struct UserResponse: Decodable { let user: Account }
private struct Accepted: Decodable {}
private struct PreparedUpload: Decodable { let uploadId: String; let uploadUrl: URL }

private struct Failure: Decodable {
    struct Details: Decodable { var applied: Bool? }
    var code: String?
    var retryable: Bool?
    var retryAfterMs: Int?
    var details: Details?
}

private final class SameOriginDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let target = request.url, TaskrossAPI.isAPIURL(target) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

@MainActor
final class TaskrossAPI {
    nonisolated static let origin = URL(string: "https://api.taskross.com")!
    private let session: URLSession
    private let defaults: UserDefaults
    private let wait: (Duration) async throws -> Void
    private let pendingKey = "taskross.pendingOperations.v1"
    private var sessionEpoch = UUID()
    var sessionExpired: (() -> Void)?

    init(session: URLSession? = nil, defaults: UserDefaults = .standard,
         wait: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = true
        configuration.httpCookieStorage = .shared
        self.session = session ?? URLSession(configuration: configuration, delegate: SameOriginDelegate(), delegateQueue: nil)
        self.defaults = defaults
        self.wait = wait
    }

    nonisolated static func isAPIURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == origin.host
            && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
    }

    static func fileLink(_ text: String) throws -> URL {
        guard let url = URL(string: text.trimmed), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { throw ClientError.invalidLink }
        return url
    }

    private func makeRequest(_ path: String, method: String, body: Fields? = nil) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: Self.origin)?.absoluteURL, Self.isAPIURL(url) else {
            throw ClientError.invalidResponse
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if method != "GET" && method != "HEAD" {
            request.setValue(Self.origin.absoluteString, forHTTPHeaderField: "Origin")
        }
        if let body {
            let data = try Wire.encoder.encode(body)
            guard data.count <= 262_144 else { throw ClientError.server(413, "payload_too_large", false) }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
        }
        return request
    }

    func perform(_ request: URLRequest, retry: Bool) async throws -> Data {
        let epoch = sessionEpoch
        for attempt in 0...2 {
            try Task.checkCancellation()
            guard sessionEpoch == epoch else { throw CancellationError() }
            let delay = Double(1 << attempt) * 0.35
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError {
                if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
                let transient: Set<URLError.Code> = [.timedOut, .cannotFindHost, .cannotConnectToHost,
                    .networkConnectionLost, .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable]
                guard retry, attempt < 2, transient.contains(error.code) else { throw ClientError.unavailable }
                try await wait(.seconds(delay))
                continue
            }
            try Task.checkCancellation()
            guard sessionEpoch == epoch else { throw CancellationError() }
            guard let http = response as? HTTPURLResponse else { throw ClientError.invalidResponse }
            if (200..<300).contains(http.statusCode) { return data }
            struct Problem: Decodable { var error: Failure? }
            let failure = (try? Wire.decoder.decode(Problem.self, from: data))?.error
            let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = failure?.code ?? raw?["code"] as? String ?? raw?["error"] as? String ?? ""
            let status = http.statusCode
            if status == 401, let path = request.url?.path, path.hasPrefix("/v1/") || path.hasPrefix("/v2/") {
                sessionEpoch = UUID()
                sessionExpired?()
            }
            let applied = failure?.details?.applied
            let transient = [408, 425, 429, 500, 502, 503, 504].contains(status)
            let error = ClientError.server(status, code, applied)
            guard retry, attempt < 2, transient, failure?.retryable != false, applied != true else { throw error }
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
            let serverDelay = max(Double(failure?.retryAfterMs ?? 0) / 1000, Self.retryInterval(retryAfter))
            guard serverDelay <= 12 else { throw error }
            try await wait(.seconds(max(delay, serverDelay)))
        }
        throw ClientError.unavailable
    }

    private static func retryInterval(_ value: String?) -> Double {
        guard let value else { return 0 }
        if let seconds = Double(value) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        return max(0, formatter.date(from: value)?.timeIntervalSinceNow ?? 0)
    }

    private func json<T: Decodable>(_ path: String, method: String = "GET", body: Fields? = nil,
                                    retry: Bool = true) async throws -> T {
        let data = try await perform(makeRequest(path, method: method, body: body), retry: retry)
        return try Wire.decoder.decode(T.self, from: data)
    }

    func currentAccount() async throws -> Account? {
        let result: UserResponse? = try await json("/api/auth/get-session")
        return result?.user
    }

    func signIn(email: String, password: String) async throws -> Account {
        let response: UserResponse = try await json("/api/auth/sign-in/email", method: "POST",
            body: ["email": .string(email), "password": .string(password), "rememberMe": .bool(true)], retry: false)
        sessionEpoch = UUID()
        return response.user
    }

    func signIn(googleIDToken: String, nonce: String) async throws -> Account {
        let response: UserResponse = try await json("/api/auth/sign-in/social", method: "POST", body: [
            "provider": "google", "idToken": .object(["token": .string(googleIDToken), "nonce": .string(nonce)])
        ], retry: false)
        sessionEpoch = UUID()
        return response.user
    }

    func signUp(name: String, email: String, password: String) async throws {
        let _: Accepted = try await json("/api/auth/sign-up/email", method: "POST",
            body: ["name": .string(name), "email": .string(email), "password": .string(password)], retry: false)
    }

    func resend(email: String) async throws {
        let _: Accepted = try await json("/api/auth/send-verification-email", method: "POST",
            body: ["email": .string(email)], retry: false)
    }

    func signOut() async throws {
        let _: Accepted = try await json("/api/auth/sign-out", method: "POST", body: [:], retry: false)
        sessionEpoch = UUID()
    }

    func workspaces() async throws -> [Workspace] {
        try await list("/v1/workspaces")
    }

    func connections(workspace: String) async throws -> [AgentConnection] {
        try await list("/v1/workspaces/\(workspace)/connections")
    }

    private func list<R: Decodable>(_ path: String) async throws -> [R] {
        var items: [R] = []
        var cursor: String?
        repeat {
            var components = URLComponents()
            components.path = path
            components.queryItems = [URLQueryItem(name: "limit", value: "100")]
            if let cursor { components.queryItems?.append(URLQueryItem(name: "cursor", value: cursor)) }
            let page: V1Page<R> = try await json(components.string!)
            items += page.items
            cursor = page.nextCursor
        } while cursor != nil
        return items
    }

    func createWorkspace(name: String, user: String) async throws -> Workspace {
        struct Created: Decodable { let id: String; let name: String }
        let created: Created = try await v1Write("/v1/workspaces", scope: user, body: ["name": .string(name)])
        return Workspace(id: created.id, name: created.name, role: "owner")
    }

    func revoke(connection: String, scope: String) async throws -> AgentConnection {
        try await v1Write("/v1/connections/\(connection)/revoke", scope: scope, body: [:])
    }

    private func v1Write<R: Decodable>(_ path: String, scope: String, body: Fields) async throws -> R {
        let operation = identity(scope: scope, route: path, method: "POST", content: try Wire.encoder.encode(body))
        var request = try makeRequest(path, method: "POST", body: body)
        request.setValue(operation.id, forHTTPHeaderField: "Idempotency-Key")
        let data = try await perform(request, retry: true)
        let record = try Wire.decoder.decode(R.self, from: data)
        forget(operation.key)
        return record
    }

    func search<R: Decodable>(_ type: R.Type, workspace: String, target: String, query: String,
                              filters: Fields = [:], cursor: String? = nil) async throws -> SearchPage<R> {
        var body: Fields = ["target": .string(target), "query": .string(query), "filters": .object(filters), "limit": .number(40)]
        if let cursor { body["cursor"] = .string(cursor) }
        let result: Envelope<SearchPage<R>> = try await json("/v2/workspaces/\(workspace)/tasks/search", method: "POST", body: body)
        return result.data
    }

    func fetch(workspace: String, id: String, categories: [EntryType] = EntryType.allCases,
               cursors: Fields = [:], deleted: Bool = false) async throws -> TopicDetail {
        let body: Fields = ["task_ids": .array([.string(id)]), "include": .array(categories.map { .string($0.rawValue) }),
            "content_limit": .number(10), "content_cursors": .object(cursors), "include_deleted": .bool(deleted)]
        let result: Envelope<FetchResult> = try await json("/v2/workspaces/\(workspace)/tasks/fetch", method: "POST", body: body)
        guard let detail = result.data.items.first(where: { $0.task.id == id }) else { throw ClientError.missing }
        return detail
    }

    func fetchHeaders(workspace: String, ids: [String]) async throws -> [Topic] {
        let body: Fields = ["task_ids": .array(ids.map(JSONValue.string))]
        let result: Envelope<FetchResult> = try await json("/v2/workspaces/\(workspace)/tasks/fetch", method: "POST", body: body)
        return result.data.items.map(\.task)
    }

    private func identity(scope: String, route: String, method: String, content: Data) -> (key: String, id: String) {
        var fingerprint = Data("\(scope)\n\(method)\n\(route)\n".utf8)
        fingerprint.append(content)
        let key = SHA256.hash(data: fingerprint).map { String(format: "%02x", $0) }.joined()
        var pending = defaults.dictionary(forKey: pendingKey) as? [String: String] ?? [:]
        if let id = pending[key] { return (key, id) }
        let id = UUID().uuidString
        pending[key] = id
        defaults.set(pending, forKey: pendingKey)
        return (key, id)
    }

    private func forget(_ key: String) {
        var pending = defaults.dictionary(forKey: pendingKey) as? [String: String] ?? [:]
        pending.removeValue(forKey: key)
        defaults.set(pending, forKey: pendingKey)
    }

    func write<R: Decodable>(_ type: R.Type, scope: String, workspace: String, route: String,
                             method: String = "POST", item: Fields) async throws -> R {
        let path = "/v2/workspaces/\(workspace)/\(route)"
        let items: JSONValue = .array([.object(item.merging(["client_ref": "item"]) { _, value in value })])
        let operation = identity(scope: scope, route: path, method: method, content: try Wire.encoder.encode(items))
        let body: Fields = ["operation_id": .string(operation.id), "items": items]
        do {
            let reply: Envelope<WriteResult<R>> = try await json(path, method: method, body: body)
            guard let record = reply.data.items.first?.record else { throw ClientError.invalidResponse }
            forget(operation.key)
            return record
        } catch ClientError.server(let status, let code, let applied) {
            if applied == false && (400..<500).contains(status) && ![408, 425, 429].contains(status) { forget(operation.key) }
            throw ClientError.server(status, code, applied)
        }
    }

    func upload(scope: String, workspace: String, topic: String, name: String, mime: String, bytes: Data) async throws -> Entry {
        guard (1...10_485_760).contains(bytes.count) else { throw ClientError.invalidFile }
        let path = "/v2/workspaces/\(workspace)/file-uploads"
        let body: Fields = ["name": .string(name), "mime_type": .string(mime), "size_bytes": .number(bytes.count)]
        var fingerprint = try Wire.encoder.encode(body)
        fingerprint.append(contentsOf: SHA256.hash(data: bytes))
        let operation = identity(scope: scope, route: path + "/" + topic, method: "POST", content: fingerprint)
        let readyKey = "taskross.uploadReady." + operation.key
        let epoch = sessionEpoch
        var prepare = try makeRequest(path, method: "POST", body: body)
        prepare.setValue(operation.id, forHTTPHeaderField: "Idempotency-Key")
        do {
            let uploadId: String
            if let ready = defaults.string(forKey: readyKey) {
                uploadId = ready
            } else {
                let data = try await perform(prepare, retry: true)
                let upload = try Wire.decoder.decode(Envelope<PreparedUpload>.self, from: data).data
                guard Self.isAPIURL(upload.uploadUrl), upload.uploadUrl.path == "/v2/file-uploads/\(upload.uploadId)/content" else {
                    throw ClientError.invalidResponse
                }
                guard sessionEpoch == epoch else { throw CancellationError() }
                var put = try makeRequest(upload.uploadUrl.absoluteString, method: "PUT")
                put.setValue(mime, forHTTPHeaderField: "Content-Type")
                put.httpBody = bytes
                _ = try await perform(put, retry: true)
                uploadId = upload.uploadId
                defaults.set(uploadId, forKey: readyKey)
            }
            guard sessionEpoch == epoch else { throw CancellationError() }
            let item: Fields = ["task_id": .string(topic), "action": "create", "data": .object([
                "name": .string(name), "kind": "upload", "upload_id": .string(uploadId)])]
            let entry = try await write(Entry.self, scope: scope, workspace: workspace, route: "tasks/files", item: item)
            defaults.removeObject(forKey: readyKey)
            forget(operation.key)
            return entry
        } catch ClientError.server(let status, let code, let applied) {
            if code == "upload_expired", applied == false {
                defaults.removeObject(forKey: readyKey)
                forget(operation.key)
            }
            throw ClientError.server(status, code, applied)
        }
    }

    func download(_ entry: Entry) async throws -> Data {
        guard entry.kind == "upload", let text = entry.url, let url = URL(string: text, relativeTo: Self.origin)?.absoluteURL,
              Self.isAPIURL(url), ["/v2/files/\(entry.id)", "/v1/files/\(entry.id)"].contains(url.path) else {
            throw ClientError.invalidLink
        }
        var request = try makeRequest(url.absoluteString, method: "GET")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        return try await perform(request, retry: true)
    }
}
