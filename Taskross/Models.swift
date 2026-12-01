import Foundation

typealias Fields = [String: JSONValue]

enum JSONValue: Codable, Sendable, Equatable, ExpressibleByStringLiteral {
    case string(String), number(Int), bool(Bool), object(Fields), array([JSONValue]), null

    init(stringLiteral value: String) { self = .string(value) }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let text = try? value.decode(String.self) { self = .string(text) }
        else if let number = try? value.decode(Int.self) { self = .number(number) }
        else if let flag = try? value.decode(Bool.self) { self = .bool(flag) }
        else if let array = try? value.decode([JSONValue].self) { self = .array(array) }
        else { self = .object(try value.decode(Fields.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .string(let text): try value.encode(text)
        case .number(let number): try value.encode(number)
        case .bool(let flag): try value.encode(flag)
        case .object(let fields): try value.encode(fields)
        case .array(let array): try value.encode(array)
        case .null: try value.encodeNil()
        }
    }
}

enum Wire {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(date.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true)))
        }
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            guard let date = parseInstant(value) else { throw ClientError.invalidResponse }
            return date
        }
        return decoder
    }

    static func parseInstant(_ text: String) -> Date? {
        (try? Date(text, strategy: Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(timeZoneSeparator: .colon)))
    }

    static func fields<T: Encodable>(_ object: T) throws -> Fields {
        try JSONDecoder().decode(Fields.self, from: encoder.encode(object))
    }

    static func timestamp(_ date: Date, zone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return formatter.string(from: date)
    }
}

struct Account: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let email: String
    var image: String?
}

struct AgentProfile: Codable, Identifiable {
    let agentId: String
    let appName: String
    let agentName: String
    let avatarUrl: String?

    var id: String { agentId }
}

struct AgentConnection: Decodable, Identifiable {
    let id: String
    let displayName: String
    let status: String
    let lastUsedAt: Date?
}

struct Topic: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var version = 1
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var title: String
    var description = ""
    var coverUrl: String?
    var groupId: String?
    var lastActivityAt = Date()

    enum CodingKeys: String, CodingKey {
        case id = "taskId", title = "taskTitle", description = "taskDescription", coverUrl = "taskCoverUrl"
        case version, createdAt, updatedAt, deletedAt, groupId, lastActivityAt
    }
}

struct TopicGroup: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var version = 1
    var name: String
    var description: String?
    var taskCount = 0

    enum CodingKeys: String, CodingKey {
        case id = "groupId", version, name, description, taskCount
    }
}

enum EntryType: String, Codable, CaseIterable, Identifiable {
    case threads, files, events, references
    var id: Self { self }
    var label: String {
        switch self {
        case .threads: "Chats"
        case .files: "Files"
        case .events: "Actions"
        case .references: "References"
        }
    }
    var emptyContent: Entry.Content {
        switch self {
        case .threads: .thread(.init())
        case .files: .file(.init())
        case .events: .event(.init())
        case .references: .reference(.init())
        }
    }
}

struct ThreadRecord: Codable, Equatable {
    var threadTitle = ""
    var threadDescription = ""
    var appName = ""
    var agentName: String?
    var agentAvatar: String?
    var threadLink = ""
    var threadTags: [String] = []
    var threadUpdateTime: Date?
    var agentId: String?
}

struct FileRecord: Codable, Equatable {
    var fileName = ""
    var fileFormat = ""
    var fileUrl: String?
    var uploadId: String?
    var mimeType: String?
    var sizeBytes: Int?

    var webpage: URL? {
        guard uploadId == nil, let url = fileUrl?.webURL else { return nil }
        let format = fileFormat.lowercased()
        let suffix = url.pathExtension.lowercased()
        return ["", "html", "htm"].contains(format) && ["", "html", "htm"].contains(suffix) ? url : nil
    }
}

struct EventRecord: Codable, Equatable {
    enum TimeType: String, CaseIterable, Identifiable, Codable {
        case no, point, range
        var id: Self { self }
        var label: String {
            switch self {
            case .no: "无时间"
            case .point: "时间点"
            case .range: "时间段"
            }
        }
    }
    enum Priority: String, CaseIterable, Identifiable, Codable {
        case no, p0, p1, p2
        var id: Self { self }
    }
    var eventTitle = ""
    var eventDescription: String?
    var eventTimeType: TimeType = .no
    var eventStartTime: String?
    var eventEndTime: String?
    var eventTimeZone: String?
    var eventCompleted = false
    var eventPriority: Priority = .no
    var eventTags: [String] = []
    var eventChecklists: [String] = []
}

struct ReferenceRecord: Codable, Equatable {
    var referenceSource = ""
}

struct Entry: Identifiable, Codable, Equatable {
    enum Content: Equatable {
        case thread(ThreadRecord), file(FileRecord), event(EventRecord), reference(ReferenceRecord)
    }
    var id = UUID().uuidString
    var version = 1
    var taskId: String
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var content: Content

    var type: EntryType {
        switch content {
        case .thread: .threads
        case .file: .files
        case .event: .events
        case .reference: .references
        }
    }

    var headline: String {
        switch content {
        case .thread(let value): value.threadTitle
        case .file(let value): value.fileName.optionalText ?? value.fileUrl?.webURL?.host() ?? "文件"
        case .event(let value): value.eventTitle
        case .reference(let value): value.referenceSource.webURL?.host() ?? value.referenceSource
        }
    }

