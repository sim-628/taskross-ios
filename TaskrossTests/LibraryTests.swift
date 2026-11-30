import XCTest
@testable import Taskross

@MainActor
final class LibraryTests: XCTestCase {
    func testChatListUsesDistinctSessionSourcesFromVisibleRecords() {
        let task = Topic(title: "Archive")
        let session = Entry.Source(system: "agent_session", externalId: "thread-1", url: "https://example.org/conversations/1")
        let note = Entry(taskId: task.id, title: "Print study", source: session)
        let file = Entry(taskId: task.id, name: "Scan", source: session)
        let deleted = Entry(taskId: task.id, deletedAt: Date(), title: "Earlier session",
                            source: .init(system: "agent_session", externalId: "thread-2", url: nil))
        let email = Entry(taskId: task.id, title: "Mail", source: .init(system: "mail", externalId: "inbox-1", url: nil))
        let detail = TopicDetail(task: task, context: RecordPage(items: [note, deleted, email]), files: RecordPage(items: [file]))

        let chats = detail.chatSources(deleted: false)
        XCTAssertEqual(chats.map(\.title), ["Print study"])
        XCTAssertEqual(chats.first?.url?.absoluteString, session.url)
        XCTAssertEqual(detail.chatSources(deleted: true).map(\.id), ["thread-2"])
    }

    func testLocalRecordsPersistWithTheirOwnVersionsAndRestoreSeparately() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let topic = try await store.saveTopic(Topic(title: "影像资料"), action: .create)
        try await store.saveEntry(type: .context, parent: topic.id, action: "create", fields: ["body": "月面底片"])
        try await store.saveEntry(type: .todos, parent: topic.id, action: "create", fields: ["title": "扫描", "status": "open"])
        try await store.saveEntry(type: .events, parent: topic.id, action: "create", fields: ["title": "看片会", "status": "planned"])
        try await store.saveEntry(type: .files, parent: topic.id, action: "create",
                                  fields: ["kind": "link", "name": "馆藏", "url": "https://example.org/archive"])
        let search = try await store.lookup("月面底片", filter: .all)
        XCTAssertEqual(search.items.map(\.record.id), [topic.id])
        let first = try await store.detail(topic.id)
        XCTAssertEqual(first.task.version, 1)
        for type in EntryType.allCases { XCTAssertEqual(first[type]?.items.count, 1) }
        let todo = try XCTUnwrap(first.todos?.items.first)
        try await store.saveEntry(type: .todos, parent: topic.id, existing: todo, action: "update", fields: ["status": "done"])
        do {
            try await store.saveEntry(type: .todos, parent: topic.id, existing: todo, action: "delete")
            XCTFail("An obsolete todo version was accepted")
        } catch ClientError.changed {}
        let updated = try await store.detail(topic.id)
        let completed = try XCTUnwrap(updated.todos?.items.first)
        XCTAssertEqual(completed.status, "done")
        try await store.saveEntry(type: .todos, parent: topic.id, existing: completed, action: "delete")
        let deleted = try await store.saveTopic(updated.task, action: .delete)
        let hidden = try await store.lookup("影像资料", filter: .all)
        XCTAssertTrue(hidden.items.isEmpty)
        _ = try await store.saveTopic(deleted, action: .restore)
        let reopened = LibraryStore(directory: directory)
        let active = try await reopened.detail(topic.id)
        XCTAssertTrue(active.todos?.items.isEmpty == true)
        let trash = try await reopened.detail(topic.id, deleted: true)
        let deletedTodo = try XCTUnwrap(trash.todos?.items.first)
        try await reopened.saveEntry(type: .todos, parent: topic.id, existing: deletedTodo, action: "restore")
        let restored = try await reopened.detail(topic.id)
        XCTAssertEqual(restored.todos?.items.first?.status, "done")
    }

    func testGroupsAndImportedFileSurviveRelaunch() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        try await store.saveGroup(name: "课题组")
        let group = try XCTUnwrap(store.groups.first { $0.name == "课题组" })
        var topic = try await store.saveTopic(Topic(title: "档案"), action: .create)
        topic.groupId = group.id
        _ = try await store.saveTopic(topic, action: .move)
        try await store.attach(bytes: Data("file contents".utf8), name: "archive.txt", mime: "text/plain", to: topic.id)
        let reopened = LibraryStore(directory: directory)
        let search = try await reopened.lookup("", filter: .group(group.id))
        XCTAssertEqual(search.items.map(\.record.id), [topic.id])
        let detail = try await reopened.detail(topic.id)
        let entry = try XCTUnwrap(detail.files?.items.first)
        let url = try await reopened.preview(entry)
        XCTAssertEqual(try Data(contentsOf: url), Data("file contents".utf8))
        XCTAssertThrowsError(try TaskrossAPI.fileLink("https://user:pass@example.org"))
    }

    func testArtworkUsesOnlyImagesAttachedToTheTopic() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let topic = try await store.saveTopic(Topic(title: "Photo study"), action: .create)
        try await store.saveEntry(type: .files, parent: topic.id, action: "create", fields: [
            "kind": "link", "name": "External photo", "url": "https://example.org/image.png"])
        let first = try await store.detail(topic.id)
        let external = await store.thumbnail(for: first.task, files: first.files?.items)
        XCTAssertNil(external)
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPQ9UgBAAF/ANofBA2LAAAAAElFTkSuQmCC"))
        try await store.attach(bytes: bytes, name: "sample.png", mime: "image/png", to: topic.id)
        let latest = try await store.detail(topic.id)
        let cover = await store.thumbnail(for: latest.task, files: latest.files?.items)
        XCTAssertEqual(cover?.width, 1)
    }
}
