import SwiftUI

private enum TimeChoice: String, CaseIterable {
    case none = "无", day = "日期", instant = "时间"
}

private struct EntryForm {
    var title: String
    var body: String
    var description: String
    var status: String
    var link: String
    var place: String
    var choice: TimeChoice
    var date: Date
    var end: Date
    var hasEnd: Bool
    var zone: TimeZone

    init(type: EntryType, entry: Entry?) {
        title = entry?.title ?? entry?.name ?? ""
        body = entry?.body ?? ""
        description = entry?.description ?? ""
        status = entry?.status ?? (type == .events ? "planned" : "open")
        link = entry?.url ?? ""
        place = entry?.location ?? ""
        zone = (entry?.time?.timeZone ?? entry?.due?.timeZone).flatMap(TimeZone.init(identifier:)) ?? .current
        let startDay = Wire.day(entry?.due?.date ?? entry?.time?.startDate)
        let startTime = (entry?.due?.at ?? entry?.time?.startsAt).flatMap(Wire.parseInstant)
        choice = startDay != nil ? .day : (startTime == nil ? .none : .instant)
        date = startTime ?? startDay ?? .now
        let finalDay = Wire.day(entry?.time?.endDate).flatMap { Calendar.current.date(byAdding: .day, value: -1, to: $0) }
        let finalTime = entry?.time?.endsAt.flatMap(Wire.parseInstant)
        hasEnd = finalTime != nil
        end = finalDay ?? finalTime ?? date.addingTimeInterval(3600)
    }

