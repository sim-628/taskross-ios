import QuickLook
import SwiftUI
import UniformTypeIdentifiers

private struct EntrySelection: Identifiable {
    let type: EntryType
    let entry: Entry?
    var id: String { type.rawValue + (entry?.id ?? ".new") }
}

struct TopicView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = 42.0
    @State private var detail: TopicDetail?
    @State private var draft = ""
    @State private var note: String?
    @State private var busy = false
    @State private var showDeleted = false
    @State private var editing: EntrySelection?
    @State private var editTopic: Topic?
    @State private var removeTopic = false
    @State private var removeEntry: EntrySelection?
    @State private var importing = false
    @State private var preview: URL?
    @State private var loadingPage: EntryType?
    @State private var fetchID = UUID()
    @State private var thumbnail: CGImage?
    let id: String
    let close: () -> Void

    private var hidden: Bool { detail?.task.deletedAt != nil }
    private var editable: Bool { store.writable && !hidden }

    var body: some View {
        ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 0) {
                    if store.art(id) != nil || thumbnail != nil {
                        Color.clear.frame(height: sizeClass == .regular ? 220 : 156).overlay {
                            if let art = store.art(id) { Image(art).resizable().scaledToFill() }
                            else if let thumbnail { Image(decorative: thumbnail, scale: 1).resizable().scaledToFill() }
                        }
                            .clipped().accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 17) {
                        Text(detail.task.title)
                            .font(.system(size: titleSize, weight: .regular, design: .serif))
                            .accessibilityAddTraits(.isHeader)
                        if let summary = detail.task.summary { Text(summary).font(.body).lineSpacing(4).textSelection(.enabled) }
                        if let group = detail.group {
                            Label(group.name, systemImage: "folder").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(EntryType.allCases) { type in
                            if let page = detail[type] { section(type, page: page) }
                        }
                    }.padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 26)
                }.frame(maxWidth: 700, alignment: .leading).frame(maxWidth: .infinity)
            } else if note == nil {
                ProgressView().padding(.top, 90)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .ignoresSafeArea(edges: store.art(id) == nil && thumbnail == nil ? [] : .top)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                if let note {
                    Button { Task { await load() } } label: {
                        Label(note, systemImage: "arrow.clockwise").font(.footnote).foregroundStyle(.secondary).padding(5)
                    }
                }
                if detail != nil {
                    if hidden && store.writable {
                        Button("恢复主题") { changeTopic(.restore) }.buttonStyle(.borderedProminent).disabled(busy).padding(8)
                    } else if editable && !showDeleted {
                        ComposerBar(placeholder: "添加背景", text: $draft, busy: busy, submit: addContext) {
                            Menu {
                                ForEach(EntryType.allCases) { type in
                                    Button { editing = EntrySelection(type: type, entry: nil) } label: {
                                        Label(type == .files ? "添加链接" : type.label, systemImage: type.icon)
                                    }
                                }
                                Button { importing = true } label: { Label("导入文件", systemImage: "doc.badge.plus") }
                            } label: { RoundIcon(symbol: "plus", diameter: 44) }
                            .accessibilityLabel("添加记录").accessibilityIdentifier("detail.add")
                        }
                    }
                }
            }.frame(maxWidth: 700).frame(maxWidth: .infinity)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if let topic = detail?.task {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if !hidden {
                            Button { store.pin(id) } label: { Label(store.pins.contains(id) ? "取消置顶" : "置顶", systemImage: "pin") }
                            Button { showDeleted.toggle() } label: {
                                Label(showDeleted ? "查看当前记录" : "已删除的记录", systemImage: "clock.arrow.circlepath")
                            }
                            if editable {
                                Button { editTopic = topic } label: { Label("编辑主题", systemImage: "pencil") }
                                Menu {
                                    Button("未分组") { move(to: nil) }
                                    ForEach(store.groups) { group in Button(group.name) { move(to: group.id) } }
                                } label: { Label("移动到分组", systemImage: "folder") }
                                Button(role: .destructive) { removeTopic = true } label: { Label("删除主题", systemImage: "trash") }
                            }
                        } else if store.writable {
                            Button("恢复主题") { changeTopic(.restore) }
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .disabled(busy).accessibilityLabel("主题选项").accessibilityIdentifier("detail.options")
                }
            }
        }
        .task(id: "\(store.scope)/\(id)/\(store.revision)/\(showDeleted)") { await load() }
        .task(id: detail?.task.lastActivityAt) {
            guard let detail else { thumbnail = nil; return }
            let next = await store.thumbnail(for: detail.task, files: detail.files?.items)
            if !Task.isCancelled { thumbnail = next }
        }
        .sheet(item: $editing) { choice in EntryEditor(type: choice.type, topic: id, existing: choice.entry) }
        .sheet(item: $editTopic) { TopicEditor(topic: $0) }
        .confirmationDialog("删除这个主题？", isPresented: $removeTopic, titleVisibility: .visible) {
            Button("删除主题", role: .destructive) { changeTopic(.delete) }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除这条记录？", isPresented: Binding(get: { removeEntry != nil }, set: { if !$0 { removeEntry = nil } }),
                            titleVisibility: .visible, presenting: removeEntry) { value in
            Button("删除记录", role: .destructive) { if let entry = value.entry { changeEntry(entry, value.type, action: "delete") } }
            Button("取消", role: .cancel) {}
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            let scope = store.scope
            run {
                let (bytes, mime) = try await Self.readFile(url)
                guard store.scope == scope else { throw ClientError.wrongScope }
                try await store.attach(bytes: bytes, name: url.lastPathComponent, mime: mime, to: id)
            }
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in if new == nil { Self.removePreview(old) } }
        .onDisappear { Self.removePreview(preview) }
    }

    @ViewBuilder private func section(_ type: EntryType, page: RecordPage) -> some View {
        let items = page.items.filter { showDeleted ? $0.deletedAt != nil : $0.deletedAt == nil }
        if !items.isEmpty || page.nextCursor != nil {
            VStack(alignment: .leading, spacing: 13) {
                if type != .context || showDeleted {
                    Text(type.label).font(.headline).accessibilityAddTraits(.isHeader)
                }
                ForEach(items) { entry in
                    row(entry, type)
                        .contextMenu {
                            if let source = entry.source?.url, let url = URL(string: source),
                               ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                               url.host != nil, url.user == nil, url.password == nil {
                                Link(destination: url) { Label("查看来源", systemImage: "arrow.up.right") }
                            }
                            if editable {
                                if entry.deletedAt == nil {
                                    Button { editing = EntrySelection(type: type, entry: entry) } label: { Label("编辑", systemImage: "pencil") }
                                    Button(role: .destructive) { removeEntry = EntrySelection(type: type, entry: entry) } label: { Label("删除", systemImage: "trash") }
                                } else {
                                    Button { changeEntry(entry, type, action: "restore") } label: { Label("恢复记录", systemImage: "arrow.uturn.backward") }
                                }
                            }
                        }
                    if showDeleted && editable {
                        Button("恢复记录") { changeEntry(entry, type, action: "restore") }.font(.footnote).disabled(busy)
                    }
                }
                if let after = page.nextCursor {
                    Button("更多\(type.label)") { more(type, after: after) }.font(.subheadline).disabled(loadingPage != nil)
                }
            }.padding(.top, type == .context ? 1 : 5)
        }
    }

    @ViewBuilder private func row(_ entry: Entry, _ type: EntryType) -> some View {
        switch type {
        case .context:
            VStack(alignment: .leading, spacing: 6) {
                if let title = entry.title { Text(title).font(.headline) }
                Text(entry.body ?? "").font(.body).lineSpacing(4).textSelection(.enabled)
            }
        case .todos:
            Button {
                let status = entry.status == "done" ? "open" : "done"
                changeEntry(entry, type, action: "update", fields: ["status": .string(status)])
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 11) {
                    Image(systemName: entry.status == "done" ? "checkmark.circle.fill" : (entry.status == "cancelled" ? "minus.circle" : "circle"))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.headline).strikethrough(entry.status == "done").foregroundStyle(entry.status == "open" ? .primary : .secondary)
                        if let description = entry.description { Text(description).font(.subheadline).foregroundStyle(.secondary) }
                        if let due = entry.due, let text = Self.dueText(due) { Text(text).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!editable || busy || entry.deletedAt != nil)
                .accessibilityValue(entry.status == "done" ? "已完成" : (entry.status == "cancelled" ? "已取消" : "未完成"))
        case .files:
            Button {
                run {
                    if entry.kind == "upload" { preview = try await store.preview(entry) }
                    else { openURL(try TaskrossAPI.fileLink(entry.url ?? "")) }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label(entry.headline, systemImage: entry.kind == "link" ? "link" : "doc")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                    if let description = entry.description { Text(description).font(.footnote).foregroundStyle(.secondary) }
                }.padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
            }.buttonStyle(.plain).disabled(entry.deletedAt != nil || hidden || busy)
        case .events:
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Image(systemName: "calendar").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.headline).strikethrough(entry.status == "cancelled")
                    if let text = Self.eventText(entry) { Text(text).font(.subheadline).foregroundStyle(.secondary) }
                    if let description = entry.description { Text(description).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private static func dueText(_ due: Due) -> String? {
        if due.kind == "date" { return Wire.day(due.date)?.formatted(date: .abbreviated, time: .omitted) }
        return due.at.flatMap(Wire.parseInstant)?.formatted(date: .abbreviated, time: .shortened)
    }

    private static func eventText(_ entry: Entry) -> String? {
        var pieces: [String] = []
        if let time = entry.time {
            if time.kind == "all_day", let day = Wire.day(time.startDate) {
                var text = day.formatted(date: .abbreviated, time: .omitted)
                if let end = Wire.day(time.endDate), let last = Calendar.current.date(byAdding: .day, value: -1, to: end),
                   last > day { text += " – " + last.formatted(date: .abbreviated, time: .omitted) }
                pieces.append(text)
            } else if let start = time.startsAt.flatMap(Wire.parseInstant) {
                var text = start.formatted(date: .abbreviated, time: .shortened)
                if let end = time.endsAt.flatMap(Wire.parseInstant) { text += " – " + end.formatted(date: Calendar.current.isDate(start, inSameDayAs: end) ? .omitted : .abbreviated, time: .shortened) }
                pieces.append(text)
            }
        }
        if let place = entry.location { pieces.append(place) }
        if entry.status == "cancelled" { pieces.append("已取消") }
        if entry.status == "occurred" { pieces.append("已发生") }
        return pieces.isEmpty ? nil : pieces.joined(separator: " · ")
    }

    private func addContext() {
        let body = draft.trimmed
        guard !body.isEmpty else { return }
        guard body.count <= 8000 else { note = "背景最多 8,000 字。"; return }
        run { try await store.saveEntry(type: .context, parent: id, action: "create", fields: ["body": .string(body)]); draft = "" }
    }

    private func changeEntry(_ entry: Entry, _ type: EntryType, action: String, fields: Fields = [:]) {
        run { try await store.saveEntry(type: type, parent: id, existing: entry, action: action, fields: fields) }
    }

    private func move(to group: String?) {
        guard var topic = detail?.task, topic.groupId != group else { return }
        topic.groupId = group
        run { _ = try await store.saveTopic(topic, action: .move); try? await store.loadGroups() }
    }

    private func changeTopic(_ action: LibraryStore.TopicAction) {
        guard let topic = detail?.task else { return }
        run { _ = try await store.saveTopic(topic, action: action); close() }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        note = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { await load(); if !Task.isCancelled { note = store.message(error) } }
        }
    }

    private func load() async {
        let token = UUID()
        fetchID = token
        do {
            let fresh = try await store.detail(id, deleted: showDeleted || store.filter == .deleted)
            guard token == fetchID, !Task.isCancelled else { return }
            detail = fresh
            note = nil
        } catch {
            guard token == fetchID, !Task.isCancelled else { return }
            if case ClientError.missing = error { detail = nil }
            if case ClientError.server(let code, _, _) = error, [401, 403, 404].contains(code) { detail = nil }
            note = store.message(error)
        }
    }

    private func more(_ type: EntryType, after: String) {
        guard loadingPage == nil else { return }
        let token = fetchID
        loadingPage = type
        Task {
            defer { loadingPage = nil }
            do {
                let next = try await store.detail(id, deleted: showDeleted || hidden, category: type, after: after)
                guard token == fetchID, var current = detail?[type], let page = next[type] else { return }
                let known = Set(current.items.map(\.id))
                current.items += page.items.filter { !known.contains($0.id) }
                current.nextCursor = page.nextCursor
                detail?[type] = current
            } catch { note = store.message(error) }
        }
    }

    nonisolated private static func readFile(_ url: URL) async throws -> (Data, String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: 10_485_761) ?? Data()
        guard (1...10_485_760).contains(bytes.count) else { throw ClientError.invalidFile }
        let mime = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType?.preferredMIMEType)
            ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return (bytes, mime)
    }

    private static func removePreview(_ url: URL?) {
        guard let folder = url?.deletingLastPathComponent(), folder.deletingLastPathComponent().standardizedFileURL ==
                URL.temporaryDirectory.appending(path: "TaskrossPreviews", directoryHint: .isDirectory).standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}
