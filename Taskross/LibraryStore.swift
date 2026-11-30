import Foundation
import CoreGraphics
import Observation

@MainActor @Observable
final class LibraryStore {
    let api: TaskrossAPI
    private let directory: URL
    private let defaults: UserDefaults
    @ObservationIgnored private let thumbnails = NSCache<NSString, AttachmentArtwork>()
    private var local: LocalLibrary
    private var localReadError = false
    private var loadToken = UUID()
    private var accountGeneration = UUID()
    private(set) var account: Account?
    private(set) var workspaces: [Workspace] = []
    private(set) var workspace: Workspace?
    private(set) var groups: [TopicGroup] = []
    private(set) var topics: [Topic] = []
    private(set) var snippets: [String: String] = [:]
    private(set) var pins: [String] = []
    private(set) var cursor: String?
    private(set) var loading = false
    private(set) var revision = 0
    private(set) var awaitingSession = false
    private(set) var sessionNotice: String?
    private(set) var usingGuestSpace: Bool
    var notice: String?
    var filter: LibraryFilter = .all
    var query = ""

    var needsSignIn: Bool { account == nil && !usingGuestSpace }
    var isLocal: Bool { workspace == nil }
    var writable: Bool { workspace?.writable ?? true }
    var scope: String { workspace.map { "\(account?.id ?? "")/\($0.id)" } ?? "local" }
    var workspaceName: String { workspace?.name ?? "本机示例空间" }

