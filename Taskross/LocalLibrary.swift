import Foundation

struct LocalLibrary: Codable {
    var topics: [Topic]
    var groups: [TopicGroup]
    var entries: [Entry]

    static let artwork = ["example.wave": "PrintWave", "example.moon": "MoonArchive", "example.fuji": "PrintFuji"]

    static func example(now: Date = .now) -> Self {
        func before(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let group = TopicGroup(id: "example.studio", name: "工作室")
        let archive = TopicGroup(id: "example.archive", name: "视觉档案")
        let subjects: [(String, String, String, String?, Int)] = [
            ("example.screening", "周末短片放映计划", "把工作室变成一晚的小影院。片单、场地和映后讨论都记在这里。", group.id, 3),
            ("example.wave", "北斋版画中的海浪", "为版画小展选一件开场作品，从浪尖和远处的富士山开始。围绕画面里的这两个形状写展签，说明远近、留白和色彩如何组织观众的视线。最后用试印尺寸检查文字和画面是否平衡。", archive.id, 26),
            ("example.studio", "工作室搬迁清单", "先安置书架和工作桌，再给收藏的纸样找一个靠窗的位置。", group.id, 75),
            ("example.moon", "月面影像选片", "从阿波罗 11 号的公开档案中选取一组月面肖像。", archive.id, 150),
            ("example.fuji", "赤富士的配色", "记录木版画里的赭红、群青和初秋的光。", archive.id, 1440),
            ("example.paper", "纸本档案整理", "按材质重新整理手上的样纸，留下纸纹、克重和试印结果。", nil, 1680)
        ]
        let topics = subjects.map { id, title, description, group, minutes in
            let date = before(Double(minutes))
            return Topic(id: id, createdAt: date, updatedAt: date, title: title,
                         description: description, groupId: group, lastActivityAt: date)
        }
        var entries: [Entry] = []
        func add(_ taskId: String, _ suffix: String, _ content: Entry.Content, at date: Date = now) {
            entries.append(Entry(id: "\(taskId).\(suffix)", taskId: taskId, createdAt: date, updatedAt: date, content: content))
        }
        let screening = "example.screening"
        let wave = "example.wave"
        add(screening, "context", .thread(.init(threadTitle: "这一场看什么", threadDescription: "先放三部短片，留半小时聊聊各自最喜欢的镜头。座位围成半圈，投影前留一条走道。")))
        add(screening, "projector", .event(.init(eventTitle: "试一下投影和音响")))
        add(screening, "seats", .event(.init(eventTitle: "确认座位数量", eventCompleted: true)))
        add(screening, "show", .event(.init(eventTitle: "周末放映", eventDescription: "工作室")))
        add(wave, "context", .thread(.init(threadTitle: "神奈川冲浪里", threadDescription: "浪峰占据了画面的大半，远处的富士山只留下一个小小的三角形。展签可以从这两个形状的呼应写起。", appName: "ChatGPT", threadUpdateTime: now, agentId: "example.chatgpt")))
        add(wave, "wording", .thread(.init(threadTitle: "展签措辞", threadDescription: "把第一句写短一些。", appName: "Claude", threadUpdateTime: before(1440), agentId: "example.claude")), at: before(1440))
        add(wave, "label", .event(.init(eventTitle: "完成第一版展签")))
        add(wave, "dimensions", .event(.init(eventTitle: "核对试印尺寸", eventTimeType: .point,
            eventStartTime: Wire.timestamp(now), eventTimeZone: TimeZone.current.identifier, eventCompleted: true)))
        add(wave, "gallery", .event(.init(eventTitle: "展厅走查", eventTimeType: .range,
            eventStartTime: Wire.timestamp(now.addingTimeInterval(3600)), eventEndTime: Wire.timestamp(now.addingTimeInterval(7200)),
            eventTimeZone: TimeZone.current.identifier)))
        add(wave, "met", .reference(.init(referenceSource: "https://www.metmuseum.org/art/collection/search/45434")), at: before(1440))
        add(wave, "museum", .reference(.init(referenceSource: "https://www.britishmuseum.org/collection/object/A_2008-3008-1-JA")))
        add(wave, "source", .file(.init(fileName: "The Met collection record", fileUrl: "https://www.metmuseum.org/art/collection/search/45434")), at: before(1440))
        add(wave, "print", .file(.init(fileName: "Print dimensions.txt", fileFormat: "txt", sizeBytes: 4000)))
        add(wave, "label-draft", .file(.init(fileName: "Wall label draft.docx", fileFormat: "docx")))
        add("example.studio", "shelves", .event(.init(eventTitle: "量书架的宽度")))
        add("example.studio", "samples", .event(.init(eventTitle: "给纸样盒贴标签")))
        add("example.moon", "context", .thread(.init(threadTitle: "阿波罗 11 号", threadDescription: "保留宇航服面罩里的倒影，以及靴子周围几乎看不见边界的灰色月尘。")))
        add("example.moon", "source", .file(.init(fileName: "NASA · 阿波罗 11 号原始影像", fileUrl: "https://commons.wikimedia.org/wiki/File:Aldrin_Apollo_11_original.jpg")))
        add("example.fuji", "context", .thread(.init(threadTitle: "凯风快晴", threadDescription: "先取山体的赭红，再用山脚的深绿压住底色。天空保留纸张本身的温度。")))
        add("example.fuji", "source", .file(.init(fileName: "葛饰北斋 · 凯风快晴", fileUrl: "https://commons.wikimedia.org/wiki/File:Red_Fuji_southern_wind_clear_morning.jpg")))
        add("example.paper", "layout", .event(.init(eventTitle: "整理第一册纸样")))
        return Self(topics: topics, groups: [group, archive], entries: entries)
    }

    static func load(_ bytes: Data) throws -> Self {
        if let library = try? Wire.decoder.decode(Self.self, from: bytes) { return library }
        return try Wire.decoder.decode(LegacyLibrary.self, from: bytes).migrated()
    }

    func search(_ query: String, filter: LibraryFilter) -> SearchPage<Topic> {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let hits = topics.filter { topic in
            guard (topic.deletedAt != nil) == (filter == .deleted) else { return false }
            switch filter {
            case .ungrouped where topic.groupId != nil: return false
            case .group(let id) where topic.groupId != id: return false
            default: return true
            }
        }.sorted { $0.lastActivityAt > $1.lastActivityAt }.compactMap { topic -> SearchHit<Topic>? in
            let notes = entries.filter { $0.taskId == topic.id && $0.deletedAt == nil }.compactMap(\.thread?.threadDescription)
            let fields = [topic.title, topic.description] + notes
            guard terms.allSatisfy({ word in fields.contains { $0.localizedStandardContains(word) } }) else { return nil }
            let snippet = notes.first { text in terms.contains { text.localizedStandardContains($0) } }
            return SearchHit(record: topic, match: .init(snippet: snippet ?? topic.description))
        }
        return SearchPage(items: hits, nextCursor: nil)
    }

    func detail(_ id: String, deleted: Bool, categories: [EntryType]) throws -> TopicDetail {
        guard let topic = topics.first(where: { $0.id == id && ($0.deletedAt == nil || deleted) }) else { throw ClientError.missing }
        var detail = TopicDetail(task: topic)
        for type in categories {
            let records = entries.filter { $0.type == type && $0.taskId == id && (deleted || $0.deletedAt == nil) }
            detail[type] = RecordPage(items: records, nextCursor: nil)
        }
        return detail
    }

    mutating func saveTopic(_ topic: Topic, expected: Int?) throws -> Topic {
        var saved = topic
        saved.updatedAt = .now
        saved.lastActivityAt = saved.updatedAt
        if let index = topics.firstIndex(where: { $0.id == topic.id }) {
            guard topics[index].version == expected else { throw ClientError.changed }
            saved.version = topics[index].version + 1
            topics[index] = saved
        } else {
            guard expected == nil else { throw ClientError.missing }
            topics.append(saved)
        }
        return saved
    }

    mutating func saveEntry(_ record: Entry, expected: Int?) throws -> Entry {
        guard let parent = topics.firstIndex(where: { $0.id == record.taskId && $0.deletedAt == nil }) else { throw ClientError.missing }
        var saved = record
        saved.updatedAt = .now
        if let index = entries.firstIndex(where: { $0.type == record.type && $0.id == record.id }) {
            guard entries[index].version == expected else { throw ClientError.changed }
            saved.version += 1
            entries[index] = saved
        } else {
            guard expected == nil else { throw ClientError.missing }
            entries.append(saved)
        }
        topics[parent].lastActivityAt = saved.updatedAt
        return saved
    }
}

private struct LegacyLibrary: Decodable {
    struct TaskRecord: Decodable {
        let id: String
        let version: Int
        let createdAt: Date
        let updatedAt: Date
        let deletedAt: Date?
        let title: String
        let summary: String?
        let groupId: String?
        let lastActivityAt: Date
    }

