import SwiftUI

private struct EntryForm {
    var title = ""
    var description = ""
    var link = ""
    var format = ""
    var appName = ""
    var tags = ""
    var checklist = ""
    var timeType = EventRecord.TimeType.no
    var priority = EventRecord.Priority.no
    var completed = false
    var start = Date.now
    var end = Date.now.addingTimeInterval(3600)
    var zone = TimeZone.current
    let createdAt = Date.now

    init(entry: Entry?) {
        switch entry?.content {
        case .thread(let thread):
            title = thread.threadTitle
            description = thread.threadDescription
            link = thread.threadLink
            appName = thread.appName
            tags = thread.threadTags.joined(separator: "\n")
        case .file(let file):
            title = file.fileName
            format = file.fileFormat
            link = file.fileUrl ?? ""
        case .event(let event):
            title = event.eventTitle
            description = event.eventDescription ?? ""
            tags = event.eventTags.joined(separator: "\n")
            checklist = event.eventChecklists.joined(separator: "\n")
            timeType = event.eventTimeType
            priority = event.eventPriority
            completed = event.eventCompleted
            zone = event.eventTimeZone.flatMap(TimeZone.init(identifier:)) ?? .current
            start = event.eventStartTime.flatMap(Wire.parseInstant) ?? .now
            end = event.eventEndTime.flatMap(Wire.parseInstant) ?? start.addingTimeInterval(3600)
        case .reference(let reference):
            link = reference.referenceSource
        case nil: break
        }
    }

    func fields(for type: EntryType, existing: Entry?) -> Fields {
        let values = values(for: type, privateFile: existing?.file?.uploadId != nil)
        if let existing {
            let original = Self(entry: existing).values(for: type, privateFile: existing.file?.uploadId != nil)
            return values.filter { original[$0.key] != $0.value }
        }
        if type == .threads {
            return values.merging(["thread_update_time": .string(Wire.timestamp(createdAt))]) { value, _ in value }
        }
        return values
    }

    private func values(for type: EntryType, privateFile: Bool) -> Fields {
        let title = JSONValue.string(title.trimmed)
        let link = JSONValue.string(link.trimmed)
        let description = description.optionalText.map(JSONValue.string) ?? .null
        let tags = Self.lines(tags)
        switch type {
        case .threads:
            return ["thread_title": title, "thread_description": .string(self.description.trimmed), "thread_link": link,
                    "app_name": .string(appName.trimmed), "thread_tags": tags]
        case .files:
            var fields: Fields = ["file_name": title, "file_format": .string(format.trimmed.lowercased())]
            if !privateFile { fields["file_url"] = self.link.optionalText.map(JSONValue.string) ?? .null }
            return fields
        case .events:
            return ["event_title": title, "event_description": description, "event_time_type": .string(timeType.rawValue),
                    "event_start_time": timeType == .no ? .null : .string(Wire.timestamp(start, zone: zone)),
                    "event_end_time": timeType == .range ? .string(Wire.timestamp(end, zone: zone)) : .null,
                    "event_time_zone": timeType == .no ? .null : .string(zone.identifier),
                    "event_completed": .bool(completed), "event_priority": .string(priority.rawValue),
                    "event_tags": tags, "event_checklists": Self.lines(checklist)]
        case .references:
            return ["reference_source": link]
        }
    }

    private static func lines(_ text: String) -> JSONValue {
        .array(text.components(separatedBy: .newlines).compactMap { $0.optionalText.map(JSONValue.string) })
    }
}

