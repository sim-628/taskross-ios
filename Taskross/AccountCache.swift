import CryptoKit
import Foundation

struct CachedTaskList: Codable {
    var topics: [Topic]
    var snippets: [String: String]
}

actor AccountCache {
    private struct Index: Codable {
        var lists: [String: CachedTaskList] = [:]
        var groups: [TopicGroup]?
        var agents: [AgentProfile]?
    }

    private struct Detail: Codable {
        var active: TopicDetail?
        var includingDeleted: TopicDetail?
    }

    private let directory: URL
    private var indexes: [String: Index] = [:]

    init(directory: URL) { self.directory = directory }

    var lastAccount: Account? { read(Account.self, at: lastAccountURL) }

    func remember(_ account: Account) { write(account, at: lastAccountURL) }

    func remove(_ user: String) {
        indexes[user] = nil
        try? FileManager.default.removeItem(at: userDirectory(user))
        if lastAccount?.id == user { try? FileManager.default.removeItem(at: lastAccountURL) }
    }

    func list(for user: String, filter: LibraryFilter) -> CachedTaskList? {
        index(for: user).lists[filter.cacheKey]
    }

    func saveList(_ list: CachedTaskList, for user: String, filter: LibraryFilter) {
        var value = index(for: user)
        value.lists[filter.cacheKey] = list
        save(value, for: user)
    }

    func groups(for user: String) -> [TopicGroup]? { index(for: user).groups }

    func saveGroups(_ groups: [TopicGroup], for user: String) {
        var value = index(for: user)
        value.groups = groups
        save(value, for: user)
    }

    func agents(for user: String) -> [AgentProfile]? { index(for: user).agents }

    func saveAgents(_ agents: [AgentProfile], for user: String) {
        var value = index(for: user)
        value.agents = agents
        save(value, for: user)
    }

    func detail(_ id: String, user: String, includingDeleted: Bool) -> TopicDetail? {
        let value = read(Detail.self, at: taskURL(id, user: user))
        return includingDeleted ? value?.includingDeleted : value?.active
    }

    func saveDetail(_ detail: TopicDetail, user: String, includingDeleted: Bool) {
        let url = taskURL(detail.task.id, user: user)
        var value = read(Detail.self, at: url) ?? Detail()
        let previous = includingDeleted ? value.includingDeleted : value.active
        if let previous, previous.task.version > detail.task.version || previous.task.lastActivityAt > detail.task.lastActivityAt { return }
        if includingDeleted { value.includingDeleted = detail }
        else { value.active = detail }
        write(value, at: url)
    }

    func forgetTask(_ id: String, user: String) {
        try? FileManager.default.removeItem(at: taskURL(id, user: user))
        var value = index(for: user)
        for key in Array(value.lists.keys) {
            value.lists[key]?.topics.removeAll { $0.id == id }
            value.lists[key]?.snippets[id] = nil
        }
        save(value, for: user)
    }

    func updateTask(_ task: Topic, user: String) {
        var value = index(for: user)
        let visibleKeys = LibraryFilter.cacheKeys(for: task)
        for key in Array(value.lists.keys) {
            guard var list = value.lists[key] else { continue }
            list.topics.removeAll { $0.id == task.id }
            if visibleKeys.contains(key) { list.topics.insert(task, at: 0) }
            list.snippets[task.id] = nil
            value.lists[key] = list
        }
        save(value, for: user)
        let url = taskURL(task.id, user: user)
        guard var detail = read(Detail.self, at: url) else { return }
        if task.deletedAt != nil { detail.active = nil }
        else { detail.active?.task = task }
        detail.includingDeleted?.task = task
        write(detail, at: url)
    }

    func updateEntry(_ entry: Entry, user: String) {
        let url = taskURL(entry.taskId, user: user)
        guard var value = read(Detail.self, at: url) else { return }
        func update(_ detail: inout TopicDetail?, includingDeleted: Bool) {
            guard var page = detail?[entry.type] else { return }
            page.items.removeAll { $0.id == entry.id }
            if entry.deletedAt == nil || includingDeleted {
                page.items.append(entry)
                page.items.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            }
            detail?[entry.type] = page
            if let activity = detail?.task.lastActivityAt, entry.updatedAt > activity { detail?.task.lastActivityAt = entry.updatedAt }
        }
        update(&value.active, includingDeleted: false)
        update(&value.includingDeleted, includingDeleted: true)
        write(value, at: url)
    }

    private func index(for user: String) -> Index {
        if let value = indexes[user] { return value }
        let value = read(Index.self, at: userDirectory(user).appending(path: "library.json")) ?? Index()
        indexes[user] = value
        return value
    }

    private func save(_ index: Index, for user: String) {
        indexes[user] = index
        write(index, at: userDirectory(user).appending(path: "library.json"))
    }

    private var lastAccountURL: URL { directory.appending(path: "last-account.json") }

    private func userDirectory(_ user: String) -> URL { directory.appending(path: Self.digest(user), directoryHint: .isDirectory) }

    private func taskURL(_ id: String, user: String) -> URL { userDirectory(user).appending(path: Self.digest(id) + ".json") }

    private static func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func read<Value: Decodable>(_ type: Value.Type, at url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Wire.decoder.decode(type, from: data)
    }

    private func write<Value: Encodable>(_ value: Value, at url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Wire.encoder.encode(value).write(to: url, options: [.atomic, .completeFileProtection])
        } catch { return }
    }
}

extension LibraryFilter {
    var cacheKey: String {
        switch self {
        case .all: "all"
        case .ungrouped: "ungrouped"
        case .group(let id): "group/" + id
        case .deleted: "deleted"
        }
    }

    static func cacheKeys(for task: Topic) -> [String] {
        if task.deletedAt != nil { return [Self.deleted.cacheKey] }
        return [Self.all.cacheKey, (task.groupId.map(Self.group) ?? .ungrouped).cacheKey]
    }
}