    struct GroupRecord: Decodable {
        let id: String
        let version: Int
        let name: String
        let description: String?
        let taskCount: Int
    }

    struct Item: Decodable {
        enum Kind: String, Decodable { case context, todos, files, events }
        struct Record: Decodable {
            struct Due: Decodable { let kind: String; let date: String?; let at: String?; let timeZone: String? }
            struct Time: Decodable {
                let startsAt: String?
                let endsAt: String?
                let startDate: String?
                let endDate: String?
                let timeZone: String?
            }
            struct Source: Decodable { let system: String; let url: String? }
            let id: String
            let version: Int
            let taskId: String
            let createdAt: Date
            let updatedAt: Date
            let deletedAt: Date?
            let title: String?
            let body: String?
            let description: String?
            let status: String?
            let due: Due?
            let name: String?
            let kind: String?
            let url: String?
            let mimeType: String?
            let sizeBytes: Int?
            let time: Time?
            let location: String?
            let source: Source?
        }
        let type: Kind
        let record: Record

        func migrated() -> Entry {
            let content: Entry.Content
            switch type {
            case .context:
                let link = record.source?.system == "agent_session" ? record.source?.url : nil
                content = .thread(ThreadRecord(threadTitle: record.title ?? "背景", threadDescription: record.body ?? "",
                                               threadLink: link ?? ""))
            case .files:
                let name = record.name ?? ""
                let format = TaskrossAPI.fileFormat(name: name, mime: record.mimeType ?? "")
                content = .file(FileRecord(fileName: name, fileFormat: format, fileUrl: record.url,
                    uploadId: record.kind == "upload" ? record.id : nil, mimeType: record.mimeType, sizeBytes: record.sizeBytes))
            case .todos, .events:
                let zone = (record.due?.timeZone ?? record.time?.timeZone).flatMap(TimeZone.init(identifier:)) ?? .current
                let start = record.due?.at ?? record.time?.startsAt ?? day(record.due?.date ?? record.time?.startDate, zone: zone)
                let end = record.time?.endsAt ?? day(record.time?.endDate, zone: zone)
                let status = record.status == "cancelled" ? "已取消" : nil
                let description = [record.description, record.location, status].compactMap { $0 }.joined(separator: "\n")
                content = .event(EventRecord(eventTitle: record.title ?? "事项", eventDescription: description.optionalText,
                    eventTimeType: start == nil ? .no : (end == nil ? .point : .range), eventStartTime: start, eventEndTime: end,
                    eventTimeZone: start == nil ? nil : zone.identifier, eventCompleted: ["done", "occurred", "cancelled"].contains(record.status ?? "")))
            }
            return Entry(id: record.id, version: record.version, taskId: record.taskId, createdAt: record.createdAt,
                         updatedAt: record.updatedAt, deletedAt: record.deletedAt, content: content)
        }

        private func day(_ date: String?, zone: TimeZone) -> String? {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = zone
            formatter.dateFormat = "yyyy-MM-dd"
            return date.flatMap(formatter.date(from:)).map { Wire.timestamp($0, zone: zone) }
        }
    }

    let topics: [TaskRecord]
    let groups: [GroupRecord]
    let entries: [Item]

    func migrated() -> LocalLibrary {
        LocalLibrary(topics: topics.map { Topic(id: $0.id, version: $0.version, createdAt: $0.createdAt, updatedAt: $0.updatedAt,
            deletedAt: $0.deletedAt, title: $0.title, description: $0.summary ?? "", groupId: $0.groupId, lastActivityAt: $0.lastActivityAt) },
            groups: groups.map { TopicGroup(id: $0.id, version: $0.version, name: $0.name, description: $0.description, taskCount: $0.taskCount) },
            entries: entries.map { $0.migrated() })
    }
}
