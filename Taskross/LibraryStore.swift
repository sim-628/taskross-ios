import Foundation
import CoreGraphics
import Observation

@MainActor @Observable
final class LibraryStore {
    let api: TaskrossAPI
    private let directory: URL
    private let defaults: UserDefaults
    private let cache: AccountCache
    @ObservationIgnored private let thumbnails = NSCache<NSString, AttachmentArtwork>()
    private var local: LocalLibrary
    private var localReadError = false
    private var loadToken = UUID()
    private var displayedFilter: LibraryFilter?
    private var accountGeneration = UUID()
    private(set) var account: Account?
    private(set) var groups: [TopicGroup] = []
    private(set) var agents: [String: AgentProfile] = [:]
    private(set) var topics: [Topic] = []
    private(set) var snippets: [String: String] = [:]
    private(set) var pins: [String] = []
    private(set) var cursor: String?
    private(set) var loading = false
    private(set) var revision = 0
    private(set) var awaitingSession = false
    private(set) var sessionNotice: String?
    private(set) var usingDemo: Bool
    var notice: String?
    var filter: LibraryFilter = .all
    var query = ""

    var needsSignIn: Bool { account == nil && !usingDemo }
    var isLocal: Bool { account == nil }
    var scope: String { account.map { "account:\($0.id)" } ?? "local" }

