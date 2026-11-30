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

    static func dateString(_ date: Date, zone: TimeZone = .current, timed: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = timed ? "yyyy-MM-dd'T'HH:mm:ssXXXXX" : "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func day(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: text)
    }
}

struct Account: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let email: String
}

struct Workspace: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var role: String
    var writable: Bool { ["owner", "admin", "editor"].contains(role) }
}

struct AgentConnection: Decodable, Identifiable {
    let id: String
    let userId: String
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
    var summary: String?
    var groupId: String?
    var lastActivityAt = Date()
}

struct TopicGroup: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var version = 1
    var name: String
    var description: String?
    var taskCount = 0
}

enum EntryType: String, Codable, CaseIterable, Identifiable {
    case context, todos, files, events
    var id: Self { self }
    var label: String {
        switch self {
        case .context: "背景"
        case .todos: "待办"
        case .files: "文件"
        case .events: "事件"
        }
    }
    var icon: String {
        switch self {
        case .context: "text.alignleft"
        case .todos: "checkmark.circle"
        case .files: "paperclip"
        case .events: "calendar"
        }
    }
}

struct Due: Codable, Equatable {
    var kind: String
    var date: String?
    var at: String?
    var timeZone: String?
}

struct EventTime: Codable, Equatable {
    var kind: String
    var startsAt: String?
    var endsAt: String?
    var startDate: String?
    var endDate: String?
    var timeZone: String?
}

struct Entry: Identifiable, Codable, Equatable {
    struct Source: Codable, Equatable {
        let system: String
        let externalId: String
        let url: String?

        var webURL: URL? {
            guard let url, let link = URL(string: url),
                  ["http", "https"].contains(link.scheme?.lowercased() ?? ""),
                  link.host?.isEmpty == false, link.user == nil, link.password == nil else { return nil }
            return link
        }
    }
    var id = UUID().uuidString
    var version = 1
    var taskId: String
    var createdAt = Date()
    var updatedAt = Date()
    var deletedAt: Date?
    var title: String?
    var body: String?
    var description: String?
    var status: String?
    var due: Due?
    var name: String?
    var kind: String?
    var url: String?
    var mimeType: String?
    var sizeBytes: Int?
    var time: EventTime?
    var location: String?
    var source: Source?

    var headline: String { title ?? name ?? body ?? "" }
}

struct RecordPage: Codable {
    var items: [Entry]
    var nextCursor: String?
}

struct TopicDetail: Decodable {
    var task: Topic
    var group: TopicGroup?
    var context: RecordPage?
    var todos: RecordPage?
    var files: RecordPage?
    var events: RecordPage?

    subscript(category: EntryType) -> RecordPage? {
        get {
            switch category {
            case .context: context
            case .todos: todos
            case .files: files
            case .events: events
            }
        }
        set {
            switch category {
            case .context: context = newValue
            case .todos: todos = newValue
            case .files: files = newValue
            case .events: events = newValue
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
        case .deleted: ["deleted": "only"]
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
    case invalidResponse, unavailable, changed, readOnly, missing, invalidLink, invalidFile, wrongScope
    case server(Int, String, Bool?)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "暂时无法读取结果，请稍后重试。"
        case .unavailable: return "暂时无法连接，点按重试。"
        case .changed: return "内容已有更新，请核对后再保存。"
        case .readOnly: return "你在这个空间只有查看权限。"
        case .missing: return "这条记录已无法查看。"
        case .invalidLink: return "请输入有效的 HTTPS 链接。"
        case .invalidFile: return "请选择 10 MB 以内的非空文件。"
        case .wrongScope: return "空间已切换，请重新打开记录。"
        case .server(let status, let code, let applied):
            if applied == true { return "操作已提交，请刷新核对结果。" }
            switch code.lowercased() {
            case "version_conflict": return "内容已有更新，请核对后再保存。"
            case "email_not_verified": return "请先验证邮箱，再登录。"
            case "invalid_email_or_password", "invalid_credentials": return "邮箱或密码有误。"
            case "name_conflict", "topic_key_conflict": return "已存在同名记录。"
            case "invalid_argument", "validation_error": return "请检查输入内容。"
            case "upload_expired": return "上传已过期，请重新选取文件。"
            case "email_not_configured": return "邮件服务暂时不可用。"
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
}