    func fields(for type: EntryType, fileKind: String?) throws -> Fields {
        func optional(_ value: String) -> JSONValue { value.optionalText.map(JSONValue.string) ?? .null }
        var fields: Fields = [:]
        switch type {
        case .context:
            fields = ["title": optional(title), "body": .string(body.trimmed)]
        case .todos:
            fields = ["title": .string(title.trimmed), "description": optional(description), "status": .string(status)]
            switch choice {
            case .none: fields["due"] = .null
            case .day: fields["due"] = .object(["kind": "date", "date": .string(Wire.dateString(date))])
            case .instant:
                fields["due"] = .object(["kind": "datetime", "at": .string(Wire.dateString(date, zone: zone, timed: true)),
                                         "time_zone": .string(zone.identifier)])
            }
        case .files:
            fields = ["name": .string(title.trimmed), "description": optional(description)]
            if fileKind != "upload" { fields["url"] = .string(link.trimmed) }
        case .events:
            fields = ["title": .string(title.trimmed), "description": optional(description), "status": .string(status), "location": optional(place)]
            switch choice {
            case .none: fields["time"] = .null
            case .day:
                let lastDay = max(Calendar.current.startOfDay(for: date), Calendar.current.startOfDay(for: end))
                guard let exclusiveEnd = Calendar.current.date(byAdding: .day, value: 1, to: lastDay) else { throw ClientError.invalidResponse }
                fields["time"] = .object(["kind": "all_day", "start_date": .string(Wire.dateString(date)),
                    "end_date": .string(Wire.dateString(exclusiveEnd)), "time_zone": .string(zone.identifier)])
            case .instant:
                fields["time"] = .object(["kind": "timed", "starts_at": .string(Wire.dateString(date, zone: zone, timed: true)),
                    "ends_at": hasEnd ? .string(Wire.dateString(end, zone: zone, timed: true)) : .null, "time_zone": .string(zone.identifier)])
            }
        }
        return fields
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
        _form = State(initialValue: EntryForm(type: type, entry: existing))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(type == .files ? "名称" : (type == .context ? "标题（可选）" : "标题"), text: $form.title)
                        .accessibilityIdentifier("record.title")
                    if type == .context {
                        HStack(alignment: .firstTextBaseline) {
                            TextField("背景", text: $form.body, axis: .vertical).lineLimit(4...10)
                                .accessibilityIdentifier("record.body")
                            Button {
                                if voice.active { voice.stop() }
                                else {
                                    let prefix = form.body
                                    Task { await voice.start { form.body = prefix + $0 } }
                                }
                            } label: { Image(systemName: voice.active ? "stop.fill" : "mic.fill") }
                            .buttonStyle(.borderless).disabled(busy || voice.starting)
                            .accessibilityLabel(voice.active ? "结束听写" : "听写")
                        }
                        if let note = voice.note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
                    } else {
                        if type == .files && base?.kind != "upload" {
                            TextField("https://", text: $form.link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        TextField("描述（可选）", text: $form.description, axis: .vertical).lineLimit(2...6)
                    }
                }
                if type == .todos || type == .events {
                    Section {
                        Picker("状态", selection: $form.status) {
                            if type == .todos { Text("待完成").tag("open"); Text("已完成").tag("done") }
                            else { Text("计划中").tag("planned"); Text("已发生").tag("occurred") }
                            Text("已取消").tag("cancelled")
                        }
                        if type == .events { TextField("地点（可选）", text: $form.place) }
                    }
                    Section(type == .todos ? "截止日期" : "事件时间") {
                        Picker("时间类型", selection: $form.choice) {
                            ForEach(TimeChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                        if form.choice != .none {
                            let components: DatePickerComponents = form.choice == .day ? [.date] : [.date, .hourAndMinute]
                            DatePicker(type == .todos ? "截止" : "开始", selection: $form.date, displayedComponents: components)
                                .onChange(of: form.date) { _, start in if form.end < start { form.end = start.addingTimeInterval(3600) } }
                            if type == .events {
                                if form.choice == .instant { Toggle("设置结束时间", isOn: $form.hasEnd) }
                                if form.choice == .day || form.hasEnd {
                                    DatePicker("结束", selection: $form.end, in: Calendar.current.startOfDay(for: form.date)..., displayedComponents: components)
                                }
                            }
                        }
                    }.environment(\.timeZone, form.choice == .instant ? form.zone : .current)
                }
                if let conflict {
                    Section("当前版本") {
                        Text(conflict.headline)
                        if let description = conflict.description { Text(description) }
                        if let body = conflict.body, conflict.title != nil { Text(body) }
                        Button("载入最新记录") {
                            base = conflict; form = EntryForm(type: type, entry: conflict); self.conflict = nil; note = nil
                        }
                    }
                }
                if let note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
            }
            .navigationTitle((base == nil ? "添加" : "编辑") + (type == .files && base == nil ? "链接" : type.label))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(busy || conflict != nil || !valid).accessibilityIdentifier("record.save")
                }
            }
        }.interactiveDismissDisabled(busy)
            .onDisappear { voice.stop() }
            .onChange(of: phase) { _, phase in if phase == .background { voice.stop() } }
    }

    private var valid: Bool {
        guard form.title.count <= 200, type == .context || !form.title.trimmed.isEmpty else { return false }
        switch type {
        case .context: return !form.body.trimmed.isEmpty && form.body.count <= 8000
        case .todos: return form.description.count <= 2000
        case .files: return form.description.count <= 1000 && (base?.kind == "upload" || ((try? TaskrossAPI.fileLink(form.link)) != nil && form.link.count <= 4096))
        case .events:
            return form.description.count <= 4000 && form.place.count <= 1000
                && (form.choice != .instant || !form.hasEnd || form.end > form.date)
        }
    }

    private func save() {
        guard !busy, valid else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                var fields = try form.fields(for: type, fileKind: base?.kind)
                if let base {
                    let before = try EntryForm(type: type, entry: base).fields(for: type, fileKind: base.kind)
                    fields = fields.filter { before[$0.key] != $0.value }
                    if fields.isEmpty { dismiss(); return }
                } else if type == .files { fields["kind"] = "link" }
                try await store.saveEntry(type: type, parent: topic, existing: base, action: base == nil ? "create" : "update", fields: fields)
                dismiss()
            } catch {
                note = store.message(error)
                if let base {
                    var cursor: String?
                    repeat {
                        guard let refreshed = try? await store.detail(topic, category: type, after: cursor), let page = refreshed[type] else { break }
                        if let latest = page.items.first(where: { $0.id == base.id }) {
                            if latest.version != base.version { conflict = latest }
                            break
                        }
                        cursor = page.nextCursor
                    } while cursor != nil
                }
            }
        }
    }
}