struct EntryEditor: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let type: EntryType
    let topic: String
    @State private var base: Entry?
    @State private var form: EntryForm
    @State private var note: String?
    @State private var busy = false
    @State private var conflict: Entry?
    @State private var voice = VoiceInput()

    init(type: EntryType, topic: String, existing: Entry?) {
        self.type = type
        self.topic = topic
        _base = State(initialValue: existing)
        _form = State(initialValue: EntryForm(entry: existing))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if type != .references {
                        TextField(type == .files ? "名称（可选）" : "标题", text: $form.title)
                            .accessibilityIdentifier("record.title")
                    }
                    switch type {
                    case .threads:
                        threadDescription
                        TextField("App 名称（可选）", text: $form.appName)
                        linkField("会话链接（可选）")
                        tagsField
                    case .files:
                        if base?.file?.uploadId == nil { linkField("文件链接（可选）") }
                        TextField("文件扩展名（可选）", text: $form.format)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    case .events:
                        TextField("描述（可选）", text: $form.description, axis: .vertical).lineLimit(2...6)
                        Toggle("已完成", isOn: $form.completed)
                        Picker("优先级", selection: $form.priority) {
                            ForEach(EventRecord.Priority.allCases) { Text($0 == .no ? "无" : $0.rawValue.uppercased()).tag($0) }
                        }
                        tagsField
                        TextField("清单（每行一项）", text: $form.checklist, axis: .vertical).lineLimit(2...6)
                    case .references:
                        linkField("来源链接或字段名")
                    }
                }
                if type == .events { eventTime }
                if let conflict {
                    Section("当前版本") {
                        Text(conflict.headline)
                        Button("载入最新记录") {
                            base = conflict
                            form = EntryForm(entry: conflict)
                            self.conflict = nil
                            note = nil
                        }
                    }
                }
                if let note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
            }
            .navigationTitle((base == nil ? "添加" : "编辑") + type.editorName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(busy || conflict != nil || !valid).accessibilityIdentifier("record.save")
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onDisappear { voice.stop() }
        .onChange(of: phase) { _, phase in if phase == .background { voice.stop() } }
    }

    private func linkField(_ label: String) -> some View {
        TextField(label, text: $form.link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityIdentifier("record.link")
    }

    private var tagsField: some View {
        TextField("标签（每行一项）", text: $form.tags, axis: .vertical).lineLimit(1...5)
    }

    @ViewBuilder private var threadDescription: some View {
        HStack(alignment: .firstTextBaseline) {
            TextField("会话摘要", text: $form.description, axis: .vertical).lineLimit(4...10)
                .accessibilityIdentifier("record.body")
            Button {
                if voice.active { voice.stop() }
                else {
                    let prefix = form.description
                    Task { await voice.start { form.description = prefix + $0 } }
                }
            } label: { Image(systemName: voice.active ? "stop.fill" : "mic.fill") }
            .buttonStyle(.borderless).disabled(busy || voice.starting)
            .accessibilityLabel(voice.active ? "结束听写" : "听写")
        }
        if let note = voice.note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
    }

    private var eventTime: some View {
        Section("事件时间") {
            Picker("时间类型", selection: $form.timeType) {
                ForEach(EventRecord.TimeType.allCases) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented)
            if form.timeType != .no {
                DatePicker("开始", selection: $form.start)
                    .onChange(of: form.start) { _, start in
                        if form.end <= start { form.end = start.addingTimeInterval(3600) }
                    }
                if form.timeType == .range { DatePicker("结束", selection: $form.end, in: form.start...) }
                Text(form.zone.identifier).font(.maco(.footnote)).foregroundStyle(.secondary)
            }
        }.environment(\.timeZone, form.zone)
    }

    private var valid: Bool {
        let patch = form.fields(for: type, existing: base)
        func text(_ key: String, max: Int, allowsEmpty: Bool = true) -> Bool {
            guard case .string(let value) = patch[key] else { return true }
            return value.utf16.count <= max && (allowsEmpty || !value.isEmpty)
        }
        func lines(_ key: String, limit: Int, max: Int) -> Bool {
            guard case .array(let values) = patch[key] else { return true }
            return values.count <= limit && values.allSatisfy {
                if case .string(let value) = $0 { return value.utf16.count <= max }
                return false
            }
        }
        func https(_ key: String) -> Bool {
            guard case .string(let value) = patch[key], !value.isEmpty else { return true }
            return value.utf16.count <= 4096 && (try? TaskrossAPI.fileLink(value)) != nil
        }
        switch type {
        case .threads:
            return text("thread_title", max: 200, allowsEmpty: false) && text("thread_description", max: 8000)
                && text("app_name", max: 120) && https("thread_link") && lines("thread_tags", limit: 30, max: 64)
        case .files:
            let format = form.format.trimmed.lowercased()
            let formatValid = patch["file_format"] == nil || format.isEmpty
                || format.range(of: "^[a-z0-9][a-z0-9_-]{0,31}$", options: .regularExpression) != nil
            return text("file_name", max: 200) && https("file_url") && formatValid
                && (base?.file?.uploadId != nil || !form.title.trimmed.isEmpty || !form.link.trimmed.isEmpty)
        case .events:
            return text("event_title", max: 200, allowsEmpty: false) && text("event_description", max: 4000)
                && (form.timeType != .range || form.end > form.start)
                && lines("event_tags", limit: 30, max: 64) && lines("event_checklists", limit: 100, max: 500)
        case .references:
            return text("reference_source", max: 4096, allowsEmpty: false)
        }
    }

    private func save() {
        guard !busy, valid else { return }
        let fields = form.fields(for: type, existing: base)
        if fields.isEmpty { dismiss(); return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await store.saveEntry(type: type, parent: topic, existing: base,
                                          action: base == nil ? "create" : "update", fields: fields)
                dismiss()
            } catch {
                note = store.message(error)
                switch error {
                case ClientError.changed, ClientError.server(409, "version_conflict", _):
                    if let base { await readConflict(base) }
                default: break
                }
            }
        }
    }

    private func readConflict(_ base: Entry) async {
        var cursors: [EntryType: String] = [:]
        var seen: Set<String> = []
        repeat {
            guard let detail = try? await store.detail(topic, deleted: true, categories: [type], after: cursors),
                  let page = detail[type] else { return }
            if let latest = page.items.first(where: { $0.id == base.id }) {
                if latest.version != base.version { conflict = latest }
                return
            }
            guard let next = page.nextCursor, seen.insert(next).inserted else { return }
            cursors[type] = next
        } while !Task.isCancelled
    }
}

extension EntryType {
    var editorName: String {
        switch self {
        case .threads: "会话"
        case .files: "文件"
        case .events: "事项"
        case .references: "参考来源"
        }
    }

    var icon: String {
        switch self {
        case .threads: "person"
        case .files: "doc"
        case .events: "circle"
        case .references: "globe"
        }
    }
}
