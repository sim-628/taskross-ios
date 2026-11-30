import Foundation

struct LocalLibrary: Codable {
    struct Item: Codable {
        var type: EntryType
        var record: Entry
    }

    var topics: [Topic]
    var groups: [TopicGroup]
    var entries: [Item]

    static let artwork = ["example.wave": "PrintWave", "example.moon": "MoonArchive", "example.fuji": "PrintFuji"]

    static func example(now: Date = .now) -> Self {
        func before(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let group = TopicGroup(id: "example.studio", name: "工作室")
        let archive = TopicGroup(id: "example.archive", name: "视觉档案")
        let subjects: [(String, String, String, String?, Int)] = [
            ("example.screening", "周末短片放映计划", "把工作室变成一晚的小影院。片单、场地和映后讨论都记在这里。", group.id, 3),
            ("example.wave", "北斋版画中的海浪", "为版画小展选一件开场作品，从浪尖和远处的富士山开始。", archive.id, 26),
            ("example.studio", "工作室搬迁清单", "先安置书架和工作桌，再给收藏的纸样找一个靠窗的位置。", group.id, 75),
            ("example.moon", "月面影像选片", "从阿波罗 11 号的公开档案中选取一组月面肖像。", archive.id, 150),
            ("example.fuji", "赤富士的配色", "记录木版画里的赭红、群青和初秋的光。", archive.id, 1440),
            ("example.paper", "纸本档案整理", "按材质重新整理手上的样纸，留下纸纹、克重和试印结果。", nil, 1680)
        ]
        let topics = subjects.map { id, title, summary, group, minutes in
            let date = before(Double(minutes))
            return Topic(id: id, createdAt: date, updatedAt: date, title: title,
                         summary: summary, groupId: group, lastActivityAt: date)
        }
        var entries: [Item] = []
        func add(_ type: EntryType, _ topic: String, _ suffix: String, title: String? = nil, body: String? = nil,
                 status: String? = nil, name: String? = nil, url: String? = nil, location: String? = nil) {
            let date = topics.first { $0.id == topic }!.createdAt
            entries.append(Item(type: type, record: Entry(id: "\(topic).\(suffix)", taskId: topic,
                createdAt: date, updatedAt: date, title: title, body: body, status: status,
                name: name, kind: url == nil ? nil : "link", url: url, location: location)))
        }
        add(.context, "example.screening", "context", title: "这一场看什么", body: "先放三部短片，留半小时聊聊各自最喜欢的镜头。座位围成半圈，投影前留一条走道。")
        add(.todos, "example.screening", "projector", title: "试一下投影和音响", status: "open")
        add(.todos, "example.screening", "seats", title: "确认座位数量", status: "done")
        add(.events, "example.screening", "show", title: "周末放映", status: "planned", location: "工作室")
        add(.context, "example.wave", "context", title: "神奈川冲浪里", body: "浪峰占据了画面的大半，远处的富士山只留下一个小小的三角形。展签可以从这两个形状的呼应写起。")
        add(.files, "example.wave", "source", name: "大都会艺术博物馆 · 馆藏资料", url: "https://www.metmuseum.org/art/collection/search/45434")
        add(.todos, "example.wave", "label", title: "完成第一版展签", status: "open")
        add(.todos, "example.studio", "shelves", title: "量书架的宽度", status: "open")
        add(.todos, "example.studio", "samples", title: "给纸样盒贴标签", status: "open")
        add(.context, "example.moon", "context", body: "保留宇航服面罩里的倒影，以及靴子周围几乎看不见边界的灰色月尘。")
        add(.files, "example.moon", "source", name: "NASA · 阿波罗 11 号原始影像", url: "https://commons.wikimedia.org/wiki/File:Aldrin_Apollo_11_original.jpg")
        add(.context, "example.fuji", "context", title: "凯风快晴", body: "先取山体的赭红，再用山脚的深绿压住底色。天空保留纸张本身的温度。")
        add(.files, "example.fuji", "source", name: "葛饰北斋 · 凯风快晴", url: "https://commons.wikimedia.org/wiki/File:Red_Fuji_southern_wind_clear_morning.jpg")
        add(.todos, "example.paper", "layout", title: "整理第一册纸样", status: "open")
        return Self(topics: topics, groups: [group, archive], entries: entries)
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
            let notes = entries.filter { $0.type == .context && $0.record.taskId == topic.id && $0.record.deletedAt == nil }
                .compactMap(\.record.body)
            let fields = [topic.title, topic.summary ?? ""] + notes
            guard terms.allSatisfy({ word in fields.contains { $0.localizedCaseInsensitiveContains(word) } }) else { return nil }
            let snippet = notes.first { text in terms.contains { text.localizedCaseInsensitiveContains($0) } }
            return SearchHit(record: topic, match: .init(snippet: snippet ?? topic.summary ?? notes.first ?? ""))
        }
        return SearchPage(items: hits, nextCursor: nil)
    }

    func detail(_ id: String, deleted: Bool) throws -> TopicDetail {
        guard let topic = topics.first(where: { $0.id == id && ($0.deletedAt == nil || deleted) }) else { throw ClientError.missing }
        var detail = TopicDetail(task: topic, group: groups.first { $0.id == topic.groupId })
        for type in EntryType.allCases {
            let records = entries.filter { $0.type == type && $0.record.taskId == id && (deleted || $0.record.deletedAt == nil) }
            detail[type] = RecordPage(items: records.map(\.record), nextCursor: nil)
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

    mutating func saveEntry(type: EntryType, record: Entry, expected: Int?) throws -> Entry {
        guard let parent = topics.firstIndex(where: { $0.id == record.taskId && $0.deletedAt == nil }) else { throw ClientError.missing }
        var saved = record
        saved.updatedAt = .now
        if let index = entries.firstIndex(where: { $0.type == type && $0.record.id == record.id }) {
            guard entries[index].record.version == expected else { throw ClientError.changed }
            saved.version += 1
            entries[index].record = saved
        } else {
            guard expected == nil else { throw ClientError.missing }
            entries.append(Item(type: type, record: saved))
        }
        topics[parent].lastActivityAt = saved.updatedAt
        return saved
    }
}
