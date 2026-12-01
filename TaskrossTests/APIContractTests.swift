import Foundation
import XCTest
@testable import Taskross

private final class Stub: URLProtocol, @unchecked Sendable {
    struct Reply { var status: Int; var body: String }
    struct Call { var request: URLRequest; var body: Data }
    final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [Reply] = []
        private var history: [Call] = []
        func reset(_ replies: [Reply]) { lock.withLock { self.replies = replies; history = [] } }
        func next(_ request: URLRequest) -> Reply {
            lock.withLock {
                var body = request.httpBody ?? Data()
                if body.isEmpty, let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        guard count > 0 else { break }
                        body.append(contentsOf: buffer.prefix(count))
                    }
                }
                history.append(Call(request: request, body: body))
                return replies.isEmpty ? Reply(status: 418, body: "{}") : replies.removeFirst()
            }
        }
        var calls: [Call] { lock.withLock { history } }
    }
    static let script = Script()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = Self.script.next(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class APIContractTests: XCTestCase {
    private let retry = Stub.Reply(status: 503, body: #"{"ok":false,"error":{"code":"temporary_unavailable","retryable":true,"details":{"applied":null}}}"#)
    private let success = Stub.Reply(status: 200, body: """
    {"ok":true,"data":{"items":[{"client_ref":"item","outcome":"created","record":{"task_id":"t","version":1,"task_title":"Archive","task_description":"Prints",
    "created_at":"2026-11-30T10:00:00.000Z","updated_at":"2026-11-30T10:00:00Z","last_activity_at":"2026-11-30T10:00:00+00:00"}}]}}
    """)

    private func client(_ defaults: UserDefaults) -> TaskrossAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return TaskrossAPI(session: URLSession(configuration: config), defaults: defaults, wait: { _ in })
    }

    func testGoogleCredentialOpensPersonalTaskLibrary() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        Stub.script.reset([
            .init(status: 200, body: #"{"user":{"id":"u","name":"Studio","email":"studio@example.com"}}"#)
        ])
        let store = LibraryStore(api: client(defaults), directory: directory, defaults: defaults)
        try await store.signIn(googleIDToken: "test-id-token", nonce: "test-nonce")
        XCTAssertEqual(store.account?.id, "u")
        XCTAssertFalse(store.isLocal)
        XCTAssertEqual(store.scope, "account:u")
        let calls = Stub.script.calls
        XCTAssertEqual(calls.map(\.request.url?.path), ["/api/auth/sign-in/social"])
        XCTAssertEqual(try JSONDecoder().decode(Fields.self, from: calls[0].body),
                       ["provider": "google", "idToken": .object(["token": "test-id-token", "nonce": "test-nonce"])])
        XCTAssertEqual(calls[0].request.value(forHTTPHeaderField: "Origin"), TaskrossAPI.origin.absoluteString)
    }

    func testExhaustedRetryAndRelaunchReuseOperationAndWireBody() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Stub.script.reset([retry, retry, retry, success, success])
        let item: Fields = ["task_title": "Archive", "task_description": "Prints"]
        let first = client(defaults)
        do {
            _ = try await first.write(Topic.self, scope: "account:u", route: "tasks", item: item)
            XCTFail("A transient failure must not report a successful save")
        } catch ClientError.server(503, _, _) {}
        let second = client(defaults)
        let saved = try await second.write(Topic.self, scope: "account:u", route: "tasks", item: item)
        XCTAssertEqual(saved.title, "Archive")
        _ = try await second.write(Topic.self, scope: "account:u", route: "tasks", item: item)
        let calls = Stub.script.calls
        XCTAssertEqual(calls.count, 5)
        XCTAssertEqual(Set(calls.prefix(4).map(\.body)).count, 1)
        XCTAssertNotEqual(calls[3].body, calls[4].body)
        let call = calls[0]
        XCTAssertEqual(call.request.url?.path, "/v1/tasks")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Origin"), "https://api.taskross.com")
        XCTAssertNil(call.request.value(forHTTPHeaderField: "Authorization"))
        let payload = try JSONDecoder().decode(Fields.self, from: call.body)
        XCTAssertNotNil(payload["operation_id"])
        XCTAssertEqual(payload["items"], .array([.object(["client_ref": "item", "task_title": "Archive", "task_description": "Prints"])]))
    }

    func testConflictAndKnownCommitNeverSilentlyRepeat() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let conflict = Stub.Reply(status: 409, body: #"{"error":{"code":"version_conflict","retryable":false,"details":{"applied":false}}}"#)
        let committed = Stub.Reply(status: 503, body: #"{"error":{"code":"temporary_unavailable","retryable":true,"details":{"applied":true}}}"#)
        let api = client(defaults)
        for failure in [conflict, committed] {
            Stub.script.reset([failure, success])
            do {
                _ = try await api.write(Topic.self, scope: "account:u", route: "tasks", item: ["task_title": "Archive", "task_description": "Prints"])
                XCTFail("The operation needs reconciliation")
            } catch ClientError.server {}
            XCTAssertEqual(Stub.script.calls.count, 1)
        }
    }

    func testSearchAndUserConnectionsUseTheirOwnFormats() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = client(defaults)
        Stub.script.reset([
            .init(status: 200, body: #"{"ok":true,"data":{"target":"tasks","items":[],"next_cursor":"next"}}"#),
            .init(status: 200, body: #"{"items":[{"id":"c","userId":"u","displayName":"Studio","status":"active"}],"nextCursor":"next+page"}"#),
            .init(status: 200, body: #"{"items":[],"nextCursor":null}"#),
            .init(status: 200, body: #"{"id":"c","displayName":"Studio","status":"revoked"}"#),
            .init(status: 200, body: #"{"ok":true,"data":{"agents":[{"agent_id":"a","app_name":"Cursor","agent_name":"Editor","avatar_url":"https://example.org/avatar.png"}],"next_cursor":null}}"#)
        ])
        let page = try await api.search(Topic.self, target: "tasks", query: "film", filters: ["group_id": .null], cursor: "p2")
        XCTAssertEqual(page.nextCursor, "next")
        let connections = try await api.connections()
        XCTAssertEqual(connections.map(\.displayName), ["Studio"])
        let revoked = try await api.revoke(connection: "c", scope: "account:u")
        XCTAssertEqual(revoked.status, "revoked")
        let agents = try await api.agents()
        XCTAssertEqual(agents.first?.avatarUrl, "https://example.org/avatar.png")
        XCTAssertEqual(agents.first?.appName, "Cursor")
        let calls = Stub.script.calls
        XCTAssertEqual(calls.map(\.request.url?.path), ["/v1/tasks/search", "/v1/connections", "/v1/connections", "/v1/connections/c", "/v1/agents"])
        let search = try JSONDecoder().decode(Fields.self, from: calls[0].body)
        XCTAssertNil(search["filters"])
        XCTAssertEqual(search["group_id"], .null)
        XCTAssertEqual(search["cursor"], "p2")
        XCTAssertEqual(calls[0].request.value(forHTTPHeaderField: "Origin"), TaskrossAPI.origin.absoluteString)
        let components = calls[2].request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "cursor" })?.value, "next+page")
        XCTAssertTrue(components?.percentEncodedQuery?.contains("next%2Bpage") == true)
        XCTAssertEqual(calls[3].request.httpMethod, "DELETE")
        XCTAssertNotNil(calls[3].request.value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testSignedInSearchIsIsolatedAndExpiredSessionClearsPrivateRecords() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let account = Stub.Reply(status: 200, body: #"{"user":{"id":"user","name":"Reader","email":"a@example.org"}}"#)
        let results = Stub.Reply(status: 200, body: """
        {"ok":true,"data":{"items":[{"record":{"task_id":"only-remote","task_title":"Private","task_description":"Details","created_at":"2026-10-01T10:00:00Z",
        "updated_at":"2026-10-01T10:00:00Z","last_activity_at":"2026-10-01T10:00:00Z","version":1},
        "match":{"fields":["title"],"snippet":"Private"}}],"next_cursor":null}}
        """)
        let denied = Stub.Reply(status: 401, body: #"{"ok":false,"error":{"code":"unauthenticated","retryable":false}}"#)
        Stub.script.reset([account, results, denied])
        let store = LibraryStore(api: client(defaults), directory: directory, defaults: defaults)
        try await store.signIn(googleIDToken: "fixture", nonce: "nonce")
        XCTAssertEqual(store.scope, "account:user")
        XCTAssertTrue(store.topics.isEmpty)
        await store.reload()
        XCTAssertEqual(store.topics.map(\.id), ["only-remote"])
        await store.reload()
        XCTAssertNil(store.account)
        XCTAssertTrue(store.needsSignIn)
        XCTAssertFalse(store.topics.contains { $0.id == "only-remote" })
        XCTAssertEqual(Stub.script.calls.count, 3)
    }

    func testLostAttachmentResponseReplaysOnlyTheBinding() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ready = Stub.Reply(status: 200, body: #"{"ok":true,"data":{"upload_id":"up","upload_url":"https://api.taskross.com/v1/file-uploads/up/content"}}"#)
        let put = Stub.Reply(status: 200, body: #"{"ok":true,"data":{"upload_id":"up","status":"ready"}}"#)
        let attached = Stub.Reply(status: 200, body: """
        {"ok":true,"data":{"items":[{"record":{"file_id":"f","version":1,"task_id":"t","created_at":"2026-11-30T10:00:00Z",
        "updated_at":"2026-11-30T10:00:00Z","upload_id":"up","file_name":"scan.txt","file_format":"txt","file_url":"https://api.taskross.com/v1/files/f"}}]}}
        """)
        Stub.script.reset([ready, put, retry, retry, retry, attached])
        let bytes = Data("scan".utf8)
        do {
            _ = try await client(defaults).upload(scope: "account:u", topic: "t", name: "scan.txt", mime: "text/plain", bytes: bytes)
            XCTFail("The binding response was lost")
        } catch ClientError.server(503, _, _) {}
        let result = try await client(defaults).upload(scope: "account:u", topic: "t", name: "scan.txt", mime: "text/plain", bytes: bytes)
        XCTAssertEqual(result.id, "f")
        let calls = Stub.script.calls
        XCTAssertEqual(calls.map(\.request.httpMethod), ["POST", "PUT", "POST", "POST", "POST", "POST"])
        XCTAssertEqual(calls.prefix(3).map(\.request.url?.path), ["/v1/file-uploads", "/v1/file-uploads/up/content", "/v1/tasks/files"])
        let payload = try JSONDecoder().decode(Fields.self, from: calls[2].body)
        XCTAssertEqual(payload["items"], .array([.object(["client_ref": "item", "task_id": "t", "action": "create",
            "data": .object(["file_name": "scan.txt", "file_format": "txt", "upload_id": "up"])])]))
        XCTAssertNotNil(calls[0].request.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertEqual(calls[1].request.value(forHTTPHeaderField: "Content-Type"), "text/plain")
        XCTAssertEqual(calls[1].body, bytes)
        XCTAssertEqual(Set(calls.suffix(4).map(\.body)).count, 1)
    }

    func testDetailDecodesIndependentCollectionsAndUsesMatchingCursors() async throws {
        let api = client(.standard)
        let reply = """
        {"ok":true,"data":{"items":[{"task":{"task_id":"t","task_title":"Archive","task_description":"Editions","task_cover_url":"https://example.org/cover.png",
        "version":2,"created_at":"2026-11-30T10:00:00Z","updated_at":"2026-11-30T10:00:00Z","last_activity_at":"2026-11-30T10:00:00Z"},
        "events":{"items":[{"event_id":"e","task_id":"t","created_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:00:00Z","version":1,
        "event_title":"Review","event_time_type":"range","event_start_time":"2026-12-02T16:00:00+08:00","event_end_time":"2026-12-02T17:00:00+08:00",
        "event_time_zone":"Asia/Shanghai","event_completed":false,"event_priority":"p1","event_tags":[],"event_checklists":[]}],"next_cursor":null},
        "references":{"items":[{"reference_id":"r","task_id":"t","created_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:00:00Z",
        "version":1,"reference_source":"https://example.org/print"}],"next_cursor":"next-reference"}}],"unavailable_ids":[]}}
        """
        Stub.script.reset([.init(status: 200, body: reply)])
        let detail = try await api.fetch(id: "t", categories: [.events, .references], cursors: ["references": "earlier-reference"], deleted: true)
        XCTAssertEqual(detail.task.coverUrl, "https://example.org/cover.png")
        XCTAssertEqual(detail.references?.items.first?.id, "r")
        XCTAssertEqual(detail.references?.nextCursor, "next-reference")
        XCTAssertNil(detail.threads)
        let entry = try XCTUnwrap(detail.events?.items.first)
        guard case .event(let event) = entry.content else { return XCTFail("Expected current Event fields") }
        XCTAssertTrue(event.isCalendarEvent)
        XCTAssertEqual(event.symbol, "calendar")
        XCTAssertNotNil(event.displayTime)
        let call = try XCTUnwrap(Stub.script.calls.first)
        XCTAssertEqual(call.request.url?.path, "/v1/tasks/fetch")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Origin"), TaskrossAPI.origin.absoluteString)
        let body = try JSONDecoder().decode(Fields.self, from: call.body)
        XCTAssertEqual(body["content_cursors"], .object(["references": "earlier-reference"]))
        XCTAssertEqual(body["include"], .array(["events", "references"]))
        XCTAssertEqual(body["include_deleted"], .bool(true))
    }

    func testColdLaunchKeepsAccountCacheOfflineAndRefreshesWhenServiceReturns() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let account = Stub.Reply(status: 200, body: #"{"user":{"id":"u","name":"Studio","email":"studio@example.com"}}"#)
        func search(_ title: String) -> Stub.Reply {
            .init(status: 200, body: """
            {"ok":true,"data":{"target":"tasks","items":[{"record":{"task_id":"t","task_title":"\(title)","task_description":"Editions",
            "version":1,"created_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:00:00Z","last_activity_at":"2026-12-01T10:00:00Z"}}],"next_cursor":null}}
            """)
        }
        Stub.script.reset([account, search("Previously loaded")])
        let original = LibraryStore(api: client(defaults), directory: directory, defaults: defaults)
        try await original.signIn(googleIDToken: "fixture", nonce: "nonce")
        await original.reload()
        let task = try XCTUnwrap(original.topics.first)
        let thread = Entry(id: "summary", taskId: task.id, content: .thread(.init(threadTitle: "Saved thread")))
        await original.rememberDetail(TopicDetail(task: task, threads: RecordPage(items: [thread])), deleted: false)

        Stub.script.reset(Array(repeating: retry, count: 6))
        let relaunched = LibraryStore(api: client(defaults), directory: directory, defaults: defaults)
        await relaunched.resume()
        XCTAssertEqual(relaunched.account?.id, "u")
        XCTAssertFalse(relaunched.awaitingSession)
        await relaunched.reload()
        XCTAssertEqual(relaunched.topics.map(\.title), ["Previously loaded"])
        let saved = await relaunched.cachedDetail(task.id, deleted: false)
        XCTAssertEqual(saved?.threads?.items.map(\.headline), ["Saved thread"])

        Stub.script.reset([search("Updated online")])
        await relaunched.reload()
        XCTAssertEqual(relaunched.topics.map(\.title), ["Updated online"])
        XCTAssertNil(relaunched.notice)

        Stub.script.reset([.init(status: 200, body: #"{"user":{"id":"other","name":"Other","email":"other@example.com"}}"#)])
        let switched = LibraryStore(api: client(defaults), directory: directory, defaults: defaults)
        try await switched.signIn(googleIDToken: "fixture", nonce: "nonce")
        XCTAssertTrue(switched.topics.isEmpty)
        let foreignDetail = await switched.cachedDetail(task.id, deleted: false)
        XCTAssertNil(foreignDetail)
    }
}
