import QuickLook
import SwiftUI
import UniformTypeIdentifiers

private struct EntrySelection: Identifiable {
    let type: EntryType
    let entry: Entry?
    var id: String { type.rawValue + (entry?.id ?? ".new") }
}

private struct TopicTopEdge: ViewModifier {
    @Binding var progress: CGFloat
    let travel: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            tracking(content.scrollEdgeEffectStyle(progress >= 1 ? .hard : .soft, for: .top))
        } else if #available(iOS 18, *) {
            tracking(content)
        } else { content }
    }

    @available(iOS 18, *)
    private func tracking<V: View>(_ view: V) -> some View {
        view.onScrollGeometryChange(for: CGFloat.self) { geometry in
            min(1, max(0, (geometry.contentOffset.y + geometry.contentInsets.top) / travel))
        } action: { _, value in progress = value }
    }
}

private enum TopicSpace: Hashable { case viewport, scroll }

struct TopicView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var detail: TopicDetail?
    @State private var tab = TopicTab.task
    @State private var query = ""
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
    @State private var loadedID: UUID?
    @State private var thumbnail: CGImage?
    @State private var headerProgress: CGFloat = 0
    @State private var headingHeight: CGFloat = 0
    @State private var topOverlap: CGFloat = 0
    let id: String
    let close: () -> Void

    private var hidden: Bool { detail?.task.deletedAt != nil }
    private var editable: Bool { store.writable && !hidden }
    private var needsAllPages: Bool { tab == .chats || (tab == .search && !query.trimmed.isEmpty) }
    private var collapsed: Bool { headerProgress >= 1 }
    private var coverHeight: CGFloat { sizeClass == .regular ? 220 : 156 }
    private var navigationTitle: String {
        switch tab {
        case .task: collapsed ? detail?.task.title ?? "" : ""
        case .chats, .files: tab.rawValue
        case .search: ""
        }
    }

    private var overview: some View {
        GeometryReader { viewport in
            let safeTop = viewport.safeAreaInsets.top
            let coversTop = store.art(id) != nil || thumbnail != nil
            let travel = max(1, (coversTop ? coverHeight - topOverlap : 0) + 24 + headingHeight)
            overviewContent(travel: travel, coversTop: coversTop)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    max(0, safeTop - proxy.frame(in: .named(TopicSpace.viewport)).minY)
                } action: { topOverlap = min(coverHeight, $0) }
                .overlay(alignment: .top) {
                    if coversTop && !collapsed {
                        let background = Color(uiColor: .systemBackground)
                        LinearGradient(stops: [
                            .init(color: background.opacity(0.2 + 0.8 * headerProgress), location: 0),
                            .init(color: background.opacity(0.06 + 0.68 * headerProgress), location: 0.6),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        .frame(height: topOverlap + 16)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .ignoresSafeArea(edges: coversTop ? .top : [])
        }
        .coordinateSpace(name: TopicSpace.viewport)
    }

    private func overviewContent(travel: CGFloat, coversTop: Bool) -> some View {
        ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 0) {
                    if coversTop {
                        Color.clear.frame(height: coverHeight).overlay {
                            if let art = store.art(id) { Image(art).resizable().scaledToFill() }
                            else if let thumbnail { Image(decorative: thumbnail, scale: 1).resizable().scaledToFill() }
                        }
                            .clipped().accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 17) {
                        Text(detail.task.title)
                            .font(.maco(.largeTitle, size: 42))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("detail.heading")
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headingHeight = $0 }
                        if let summary = detail.task.summary { Text(summary).font(.maco(.body)).lineSpacing(4).textSelection(.enabled) }
                        if let group = detail.group {
                            Label(group.name, systemImage: "folder").font(.maco(.caption)).foregroundStyle(.secondary)
                        }
                        ForEach(EntryType.allCases) { type in
                            if let page = detail[type] { section(type, page: page) }
                        }
                    }.padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 26)
                }.frame(maxWidth: 700, alignment: .leading).frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        if #available(iOS 18, *) { return 0 }
                        return min(1, max(0, -proxy.frame(in: .named(TopicSpace.scroll)).minY / travel))
                    } action: { value in
                        if #unavailable(iOS 18) { headerProgress = value }
                    }
            } else if note == nil {
                ProgressView().padding(.top, 90)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .coordinateSpace(name: TopicSpace.scroll)
        .modifier(TopicTopEdge(progress: $headerProgress, travel: travel))
    }

    var body: some View {
        TopicTabs(selection: $tab, query: $query) { destination in
            Group {
                if destination == .task { overview }
                else { recordsPage(destination) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let note {
                    Button { Task { await load() } } label: {
                        Label(note, systemImage: "arrow.clockwise").font(.maco(.footnote)).foregroundStyle(.secondary).padding(5)
                    }
                }
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(tab == .task && collapsed ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if let topic = detail?.task, !hidden || store.writable {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if hidden {
                            Button("恢复主题") { changeTopic(.restore) }
                        } else {
                            if editable && !showDeleted {
                                if tab == .task {
                                    Menu {
                                        ForEach(EntryType.allCases) { type in addEntryButton(type) }
                                        importButton
                                    } label: { Label("添加记录", systemImage: "plus") }
                                } else if tab == .files {
                                    Section { addEntryButton(.files); importButton }
                                }
                            }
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
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .disabled(busy).accessibilityLabel("主题选项").accessibilityIdentifier("detail.options")
                }
            }
        }
        .task(id: "\(store.scope)/\(id)/\(store.revision)/\(showDeleted)") { await load() }
        .task(id: needsAllPages ? loadedID : nil) {
            guard needsAllPages, let token = loadedID else { return }
            await loadRemainingPages(token: token)
        }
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

    private func addEntryButton(_ type: EntryType) -> some View {
        Button { editing = EntrySelection(type: type, entry: nil) } label: {
            Label(type == .files ? "添加链接" : type.label, systemImage: type.icon)
        }
    }

    private var importButton: some View {
        Button { importing = true } label: { Label("导入文件", systemImage: "doc.badge.plus") }
    }

    @ViewBuilder private func recordsPage(_ destination: TopicTab) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let detail {
                    let pending = EntryType.allCases.contains { detail[$0]?.nextCursor != nil }
                    switch destination {
                    case .files:
                        if let page = detail.files,
                           page.items.contains(where: { ($0.deletedAt != nil) == showDeleted }) || page.nextCursor != nil {
                            section(.files, page: page, showHeading: false)
                        } else { ContentUnavailableView("暂无文件", systemImage: TopicTab.files.symbol()) }
                    case .chats:
                        let chats = detail.chatSources(deleted: showDeleted)
                        ForEach(chats) { chat in
                            if let url = chat.url {
                                Link(destination: url) { Label(chat.title, systemImage: "person") }
                            } else { Label(chat.title, systemImage: "person") }
                        }
                        if pending && note == nil { ProgressView().frame(maxWidth: .infinity) }
                        else if chats.isEmpty && note == nil { ContentUnavailableView("暂无关联对话", systemImage: "person") }
                    case .search:
                        if !query.trimmed.isEmpty { searchResults(detail, pending: pending) }
                    case .task: EmptyView()
                    }
                } else if note == nil { ProgressView().frame(maxWidth: .infinity) }
            }
            .frame(maxWidth: 700, alignment: .leading).padding(24).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .safeAreaInset(edge: .top, spacing: 0) {
            if destination == .search { TopicSearchField(query: $query).frame(maxWidth: 700) }
        }
    }

    @ViewBuilder private func searchResults(_ detail: TopicDetail, pending: Bool) -> some View {
        let titleMatches = query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            [detail.task.title, detail.task.summary ?? ""].contains { $0.localizedStandardContains(String(term)) }
        }
        let hits = EntryType.allCases.map { type in
            (type, (detail[type]?.items ?? []).filter { ($0.deletedAt != nil) == showDeleted && $0.matches(query) })
        }
        if titleMatches {
            Button { tab = .task } label: { Label(detail.task.title, systemImage: TopicTab.task.symbol(selected: true)) }
        }
        ForEach(hits, id: \.0) { type, items in
            if !items.isEmpty { section(type, page: RecordPage(items: items), showHeading: true) }
        }
        if pending && note == nil { ProgressView().frame(maxWidth: .infinity) }
        else if !titleMatches && hits.allSatisfy({ $0.1.isEmpty }) && note == nil { ContentUnavailableView.search(text: query) }
    }

    @ViewBuilder private func section(_ type: EntryType, page: RecordPage, showHeading: Bool? = nil) -> some View {
        let items = page.items.filter { showDeleted ? $0.deletedAt != nil : $0.deletedAt == nil }
        if !items.isEmpty || page.nextCursor != nil {
            VStack(alignment: .leading, spacing: tab == .files ? 16 : 13) {
                if showHeading ?? (type != .context || showDeleted) {
                    Text(type.label).font(.maco(.headline)).accessibilityAddTraits(.isHeader)
                }
                ForEach(items) { entry in
                    row(entry, type)
                        .contextMenu {
                            if let url = entry.source?.webURL {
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
                        Button("恢复记录") { changeEntry(entry, type, action: "restore") }.font(.maco(.footnote)).disabled(busy)
                    }
                }
                if let after = page.nextCursor {
                    Button("更多\(type.label)") { more(type, after: after) }.font(.maco(.subheadline)).disabled(loadingPage != nil)
                }
            }.padding(.top, type == .context ? 1 : 5)
        }
    }

    @ViewBuilder private func row(_ entry: Entry, _ type: EntryType) -> some View {
        switch type {
        case .context:
            VStack(alignment: .leading, spacing: 6) {
                if let title = entry.title { Text(title).font(.maco(.headline)) }
                Text(entry.body ?? "").font(.maco(.body)).lineSpacing(4).textSelection(.enabled)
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
                        if let description = entry.description { Text(description).font(.maco(.subheadline)).foregroundStyle(.secondary) }
                        if let due = entry.due, let text = Self.dueText(due) { Text(text).font(.maco(.caption)).foregroundStyle(.secondary) }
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
                if tab == .files {
                    FileCard(entry: entry)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(entry.headline, systemImage: entry.kind == "link" ? "link" : "doc")
                            .font(.maco(.subheadline).weight(.medium)).foregroundStyle(.primary)
                        if let description = entry.description { Text(description).font(.maco(.footnote)).foregroundStyle(.secondary) }
                    }.padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
                }
            }.buttonStyle(.plain).disabled(entry.deletedAt != nil || hidden || busy)
        case .events:
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Image(systemName: "calendar").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.headline).strikethrough(entry.status == "cancelled")
                    if let text = Self.eventText(entry) { Text(text).font(.maco(.subheadline)).foregroundStyle(.secondary) }
                    if let description = entry.description { Text(description).font(.maco(.subheadline)).foregroundStyle(.secondary) }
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
        loadedID = nil
        do {
            let fresh = try await store.detail(id, deleted: showDeleted || store.filter == .deleted)
            guard token == fetchID, !Task.isCancelled else { return }
            detail = fresh
            loadedID = token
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
        note = nil
        Task {
            defer { loadingPage = nil }
            do { try await appendPage(type, after: after, token: token) }
            catch { if !Task.isCancelled && token == fetchID { note = store.message(error) } }
        }
    }

    private func loadRemainingPages(token: UUID) async {
        do {
            for type in EntryType.allCases {
                var seen = Set<String>()
                while let cursor = detail?[type]?.nextCursor {
                    guard seen.insert(cursor).inserted else { throw ClientError.invalidResponse }
                    try await appendPage(type, after: cursor, token: token)
                }
            }
        } catch { if !Task.isCancelled && token == fetchID { note = store.message(error) } }
    }

    private func appendPage(_ type: EntryType, after: String, token: UUID) async throws {
        try Task.checkCancellation()
        guard token == fetchID else { throw CancellationError() }
        let next = try await store.detail(id, deleted: showDeleted || hidden, category: type, after: after)
        try Task.checkCancellation()
        guard token == fetchID else { throw CancellationError() }
        guard var current = detail?[type], current.nextCursor == after else { return }
        guard let page = next[type], page.nextCursor != after else { throw ClientError.invalidResponse }
        let known = Set(current.items.map(\.id))
        current.items += page.items.filter { !known.contains($0.id) }
        current.nextCursor = page.nextCursor
        detail?[type] = current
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
