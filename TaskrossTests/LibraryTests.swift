import UIKit
import XCTest
@testable import Taskross

@MainActor
final class LibraryTests: XCTestCase {
    func testLegacyDemoMigratesIndependentRecordsAndKeepsTheirIDs() throws {
        let json = """
        {"topics":[{"id":"archive","title":"Print study","summary":"Editions","version":3,"created_at":"2026-11-30T10:00:00Z",
        "updated_at":"2026-11-30T10:00:00Z","last_activity_at":"2026-11-30T10:00:00Z"}],"groups":[],"entries":[
        {"type":"context","record":{"id":"note","task_id":"archive","version":2,"body":"Late edition",
        "created_at":"2026-11-30T10:00:00Z","updated_at":"2026-11-30T10:00:00Z"}},
        {"type":"todos","record":{"id":"scan","task_id":"archive","version":2,"title":"Scan","status":"done",
        "created_at":"2026-11-30T10:00:00Z","updated_at":"2026-11-30T10:00:00Z","deleted_at":"2026-11-30T10:00:00Z",
        "due":{"kind":"datetime","at":"2026-12-01T00:00:00Z","time_zone":"UTC"}}}]}
        """
        let library = try LocalLibrary.load(Data(json.utf8))
        let encoded = try Wire.encoder.encode(library)
        let reopened = try LocalLibrary.load(encoded)
        let detail = try reopened.detail("archive", deleted: true, categories: EntryType.allCases)
        XCTAssertEqual(detail.task.description, "Editions")
        XCTAssertEqual(detail.task.version, 3)
        XCTAssertEqual(detail.threads?.items.first?.id, "note")
        XCTAssertEqual(detail.threads?.items.first?.thread?.threadDescription, "Late edition")
        let item = try XCTUnwrap(detail.events?.items.first)
        XCTAssertEqual(item.id, "scan")
        XCTAssertNotNil(item.deletedAt)
        guard case .event(let event) = item.content else { return XCTFail("Expected a migrated Event") }
        XCTAssertEqual(event.eventTimeType, .point)
        XCTAssertTrue(event.eventCompleted)
        XCTAssertFalse(event.isCalendarEvent)
        XCTAssertEqual(event.eventStartTime, "2026-12-01T00:00:00Z")
    }

    func testLocalRecordsPersistWithTheirOwnVersionsAndRestoreSeparately() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let topic = try await store.saveTopic(Topic(title: "影像资料"), action: .create)
        try await store.saveEntry(type: .threads, parent: topic.id, action: "create", fields: ["thread_title": "简报", "thread_description": "月面底片"])
        try await store.saveEntry(type: .events, parent: topic.id, action: "create", fields: ["event_title": "扫描"])
        try await store.saveEntry(type: .files, parent: topic.id, action: "create", fields: ["file_name": "馆藏", "file_url": "https://example.org/archive"])
        try await store.saveEntry(type: .references, parent: topic.id, action: "create", fields: ["reference_source": "event_time_zone"])
        let search = try await store.lookup("月面底片", filter: .all)
        XCTAssertEqual(search.items.map(\.record.id), [topic.id])
        let first = try await store.detail(topic.id)
        XCTAssertEqual(first.task.version, 1)
        for type in EntryType.allCases { XCTAssertEqual(first[type]?.items.count, 1) }
        let todo = try XCTUnwrap(first.events?.items.first)
        try await store.saveEntry(type: .events, parent: topic.id, existing: todo, action: "update", fields: ["event_completed": .bool(true)])
        do {
            try await store.saveEntry(type: .events, parent: topic.id, existing: todo, action: "delete")
            XCTFail("An obsolete todo version was accepted")
        } catch ClientError.changed {}
        let updated = try await store.detail(topic.id)
        let completed = try XCTUnwrap(updated.events?.items.first)
        XCTAssertEqual(completed.version, 2)
        try await store.saveEntry(type: .events, parent: topic.id, existing: completed, action: "delete")
        let deleted = try await store.saveTopic(updated.task, action: .delete)
        let hidden = try await store.lookup("影像资料", filter: .all)
        XCTAssertTrue(hidden.items.isEmpty)
        _ = try await store.saveTopic(deleted, action: .restore)
        let reopened = LibraryStore(directory: directory)
        let active = try await reopened.detail(topic.id)
        XCTAssertTrue(active.events?.items.isEmpty == true)
        let trash = try await reopened.detail(topic.id, deleted: true)
        let deletedTodo = try XCTUnwrap(trash.events?.items.first)
        try await reopened.saveEntry(type: .events, parent: topic.id, existing: deletedTodo, action: "restore")
        let restored = try await reopened.detail(topic.id)
        let item = try XCTUnwrap(restored.events?.items.first)
        guard case .event(let event) = item.content else { return XCTFail("Expected a restored Event") }
        XCTAssertTrue(event.eventCompleted)
        XCTAssertEqual(item.version, 4)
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
            "file_name": "External photo", "file_url": "https://example.org/image.png"])
        let first = try await store.detail(topic.id)
        let external = await store.thumbnail(for: first.task, files: first.files?.items)
        XCTAssertNil(external)
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPQ9UgBAAF/ANofBA2LAAAAAElFTkSuQmCC"))
        try await store.attach(bytes: bytes, name: "sample.png", mime: "image/png", to: topic.id)
        let latest = try await store.detail(topic.id)
        let cover = await store.thumbnail(for: latest.task, files: latest.files?.items)
        XCTAssertEqual(cover?.width, 1)
    }

    func testCommonAgentApplicationsHaveBundledMarksAndUnknownAppsUseInitials() {
        for name in ["ChatGPT", "Claude Code", "Grok", "OpenAI Codex", "Cursor", "Gemini CLI", "OpenCode",
                     "Cline", "GitHub Copilot", "Visual Studio Code", "Windsurf"] {
            let image = AgentAppArtwork(appName: name).image.flatMap { UIImage(named: $0) }
            XCTAssertNotNil(image, name)
        }
        let unknown = AgentAppArtwork(appName: "Personal Writer")
        XCTAssertNil(unknown.image)
        XCTAssertEqual(unknown.initial, "P")
    }
}
