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
    {"ok":true,"data":{"items":[{"client_ref":"item","outcome":"created","record":{"id":"t","version":1,"title":"Archive",
    "created_at":"2026-11-30T10:00:00.000Z","updated_at":"2026-11-30T10:00:00Z","last_activity_at":"2026-11-30T10:00:00+00:00"}}]}}
    """)

    private func client(_ defaults: UserDefaults) -> TaskrossAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return TaskrossAPI(session: URLSession(configuration: config), defaults: defaults, wait: { _ in })
    }

    func testGoogleCredentialCreatesTaskrossSessionAndLoadsWorkspaces() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        Stub.script.reset([
            .init(status: 200, body: #"{"user":{"id":"u","name":"Studio","email":"studio@example.com"}}"#),
            .init(status: 200, body: #"{"items":[{"id":"w","name":"Studio","role":"owner"}],"next_cursor":null}"#)
        ])
        let store = LibraryStore(api: client(defaults), directory: directory, defaults: defaults)
        try await store.signIn(googleIDToken: "test-id-token", nonce: "test-nonce")
        XCTAssertEqual(store.account?.id, "u")
        XCTAssertEqual(store.workspace?.id, "w")
        let calls = Stub.script.calls
        XCTAssertEqual(calls.map(\.request.url?.path), ["/api/auth/sign-in/social", "/v1/workspaces"])
        XCTAssertEqual(try JSONDecoder().decode(Fields.self, from: calls[0].body),
                       ["provider": "google", "idToken": .object(["token": "test-id-token", "nonce": "test-nonce"])])
        XCTAssertEqual(calls[0].request.value(forHTTPHeaderField: "Origin"), TaskrossAPI.origin.absoluteString)
    }

    func testExhaustedRetryAndRelaunchReuseOperationAndWireBody() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Stub.script.reset([retry, retry, retry, success, success])
        let item: Fields = ["title": "Archive"]
        let first = client(defaults)
        do {
            _ = try await first.write(Topic.self, scope: "u/w", workspace: "w", route: "tasks", item: item)
            XCTFail("A transient failure must not report a successful save")
        } catch ClientError.server(503, _, _) {}
        let second = client(defaults)
        let saved = try await second.write(Topic.self, scope: "u/w", workspace: "w", route: "tasks", item: item)
        XCTAssertEqual(saved.title, "Archive")
        _ = try await second.write(Topic.self, scope: "u/w", workspace: "w", route: "tasks", item: item)
        let calls = Stub.script.calls
        XCTAssertEqual(calls.count, 5)
        XCTAssertEqual(Set(calls.prefix(4).map(\.body)).count, 1)
        XCTAssertNotEqual(calls[3].body, calls[4].body)
        let call = calls[0]
        XCTAssertEqual(call.request.url?.path, "/v2/workspaces/w/tasks")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Origin"), "https://api.taskross.com")
        XCTAssertNil(call.request.value(forHTTPHeaderField: "Authorization"))
        let payload = try JSONDecoder().decode(Fields.self, from: call.body)
        XCTAssertNotNil(payload["operation_id"])
        XCTAssertEqual(payload["items"], .array([.object(["client_ref": "item", "title": "Archive"])]))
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
                _ = try await api.write(Topic.self, scope: "u/w", workspace: "w", route: "tasks", item: ["title": "Archive"])
                XCTFail("The operation needs reconciliation")
            } catch ClientError.server {}
            XCTAssertEqual(Stub.script.calls.count, 1)
        }
    }

    func testSearchCursorAndCookieLoginUseDistinctFormats() async throws {
        let api = client(.standard)
        Stub.script.reset([.init(status: 200, body: #"{"data":{"target":"tasks","items":[],"next_cursor":"next"}}"#),
                           .init(status: 200, body: #"{"token":"unused-session-field","user":{"id":"u","name":"A","email":"a@example.org"}}"#)])
        let page = try await api.search(Topic.self, workspace: "w", target: "tasks", query: "film", filters: ["group_id": .null], cursor: "p2")
        XCTAssertEqual(page.nextCursor, "next")
        _ = try await api.signIn(email: "a@example.org", password: "fixture")
        let calls = Stub.script.calls
        let search = try JSONDecoder().decode(Fields.self, from: calls[0].body)
        XCTAssertEqual(search["filters"], .object(["group_id": .null]))
        XCTAssertEqual(search["cursor"], "p2")
        XCTAssertNil(calls[0].request.url?.query)
        let auth = try JSONDecoder().decode(Fields.self, from: calls[1].body)
        XCTAssertEqual(auth["rememberMe"], .bool(true))
        XCTAssertNil(auth["remember_me"])
    }

    func testSignedInSearchIsIsolatedAndExpiredSessionClearsPrivateRecords() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let account = Stub.Reply(status: 200, body: #"{"user":{"id":"user","name":"Reader","email":"a@example.org"}}"#)
        let spaces = Stub.Reply(status: 200, body: #"{"items":[{"id":"one","name":"Archive","role":"viewer"}],"nextCursor":null}"#)
        let results = Stub.Reply(status: 200, body: """
        {"ok":true,"data":{"items":[{"record":{"id":"only-remote","title":"Private","created_at":"2026-10-01T10:00:00Z",
        "updated_at":"2026-10-01T10:00:00Z","last_activity_at":"2026-10-01T10:00:00Z","version":1},
        "match":{"fields":["title"],"snippet":"Private"}}],"next_cursor":null}}
        """)
        let denied = Stub.Reply(status: 401, body: #"{"ok":false,"error":{"code":"unauthenticated","retryable":false}}"#)
        Stub.script.reset([account, spaces, results, denied])
        let store = LibraryStore(api: client(defaults), directory: directory, defaults: defaults)
        try await store.signIn(email: "a@example.org", password: "fixture")
        XCTAssertEqual(store.workspace?.id, "one")
        XCTAssertFalse(store.writable)
        XCTAssertTrue(store.topics.isEmpty)
        await store.reload()
        XCTAssertEqual(store.topics.map(\.id), ["only-remote"])
        do {
            _ = try await store.saveTopic(Topic(title: "Forbidden"), action: .create)
            XCTFail("A viewer must never send a write")
        } catch ClientError.readOnly {}
        await store.reload()
        XCTAssertNil(store.account)
        XCTAssertTrue(store.needsSignIn)
        XCTAssertFalse(store.topics.contains { $0.id == "only-remote" })
        XCTAssertEqual(Stub.script.calls.count, 4)
    }

    func testLostAttachmentResponseReplaysOnlyTheBinding() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ready = Stub.Reply(status: 200, body: #"{"data":{"upload_id":"up","upload_url":"https://api.taskross.com/v2/file-uploads/up/content"}}"#)
        let put = Stub.Reply(status: 200, body: #"{"data":{"upload_id":"up","status":"ready"}}"#)
        let attached = Stub.Reply(status: 200, body: """
        {"data":{"items":[{"record":{"id":"f","version":1,"task_id":"t","created_at":"2026-11-30T10:00:00Z",
        "updated_at":"2026-11-30T10:00:00Z","kind":"upload","name":"scan.txt","url":"https://api.taskross.com/v2/files/f"}}]}}
        """)
        Stub.script.reset([ready, put, retry, retry, retry, attached])
        let bytes = Data("scan".utf8)
        do {
            _ = try await client(defaults).upload(scope: "u/w", workspace: "w", topic: "t", name: "scan.txt", mime: "text/plain", bytes: bytes)
            XCTFail("The binding response was lost")
        } catch ClientError.server(503, _, _) {}
        let result = try await client(defaults).upload(scope: "u/w", workspace: "w", topic: "t", name: "scan.txt", mime: "text/plain", bytes: bytes)
        XCTAssertEqual(result.id, "f")
        let calls = Stub.script.calls
        XCTAssertEqual(calls.map(\.request.httpMethod), ["POST", "PUT", "POST", "POST", "POST", "POST"])
        XCTAssertNotNil(calls[0].request.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertEqual(calls[1].request.value(forHTTPHeaderField: "Content-Type"), "text/plain")
        XCTAssertEqual(calls[1].body, bytes)
        XCTAssertEqual(Set(calls.suffix(4).map(\.body)).count, 1)
    }
}