    var file: FileRecord? {
        if case .file(let value) = content { return value }
        return nil
    }

    var thread: ThreadRecord? {
        if case .thread(let value) = content { return value }
        return nil
    }

    var displayDate: Date? {
        if let thread { return thread.threadUpdateTime }
        return createdAt
    }

    func matches(_ query: String) -> Bool {
        let fields: [String]
        switch content {
        case .thread(let value):
            fields = [value.threadTitle, value.threadDescription, value.appName, value.agentName ?? "", value.threadLink] + value.threadTags
        case .file(let value):
            fields = [value.fileName, value.fileFormat, value.fileUrl ?? ""]
        case .event(let value):
            fields = [value.eventTitle, value.eventDescription ?? "", value.eventStartTime ?? ""] + value.eventTags + value.eventChecklists
        case .reference(let value):
            fields = [value.referenceSource]
        }
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            fields.contains { $0.localizedStandardContains(String(term)) }
        }
    }
}

extension Entry {
    private enum Key: String, CodingKey {
        case threadId, fileId, eventId, referenceId, version, taskId, createdAt, updatedAt, deletedAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        version = try values.decode(Int.self, forKey: .version)
        taskId = try values.decode(String.self, forKey: .taskId)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        deletedAt = try values.decodeIfPresent(Date.self, forKey: .deletedAt)
        if let threadId = try values.decodeIfPresent(String.self, forKey: .threadId) {
            id = threadId
            content = .thread(try ThreadRecord(from: decoder))
        } else if let fileId = try values.decodeIfPresent(String.self, forKey: .fileId) {
            id = fileId
            content = .file(try FileRecord(from: decoder))
        } else if let eventId = try values.decodeIfPresent(String.self, forKey: .eventId) {
            id = eventId
            content = .event(try EventRecord(from: decoder))
        } else {
            id = try values.decode(String.self, forKey: .referenceId)
            content = .reference(try ReferenceRecord(from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(taskId, forKey: .taskId)
        try values.encode(version, forKey: .version)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(updatedAt, forKey: .updatedAt)
        try values.encodeIfPresent(deletedAt, forKey: .deletedAt)
        switch content {
        case .thread(let value):
            try values.encode(id, forKey: .threadId)
            try value.encode(to: encoder)
        case .file(let value):
            try values.encode(id, forKey: .fileId)
            try value.encode(to: encoder)
        case .event(let value):
            try values.encode(id, forKey: .eventId)
            try value.encode(to: encoder)
        case .reference(let value):
            try values.encode(id, forKey: .referenceId)
            try value.encode(to: encoder)
        }
    }
}

struct RecordPage: Codable {
    var items: [Entry]
    var nextCursor: String?
}

struct TopicDetail: Codable {
    var task: Topic
    var threads: RecordPage?
    var files: RecordPage?
    var events: RecordPage?
    var references: RecordPage?

    subscript(category: EntryType) -> RecordPage? {
        get {
            switch category {
            case .threads: threads
            case .files: files
            case .events: events
            case .references: references
            }
        }
        set {
            switch category {
            case .threads: threads = newValue
            case .files: files = newValue
            case .events: events = newValue
            case .references: references = newValue
            }
        }
    }
}

enum LibraryFilter: Equatable, Hashable {
    case all, ungrouped, group(String), deleted

    var fields: Fields {
        switch self {
        case .all: [:]
        case .ungrouped: ["group_id": .null]
        case .group(let id): ["group_id": .string(id)]
        case .deleted: ["include_deleted": .bool(true)]
        }
    }
}

struct SearchHit<Record: Decodable>: Decodable {
    struct Match: Decodable { let snippet: String }
    var record: Record
    var match: Match?
}

struct SearchPage<Record: Decodable>: Decodable {
    var items: [SearchHit<Record>]
    var nextCursor: String?
}

enum ClientError: LocalizedError {
    case invalidResponse, unavailable, changed, missing, invalidLink, invalidFile, wrongScope
    case server(Int, String, Bool?)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "暂时无法读取结果，请稍后重试。"
        case .unavailable: return "暂时无法连接，点按重试。"
        case .changed: return "内容已有更新，请核对后再保存。"
        case .missing: return "这条记录已无法查看。"
        case .invalidLink: return "请输入有效的 HTTPS 链接。"
        case .invalidFile: return "请选择 10 MB 以内的非空文件。"
        case .wrongScope: return "登录状态已改变，请重新打开记录。"
        case .server(let status, let code, let applied):
            if applied == true { return "操作已提交，请刷新核对结果。" }
            switch code.lowercased() {
            case "version_conflict": return "内容已有更新，请核对后再保存。"
            case "name_conflict", "topic_key_conflict": return "已存在同名记录。"
            case "invalid_argument", "validation_error": return "请检查输入内容。"
            case "upload_expired": return "上传已过期，请重新选取文件。"
            default:
                switch status {
                case 401: return "请重新登录。"
                case 403: return "当前账号没有此操作权限。"
                case 404: return "这条记录已无法查看。"
                case 409: return "记录已有变化，请刷新后再试。"
                case 413: return "内容过大，请缩短后再试。"
                case 429: return "请求较频繁，请稍后重试。"
                case 500...599: return "服务暂时不可用，稍后可重试。"
                default: return "未能完成，请检查后重试。"
                }
            }
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var optionalText: String? { trimmed.isEmpty ? nil : trimmed }
    var webURL: URL? {
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host()?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }
}