    init(api: TaskrossAPI? = nil, directory: URL? = nil, defaults: UserDefaults = .standard) {
        self.api = api ?? TaskrossAPI(defaults: defaults)
        self.defaults = defaults
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "Taskross", directoryHint: .isDirectory)
        let url = self.directory.appending(path: "LocalLibrary.json")
        let guestKey = "taskross.usingGuestSpace"
        let existingGuest = defaults.object(forKey: guestKey) as? Bool ?? FileManager.default.fileExists(atPath: url.path)
        usingGuestSpace = existingGuest
        defaults.set(existingGuest, forKey: guestKey)
        do {
            let data = try Data(contentsOf: url)
            local = try Wire.decoder.decode(LocalLibrary.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            local = .example()
        } catch {
            local = LocalLibrary(topics: [], groups: [], entries: [])
            localReadError = true
        }
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            if !localReadError, !FileManager.default.fileExists(atPath: url.path) { try persist(local) }
        } catch { notice = "本机空间暂时无法存储，请稍后重试。" }
        activate(nil)
        thumbnails.countLimit = 120
        thumbnails.totalCostLimit = 24 * 1024 * 1024
        awaitingSession = defaults.bool(forKey: "taskross.lastSpaceWasRemote")
        self.api.sessionExpired = { [weak self] in
            guard let self, self.account != nil || self.awaitingSession else { return }
            self.clearAccount()
        }
    }

    private func persist(_ data: LocalLibrary) throws {
        guard !localReadError else { throw CocoaError(.fileReadCorruptFile) }
        try Wire.encoder.encode(data).write(to: directory.appending(path: "LocalLibrary.json"),
                                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func commit<T>(_ change: (inout LocalLibrary) throws -> T) throws -> T {
        var copy = local
        let result = try change(&copy)
        try persist(copy)
        local = copy
        return result
    }

    func resume() async {
        let generation = accountGeneration
        sessionNotice = nil
        do {
            let user = try await api.currentAccount()
            guard !Task.isCancelled, generation == accountGeneration else { return }
            if let user {
                let spaces = try await api.workspaces()
                guard !Task.isCancelled, generation == accountGeneration else { return }
                account = user
                workspaces = spaces
                let previous = defaults.string(forKey: "space.\(user.id)")
                let selected = previous == "local" ? nil : (spaces.first { $0.id == previous } ?? spaces.first)
                activate(selected)
            } else if account != nil || awaitingSession {
                clearAccount()
            }
            awaitingSession = false
        } catch {
            guard generation == accountGeneration, !Task.isCancelled else { return }
            if awaitingSession { sessionNotice = "暂时无法连接工作空间。" }
            if account != nil, !Task.isCancelled { notice = "暂时无法连接工作空间。" }
        }
    }

    func signIn(email: String, password: String) async throws {
        let generation = UUID()
        accountGeneration = generation
        let user = try await api.signIn(email: email, password: password)
        try await enterAccount(user, generation: generation)
    }

    func signIn(googleIDToken: String, nonce: String) async throws {
        let generation = UUID()
        accountGeneration = generation
        let user = try await api.signIn(googleIDToken: googleIDToken, nonce: nonce)
        try await enterAccount(user, generation: generation)
    }

    private func enterAccount(_ user: Account, generation: UUID) async throws {
        let spaces = try await api.workspaces()
        guard generation == accountGeneration else { throw CancellationError() }
        account = user
        workspaces = spaces
        awaitingSession = false
        activate(spaces.first { $0.id == defaults.string(forKey: "space.\(user.id)") } ?? spaces.first)
    }

    func continueLocally() {
        select(nil)
        setGuestSpace(true)
    }

    func showLogin() {
        setGuestSpace(false)
    }

    private func setGuestSpace(_ value: Bool) {
        usingGuestSpace = value
        defaults.set(value, forKey: "taskross.usingGuestSpace")
    }

    func refreshSpaces() async throws {
        let generation = accountGeneration
        let list = try await api.workspaces()
        guard generation == accountGeneration else { return }
        workspaces = list
        if let workspace { activate(list.first { $0.id == workspace.id } ?? list.first) }
    }

    func createWorkspace(_ name: String) async throws {
        guard let user = account else { throw ClientError.server(401, "unauthenticated", false) }
        let created = try await api.createWorkspace(name: name, user: user.id)
        guard user.id == account?.id else { throw ClientError.wrongScope }
        if !workspaces.contains(where: { $0.id == created.id }) { workspaces.append(created) }
        select(created)
    }

    func signOut() async throws {
        try await api.signOut()
        clearAccount()
    }

    private func clearAccount() {
        accountGeneration = UUID()
        setGuestSpace(false)
        account = nil
        workspaces = []
        awaitingSession = false
        defaults.set(false, forKey: "taskross.lastSpaceWasRemote")
        activate(nil)
    }

    func select(_ selected: Workspace?) {
        accountGeneration = UUID()
        awaitingSession = false
        sessionNotice = nil
        if let account { defaults.set(selected?.id ?? "local", forKey: "space.\(account.id)") }
        defaults.set(selected != nil, forKey: "taskross.lastSpaceWasRemote")
        activate(selected)
    }

    private func activate(_ selected: Workspace?) {
        loadToken = UUID()
        workspace = selected
        thumbnails.removeAllObjects()
        if selected != nil { defaults.set(true, forKey: "taskross.lastSpaceWasRemote") }
        query = ""
        filter = .all
        cursor = nil
        loading = false
        revision += 1
        pins = defaults.stringArray(forKey: "pins.\(scope)") ?? (isLocal ? ["example.screening"] : [])
        groups = []
        topics = []
        snippets = [:]
        notice = isLocal && localReadError ? "本机资料暂时无法读取。" : nil
        if isLocal {
            groups = localGroups()
            apply(local.search("", filter: .all), append: false)
        }
    }

    func pin(_ id: String) {
        if pins.contains(id) { pins.removeAll { $0 == id } } else { pins.insert(id, at: 0) }
        defaults.set(pins, forKey: "pins.\(scope)")
    }

    func art(_ id: String) -> String? { isLocal ? LocalLibrary.artwork[id] : nil }

    func thumbnail(for topic: Topic, files: [Entry]? = nil) async -> CGImage? {
        guard topic.deletedAt == nil, art(topic.id) == nil else { return nil }
        let current = scope
        let key = "\(current)/\(topic.id)/\(topic.lastActivityAt.timeIntervalSinceReferenceDate)" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached.image }
        do {
            let candidates: [Entry]
            if let files { candidates = files }
            else if isLocal { candidates = local.entries.filter { $0.type == .files && $0.record.taskId == topic.id }.map(\.record) }
            else { candidates = try await detail(topic.id, category: .files).files?.items ?? [] }
            try Task.checkCancellation()
            guard scope == current else { return nil }
            let file = candidates.first { $0.deletedAt == nil && $0.kind == "upload" && $0.mimeType?.hasPrefix("image/") == true }
            let image: CGImage?
            if let file {
                if isLocal { image = await AttachmentArtwork.thumbnail(file: try await preview(file)) }
                else { image = await AttachmentArtwork.thumbnail(bytes: try await api.download(file)) }
            } else { image = nil }
            try Task.checkCancellation()
            guard scope == current else { return nil }
            thumbnails.setObject(AttachmentArtwork(image), forKey: key, cost: (image?.bytesPerRow ?? 0) * (image?.height ?? 0))
            return image
        } catch { return nil }
    }

    private func localGroups() -> [TopicGroup] {
        local.groups.map { group in
            var group = group
            group.taskCount = local.topics.filter { $0.deletedAt == nil && $0.groupId == group.id }.count
            return group
        }
    }

    func loadGroups() async throws {
        guard let space = workspace else { groups = localGroups(); return }
        let current = scope
        var next: String?
        var result: [TopicGroup] = []
        repeat {
            let page = try await api.search(TopicGroup.self, workspace: space.id, target: "groups", query: "", cursor: next)
            result += page.items.map(\.record)
            next = page.nextCursor
        } while next != nil
        guard scope == current, !Task.isCancelled else { return }
        groups = result
    }

    func lookup(_ text: String, filter: LibraryFilter) async throws -> SearchPage<Topic> {
        guard let workspace else { return local.search(text, filter: filter) }
        return try await api.search(Topic.self, workspace: workspace.id, target: "tasks", query: text, filters: filter.fields)
    }

    private func apply(_ page: SearchPage<Topic>, append: Bool) {
        if !append { topics = []; snippets = [:] }
        for hit in page.items {
            if let index = topics.firstIndex(where: { $0.id == hit.record.id }) { topics[index] = hit.record }
            else { topics.append(hit.record) }
            snippets[hit.record.id] = hit.match?.snippet
        }
        cursor = page.nextCursor
    }

    func reload(more: Bool = false) async {
        guard !more || (!loading && cursor != nil) else { return }
        let token = UUID()
        loadToken = token
        let criteria = (scope, query, filter)
        loading = true
        defer { if loadToken == token { loading = false } }
        do {
            var result: SearchPage<Topic>
            if let workspace {
                result = try await api.search(Topic.self, workspace: workspace.id, target: "tasks",
                    query: query, filters: filter.fields, cursor: more ? cursor : nil)
                if !more, criteria.1.isEmpty, criteria.2 != .deleted, token == loadToken {
                    let visible = Set(result.items.map(\.record.id))
                    let missingPins = pins.filter { !visible.contains($0) }
                    for start in stride(from: 0, to: missingPins.count, by: 20) {
                        let ids = Array(missingPins[start..<min(start + 20, missingPins.count)])
                        let records = try await api.fetchHeaders(workspace: workspace.id, ids: ids)
                        for topic in records {
                            if case .group(let id) = criteria.2, topic.groupId != id { continue }
                            if criteria.2 == .ungrouped, topic.groupId != nil { continue }
                            result.items.append(SearchHit(record: topic))
                        }
                    }
                }
            } else { result = local.search(query, filter: filter) }
            guard token == loadToken, criteria == (scope, query, filter), !Task.isCancelled else { return }
            apply(result, append: more)
            notice = isLocal && localReadError ? "本机资料暂时无法读取。" : nil
        } catch {
            if token == loadToken, criteria == (scope, query, filter), !Task.isCancelled {
                if case ClientError.server(let status, _, _) = error, [401, 403, 404].contains(status) {
                    topics = []; snippets = [:]; cursor = nil; groups = []
                }
                notice = message(error)
            }
        }
    }

    func detail(_ id: String, deleted: Bool = false, category: EntryType? = nil, after: String? = nil) async throws -> TopicDetail {
        guard let workspace else { return try local.detail(id, deleted: deleted) }
        let cursors: Fields = if let category, let after { [category.rawValue: .string(after)] } else { [:] }
        return try await api.fetch(workspace: workspace.id, id: id, categories: category.map { [$0] } ?? EntryType.allCases,
                                   cursors: cursors, deleted: deleted)
    }

    private func requireWrite() throws {
        guard writable else { throw ClientError.readOnly }
    }

    private func changed(_ originalScope: String) throws {
        guard scope == originalScope else { throw ClientError.wrongScope }
        revision += 1
        if isLocal { groups = localGroups() }
    }

    enum TopicAction { case create, edit, move, delete, restore }

    func saveTopic(_ value: Topic, action: TopicAction) async throws -> Topic {
        try requireWrite()
        let current = scope
        let record: Topic
        if let space = workspace {
            var route = "tasks"
            var method = "POST"
            var item: Fields = ["task_id": .string(value.id), "expected_version": .number(value.version)]
            switch action {
            case .create:
                item = ["title": .string(value.title)]
                if let summary = value.summary { item["summary"] = .string(summary) }
                if let group = value.groupId { item["group_id"] = .string(group) }
            case .edit:
                method = "PATCH"
                item["action"] = "update"
                item["patch"] = .object(["title": .string(value.title), "summary": value.summary.map(JSONValue.string) ?? .null])
            case .move:
                route = "tasks/move"
                item["group_id"] = value.groupId.map(JSONValue.string) ?? .null
            case .delete: route = "tasks/delete"
            case .restore:
                method = "PATCH"
                item["action"] = "restore"
            }
            record = try await api.write(Topic.self, scope: current, workspace: space.id, route: route, method: method, item: item)
        } else {
            var copy = value
            if action == .delete { copy.deletedAt = .now }
            if action == .restore { copy.deletedAt = nil }
            record = try commit { try $0.saveTopic(copy, expected: action == .create ? nil : value.version) }
        }
        try changed(current)
        return record
    }

    func saveGroup(name: String, existing: TopicGroup? = nil) async throws {
        try requireWrite()
        let current = scope
        if let workspace {
            var item: Fields = ["name": .string(name)]
            if let existing { item = ["group_id": .string(existing.id), "expected_version": .number(existing.version), "patch": .object(item)] }
            let group = try await api.write(TopicGroup.self, scope: current, workspace: workspace.id, route: "groups",
                                            method: existing == nil ? "POST" : "PATCH", item: item)
            guard current == scope else { throw ClientError.wrongScope }
            groups.removeAll { $0.id == group.id }
            groups.append(group)
        } else {
            try commit { data in
                if data.groups.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame && $0.id != existing?.id }) {
                    if existing == nil { return }
                    throw ClientError.server(409, "name_conflict", false)
                }
                if var existing {
                    guard let index = data.groups.firstIndex(where: { $0.id == existing.id }) else { throw ClientError.missing }
                    guard data.groups[index].version == existing.version else { throw ClientError.changed }
                    existing.name = name
                    existing.version += 1
                    data.groups[index] = existing
                } else { data.groups.append(TopicGroup(name: name)) }
            }
        }
        try changed(current)
    }

    func saveEntry(type: EntryType, parent: String, existing: Entry? = nil, action: String, fields: Fields = [:]) async throws {
        try requireWrite()
        let current = scope
        if let workspace {
            var item: Fields = ["task_id": .string(parent), "action": .string(action)]
            if let existing { item["id"] = .string(existing.id); item["expected_version"] = .number(existing.version) }
            if action == "create" { item["data"] = .object(fields) }
            if action == "update" { item["patch"] = .object(fields) }
            let _ = try await api.write(Entry.self, scope: current, workspace: workspace.id,
                                        route: "tasks/\(type.rawValue)", item: item)
        } else {
            var values = try Wire.fields(existing ?? Entry(taskId: parent))
            values.merge(fields) { _, value in value }
            var entry = try Wire.decoder.decode(Entry.self, from: Wire.encoder.encode(values))
            if action == "delete" { entry.deletedAt = .now }
            if action == "restore" { entry.deletedAt = nil }
            _ = try commit { try $0.saveEntry(type: type, record: entry, expected: existing?.version) }
        }
        try changed(current)
    }

    func attach(bytes: Data, name: String, mime: String, to topic: String) async throws {
        try requireWrite()
        guard (1...10_485_760).contains(bytes.count) else { throw ClientError.invalidFile }
        let current = scope
        if let workspace {
            _ = try await api.upload(scope: current, workspace: workspace.id, topic: topic, name: name, mime: mime, bytes: bytes)
        } else {
            var entry = Entry(taskId: topic, name: name, kind: "upload", mimeType: mime, sizeBytes: bytes.count)
            let url = directory.appending(path: "Attachments/\(entry.id)/\(Self.safeName(name))")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            entry.url = "local:\(entry.id)"
            do { _ = try commit { try $0.saveEntry(type: .files, record: entry, expected: nil) } }
            catch { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()); throw error }
        }
        try changed(current)
    }

    private static func safeName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: "_")
        return ["", ".", ".."].contains(cleaned) ? "文件" : cleaned
    }

    func preview(_ entry: Entry) async throws -> URL {
        let name = Self.safeName(entry.name ?? "文件")
        if isLocal {
            guard let dir = try FileManager.default.contentsOfDirectory(at: directory.appending(path: "Attachments/\(entry.id)"),
                                                                        includingPropertiesForKeys: nil).first else { throw ClientError.missing }
            return dir
        }
        let current = scope
        let bytes = try await api.download(entry)
        guard current == scope else { throw ClientError.wrongScope }
        let folder = URL.temporaryDirectory.appending(path: "TaskrossPreviews/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    func message(_ error: Error) -> String {
        if let error = error as? ClientError { return error.errorDescription ?? "请稍后重试。" }
        if error is CocoaError { return "本机资料暂时无法读写，请重试。" }
        return "暂时无法完成，请重试。"
    }
}