    init(api: TaskrossAPI? = nil, directory: URL? = nil, defaults: UserDefaults = .standard) {
        self.api = api ?? TaskrossAPI(defaults: defaults)
        self.defaults = defaults
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "Taskross", directoryHint: .isDirectory)
        let cacheRoot = directory ?? URL.cachesDirectory.appending(path: "Taskross", directoryHint: .isDirectory)
        cache = AccountCache(directory: cacheRoot.appending(path: "PersonalTasks-v1", directoryHint: .isDirectory))
        let url = self.directory.appending(path: "LocalLibrary.json")
        usingDemo = defaults.object(forKey: "taskross.usingDemo") as? Bool ?? defaults.bool(forKey: "taskross.usingGuestSpace")
        awaitingSession = defaults.object(forKey: "taskross.restoresAccount") as? Bool ?? defaults.bool(forKey: "taskross.lastSpaceWasRemote")
        do {
            let data = try Data(contentsOf: url)
            local = try LocalLibrary.load(data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            local = .example()
        } catch {
            local = LocalLibrary(topics: [], groups: [], entries: [])
            localReadError = true
        }
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            if !localReadError, !FileManager.default.fileExists(atPath: url.path) { try persist(local) }
        } catch { notice = "本机示例暂时无法存储，请稍后重试。" }
        resetLibrary()
        thumbnails.countLimit = 120
        thumbnails.totalCostLimit = 24 * 1024 * 1024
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
        if usingDemo && defaults.object(forKey: "taskross.usingDemo") != nil && !awaitingSession { return }
        let generation = accountGeneration
        sessionNotice = nil
        if awaitingSession, account == nil, let saved = await cache.lastAccount {
            guard !Task.isCancelled, generation == accountGeneration else { return }
            enterAccount(saved)
        }
        do {
            let user = try await api.currentAccount()
            guard !Task.isCancelled, generation == accountGeneration else { return }
            if let user {
                enterAccount(user)
                await cache.remember(user)
            } else if account != nil || awaitingSession { clearAccount() }
        } catch {
            guard generation == accountGeneration, !Task.isCancelled else { return }
            if awaitingSession { sessionNotice = "暂时无法连接 Taskross。" }
        }
    }

    func signIn(googleIDToken: String, nonce: String) async throws {
        let generation = UUID()
        accountGeneration = generation
        let user = try await api.signIn(googleIDToken: googleIDToken, nonce: nonce)
        guard generation == accountGeneration else { throw CancellationError() }
        enterAccount(user)
        await cache.remember(user)
    }

    private func enterAccount(_ user: Account) {
        let previous = account?.id
        account = user
        awaitingSession = false
        sessionNotice = nil
        defaults.set(true, forKey: "taskross.restoresAccount")
        setDemo(false)
        if defaults.object(forKey: "pins.\(scope)") == nil {
            let prefix = "pins.\(user.id)/"
            let oldKeys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }.sorted()
            var seen = Set<String>()
            let imported = oldKeys.flatMap { defaults.stringArray(forKey: $0) ?? [] }.filter { seen.insert($0).inserted }
            defaults.set(imported, forKey: "pins.\(scope)")
        }
        if previous != user.id { resetLibrary() }
    }

    func continueLocally() {
        guard account == nil else { return }
        accountGeneration = UUID()
        awaitingSession = false
        sessionNotice = nil
        defaults.set(false, forKey: "taskross.restoresAccount")
        setDemo(true)
        resetLibrary()
    }

    func showLogin() {
        setDemo(false)
    }

    private func setDemo(_ value: Bool) {
        usingDemo = value
        defaults.set(value, forKey: "taskross.usingDemo")
    }

    func signOut() async throws {
        let generation = accountGeneration
        try await api.signOut()
        guard generation == accountGeneration else { return }
        clearAccount()
    }

    private func clearAccount() {
        let signedOutUser = account?.id
        accountGeneration = UUID()
        setDemo(false)
        account = nil
        awaitingSession = false
        sessionNotice = nil
        defaults.set(false, forKey: "taskross.restoresAccount")
        resetLibrary()
        if let signedOutUser { Task { await cache.remove(signedOutUser) } }
    }

    private func resetLibrary() {
        loadToken = UUID()
        thumbnails.removeAllObjects()
        query = ""
        filter = .all
        cursor = nil
        displayedFilter = nil
        loading = false
        revision += 1
        pins = defaults.stringArray(forKey: "pins.\(scope)") ?? []
        groups = []
        agents = [:]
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
        guard topic.deletedAt == nil, topic.coverUrl != nil || art(topic.id) == nil else { return nil }
        let current = scope
        let key = "\(current)/\(topic.id)/\(topic.lastActivityAt.timeIntervalSinceReferenceDate)/\(topic.coverUrl ?? "")" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached.image }
        do {
            var image: CGImage?
            if let url = topic.coverUrl?.webURL, let bytes = try? await PublicWeb.imageData(for: url) {
                image = await AttachmentArtwork.thumbnail(bytes: bytes)
            }
            try Task.checkCancellation()
            guard scope == current else { return nil }
            if image == nil {
                let candidates: [Entry]
                if let files { candidates = files }
                else { candidates = try await detail(topic.id, categories: [.files]).files?.items ?? [] }
                try Task.checkCancellation()
                guard scope == current else { return nil }
                if let entry = candidates.first(where: { entry in
                    entry.deletedAt == nil && entry.file?.uploadId != nil && entry.file?.mimeType?.hasPrefix("image/") == true
                }) {
                    if isLocal { image = await AttachmentArtwork.thumbnail(file: try await preview(entry)) }
                    else { image = await AttachmentArtwork.thumbnail(bytes: try await api.download(entry)) }
                }
            }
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
        guard let user = account?.id else { groups = localGroups(); return }
        let current = scope
        if groups.isEmpty, let saved = await cache.groups(for: user), groups.isEmpty, scope == current, !Task.isCancelled {
            groups = saved
        }
        guard scope == current, !Task.isCancelled else { return }
        var next: String?
        var result: [TopicGroup] = []
        var seen: Set<String> = []
        repeat {
            let page = try await api.search(TopicGroup.self, target: "groups", query: "", cursor: next)
            guard scope == current, !Task.isCancelled else { return }
            result += page.items.map(\.record)
            next = page.nextCursor
            if let next, !seen.insert(next).inserted { throw ClientError.invalidResponse }
        } while next != nil
        guard scope == current, !Task.isCancelled else { return }
        groups = result
        await cache.saveGroups(result, for: user)
    }

    func loadAgents() async {
        guard let user = account?.id else { return }
        func apply(_ profileList: [AgentProfile]) {
            agents = Dictionary(profileList.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest })
        }
        if agents.isEmpty, let saved = await cache.agents(for: user), account?.id == user, !Task.isCancelled {
            apply(saved)
        }
        guard account?.id == user, !Task.isCancelled,
              let fresh = try? await api.agents(), account?.id == user, !Task.isCancelled else { return }
        apply(fresh)
        await cache.saveAgents(fresh, for: user)
    }

    func lookup(_ text: String, filter: LibraryFilter, cursor: String? = nil) async throws -> SearchPage<Topic> {
        guard !isLocal else { return local.search(text, filter: filter) }
        let current = scope
        var next = cursor
        var seen: Set<String> = []
        repeat {
            var page = try await api.search(Topic.self, target: "tasks", query: text, filters: filter.fields, cursor: next)
            try Task.checkCancellation()
            guard scope == current else { throw ClientError.wrongScope }
            if filter != .deleted { return page }
            page.items.removeAll { $0.record.deletedAt == nil }
            if !page.items.isEmpty || page.nextCursor == nil { return page }
            next = page.nextCursor
            if let next, !seen.insert(next).inserted { throw ClientError.invalidResponse }
        } while next != nil
        return SearchPage(items: [], nextCursor: nil)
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
        let user = account?.id
        loading = true
        if displayedFilter != criteria.2 {
            topics = []
            snippets = [:]
            cursor = nil
            displayedFilter = criteria.2
        }
        defer { if loadToken == token { loading = false } }
        if !more, let user, criteria.1.isEmpty {
            let saved = await cache.list(for: user, filter: criteria.2)
            guard token == loadToken, criteria == (scope, query, filter), !Task.isCancelled else { return }
            if let saved {
                topics = saved.topics
                snippets = saved.snippets
                cursor = nil
                notice = nil
            }
        }
        do {
            var result = try await lookup(criteria.1, filter: criteria.2, cursor: more ? cursor : nil)
            if !isLocal, !more, criteria.1.isEmpty, criteria.2 != .deleted, token == loadToken {
                let visible = Set(result.items.map(\.record.id))
                let missingPins = pins.filter { !visible.contains($0) }
                for start in stride(from: 0, to: missingPins.count, by: 20) {
                    guard token == loadToken, scope == criteria.0, !Task.isCancelled else { return }
                    let ids = Array(missingPins[start..<min(start + 20, missingPins.count)])
                    let records = try await api.fetchHeaders(ids: ids)
                    for topic in records {
                        if case .group(let id) = criteria.2, topic.groupId != id { continue }
                        if criteria.2 == .ungrouped, topic.groupId != nil { continue }
                        result.items.append(SearchHit(record: topic))
                    }
                }
            }
            guard token == loadToken, criteria == (scope, query, filter), !Task.isCancelled else { return }
            apply(result, append: more)
            notice = isLocal && localReadError ? "本机资料暂时无法读取。" : nil
            if let user, criteria.1.isEmpty {
                await cache.saveList(CachedTaskList(topics: topics, snippets: snippets), for: user, filter: criteria.2)
            }
        } catch {
            if token == loadToken, criteria == (scope, query, filter), !Task.isCancelled {
                if case ClientError.server(let status, _, _) = error, [401, 403, 404].contains(status) {
                    topics = []; snippets = [:]; cursor = nil; groups = []
                }
                notice = message(error)
            }
        }
    }

    func detail(_ id: String, deleted: Bool = false, categories: [EntryType] = EntryType.allCases,
                after: [EntryType: String] = [:]) async throws -> TopicDetail {
        guard !isLocal else {
            #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            if environment["TASKROSS_UI_TEST_LIBRARY"] != nil {
                if environment["TASKROSS_UI_TEST_SLOW_DETAIL"] == "1", categories == EntryType.allCases {
                    try await Task.sleep(for: .seconds(5))
                }
                if let pageSize = Int(environment["TASKROSS_UI_TEST_DETAIL_PAGE_SIZE"] ?? ""), pageSize > 0 {
                    var detail = try local.detail(id, deleted: deleted, categories: categories)
                    for category in categories {
                        guard let items = detail[category]?.items else { continue }
                        let offset = max(0, after[category].flatMap(Int.init) ?? 0)
                        let page = Array(items.dropFirst(offset).prefix(pageSize))
                        let end = offset + page.count
                        detail[category] = RecordPage(items: page, nextCursor: end < items.count ? String(end) : nil)
                    }
                    return detail
                }
            }
            #endif
            return try local.detail(id, deleted: deleted, categories: categories)
        }
        let current = scope
        let cursors = Dictionary(uniqueKeysWithValues: after.map { ($0.key.rawValue, JSONValue.string($0.value)) })
        let detail = try await api.fetch(id: id, categories: categories, cursors: cursors, deleted: deleted)
        guard scope == current else { throw ClientError.wrongScope }
        return detail
    }

    func cachedDetail(_ id: String, deleted: Bool) async -> TopicDetail? {
        guard let user = account?.id else { return nil }
        let saved = await cache.detail(id, user: user, includingDeleted: deleted)
        return account?.id == user ? saved : nil
    }

    func rememberDetail(_ detail: TopicDetail, deleted: Bool) async {
        guard let user = account?.id else { return }
        await cache.saveDetail(detail, user: user, includingDeleted: deleted)
    }

    func forgetDetail(_ id: String) async {
        guard let user = account?.id else { return }
        await cache.forgetTask(id, user: user)
    }

    private func changed(_ originalScope: String) throws {
        guard scope == originalScope else { throw ClientError.wrongScope }
        revision += 1
        if isLocal { groups = localGroups() }
    }

    enum TopicAction { case create, edit(Fields), move, delete, restore }

    func saveTopic(_ value: Topic, action: TopicAction) async throws -> Topic {
        let current = scope
        let record: Topic
        if let user = account?.id {
            var route = "tasks"
            var method = "POST"
            var item: Fields = ["task_id": .string(value.id), "expected_version": .number(value.version)]
            switch action {
            case .create:
                item = ["task_title": .string(value.title), "task_description": .string(value.description)]
                if let cover = value.coverUrl { item["task_cover_url"] = .string(cover) }
                if let group = value.groupId { item["group_id"] = .string(group) }
            case .edit(let patch):
                guard !patch.isEmpty else { return value }
                method = "PATCH"
                item["action"] = "update"
                item["patch"] = .object(patch)
            case .move:
                route = "tasks/move"
                item["group_id"] = value.groupId.map(JSONValue.string) ?? .null
            case .delete: route = "tasks/delete"
            case .restore:
                method = "PATCH"
                item["action"] = "restore"
            }
            record = try await api.write(Topic.self, scope: current, route: route, method: method, item: item)
            guard current == scope else { throw ClientError.wrongScope }
            await cache.updateTask(record, user: user)
        } else {
            var copy = value
            switch action {
            case .create: break
            case .delete: copy.deletedAt = .now
            case .restore: copy.deletedAt = nil
            case .edit(let patch): if patch.isEmpty { return value }
            case .move: break
            }
            let isNew: Bool = if case .create = action { true } else { false }
            record = try commit { try $0.saveTopic(copy, expected: isNew ? nil : value.version) }
        }
        try changed(current)
        return record
    }

    func saveGroup(name: String, existing: TopicGroup? = nil) async throws {
        let current = scope
        if let user = account?.id {
            var item: Fields = ["name": .string(name)]
            if let existing { item = ["group_id": .string(existing.id), "expected_version": .number(existing.version), "patch": .object(item)] }
            let group = try await api.write(TopicGroup.self, scope: current, route: "groups",
                                            method: existing == nil ? "POST" : "PATCH", item: item)
            guard current == scope else { throw ClientError.wrongScope }
            groups.removeAll { $0.id == group.id }
            groups.append(group)
            await cache.saveGroups(groups, for: user)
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
        let current = scope
        if let user = account?.id {
            var item: Fields = ["task_id": .string(parent), "action": .string(action)]
            if let existing { item["id"] = .string(existing.id); item["expected_version"] = .number(existing.version) }
            if action == "create" { item["data"] = .object(fields) }
            if action == "update" { item["patch"] = .object(fields) }
            let record = try await api.write(Entry.self, scope: current, route: "tasks/\(type.rawValue)", item: item)
            guard current == scope else { throw ClientError.wrongScope }
            await cache.updateEntry(record, user: user)
        } else {
            var values = try Wire.fields(existing ?? Entry(taskId: parent, content: type.emptyContent))
            values.merge(fields) { _, value in value }
            var entry = try Wire.decoder.decode(Entry.self, from: Wire.encoder.encode(values))
            if action == "delete" { entry.deletedAt = .now }
            if action == "restore" { entry.deletedAt = nil }
            _ = try commit { try $0.saveEntry(entry, expected: existing?.version) }
        }
        try changed(current)
    }

    func attach(bytes: Data, name: String, mime: String, to topic: String) async throws {
        guard (1...10_485_760).contains(bytes.count) else { throw ClientError.invalidFile }
        let current = scope
        if let user = account?.id {
            let record = try await api.upload(scope: current, topic: topic, name: name, mime: mime, bytes: bytes)
            guard current == scope else { throw ClientError.wrongScope }
            await cache.updateEntry(record, user: user)
        } else {
            let id = UUID().uuidString
            let file = FileRecord(fileName: name, fileFormat: TaskrossAPI.fileFormat(name: name, mime: mime),
                                  uploadId: id, mimeType: mime, sizeBytes: bytes.count)
            let entry = Entry(id: id, taskId: topic, content: .file(file))
            let url = directory.appending(path: "Attachments/\(entry.id)/\(Self.safeName(name))")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            do { _ = try commit { try $0.saveEntry(entry, expected: nil) } }
            catch { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()); throw error }
        }
        try changed(current)
    }

    private static func safeName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: "_")
        return ["", ".", ".."].contains(cleaned) ? "文件" : cleaned
    }

    func preview(_ entry: Entry) async throws -> URL {
        let name = Self.safeName(entry.headline)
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
