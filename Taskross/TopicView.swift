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
            tracking(content
                .scrollEdgeEffectStyle(progress >= 1 ? .hard : .soft, for: .top)
                .scrollEdgeEffectHidden(true, for: .bottom))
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

private enum TopicInformation: Identifiable {
    case description, records(EntryType), entry(Entry)

    var id: String {
        switch self {
        case .description: "description"
        case .records(let type): type.rawValue
        case .entry(let entry): entry.type.rawValue + entry.id
        }
    }
}

private struct TopicPaging: Equatable {
    let token: UUID
    let categories: [EntryType]
}

struct TopicView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var detail: TopicDetail?
    @State private var tab = TopicTab.task
    @State private var query = ""
    @State private var note: String?
    @State private var busy = false
    @State private var showDeleted = false
    @State private var editing: EntrySelection?
    @State private var editTopic: Topic?
    @State private var information: TopicInformation?
    @State private var afterInformation: (() -> Void)?
    @State private var removeTopic = false
    @State private var removeEntry: EntrySelection?
    @State private var importing = false
    @State private var preview: URL?
    @State private var loadingMore = false
    @State private var fetchID = UUID()
    @State private var loadedID: UUID?
    @State private var thumbnail: CGImage?
    @State private var headerProgress: CGFloat = 0
    @State private var headingHeight: CGFloat = 0
    @State private var topOverlap: CGFloat = 0
    let id: String
    let close: () -> Void

    private var hidden: Bool { detail?.task.deletedAt != nil }
    private var includeDeleted: Bool { showDeleted || store.filter == .deleted }
    private var collapsed: Bool { headerProgress >= 1 }
    private var coverArt: String? {
        guard detail?.task.coverUrl == nil else { return nil }
        if store.isLocal && id == "example.wave" { return "TaskWave" }
        return store.art(id)
    }
    private var navigationTitle: String {
        switch tab {
        case .task: collapsed ? detail?.task.title ?? "" : ""
        case .chats, .files: tab.rawValue
        case .search: ""
        }
    }

    private var paging: TopicPaging? {
        guard let loadedID else { return nil }
        if case .records(let type) = information { return TopicPaging(token: loadedID, categories: [type]) }
        let categories: [EntryType] = switch tab {
        case .task, .chats: [.threads]
        case .files: [.files, .references]
        case .search: query.trimmed.isEmpty ? [] : EntryType.allCases
        }
        return TopicPaging(token: loadedID, categories: categories)
    }

    private var overview: some View {
        GeometryReader { viewport in
            let safeTop = viewport.safeAreaInsets.top
            let coversTop = coverArt != nil || thumbnail != nil
            let coverHeight = min(250, viewport.size.width / 2)
            let travel = max(1, (coversTop ? coverHeight - topOverlap : 0) + 24 + headingHeight)
            overviewContent(travel: travel, coverHeight: coversTop ? coverHeight : nil)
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

    private func overviewContent(travel: CGFloat, coverHeight: CGFloat?) -> some View {
        ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 0) {
                    if let coverHeight {
                        Color.clear.frame(height: coverHeight).overlay {
                            if let coverArt { Image(coverArt).resizable().scaledToFill() }
                            else if let thumbnail { Image(decorative: thumbnail, scale: 1).resizable().scaledToFill() }
                        }.clipped().accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 17) {
                        VStack(alignment: .leading, spacing: 8) {
                            TaskAvatars(user: store.account, threads: visibleItems(.threads), hasMore: detail.threads?.nextCursor != nil) {
                                tab = .chats
                            }
                            Text(detail.task.title)
                                .font(.maco(.largeTitle, size: 32).weight(.semibold)).tracking(-0.32)
                                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("detail.heading")
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headingHeight = $0 }
                        if !detail.task.description.isEmpty {
                            TaskDescriptionPreview(text: detail.task.description) { information = .description }
                        }
                        if let events = detail.events, !visibleItems(.events).isEmpty || events.nextCursor != nil {
                            VStack(alignment: .leading, spacing: 12) {
                                sectionTitle(EntryType.events.label)
                                ForEach(visibleItems(.events)) { entry in recordRow(entry) }
                                moreButton(.events)
                            }
                        }
                        compactSection(.files)
                        compactSection(.references)
                    }
                    .padding(24).padding(.bottom, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: 700, alignment: .leading).frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    if #available(iOS 18, *) { return 0 }
                    return min(1, max(0, -proxy.frame(in: .named(TopicSpace.scroll)).minY / travel))
                } action: { value in
                    if #unavailable(iOS 18) { headerProgress = value }
                }
            }
        }
        .overlay { initialProgress }
        .background(Color(uiColor: .systemBackground))
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .coordinateSpace(name: TopicSpace.scroll)
        .modifier(TopicTopEdge(progress: $headerProgress, travel: travel))
    }

    var body: some View {
        TopicTabs(selection: $tab) { destination in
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
        .toolbarBackground(tab == .task && !collapsed ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            if let task = detail?.task {
                ToolbarItem(placement: .topBarTrailing) { options(for: task) }
            }
        }
        .task(id: "\(store.scope)/\(id)/\(store.revision)/\(includeDeleted)/\(showDeleted)") { await load() }
        .task(id: paging) { if let work = paging { await loadRemainingPages(work) } }
        .task(id: store.scope) { await store.loadAgents() }
        .task(id: detail?.task) {
            guard let detail, coverArt == nil else { thumbnail = nil; return }
            let next = await store.thumbnail(for: detail.task, files: detail.files?.items)
            if !Task.isCancelled { thumbnail = next }
        }
        .sheet(item: $editing) { choice in EntryEditor(type: choice.type, topic: id, existing: choice.entry) }
        .sheet(item: $editTopic) { TopicEditor(topic: $0) }
        .sheet(item: $information, onDismiss: {
            let action = afterInformation
            afterInformation = nil
            action?()
        }) { info in informationSheet(info) }
        .confirmationDialog("删除这个主题？", isPresented: $removeTopic, titleVisibility: .visible) {
            Button("删除主题", role: .destructive) { changeTopic(.delete) }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除这条记录？", isPresented: Binding(get: { removeEntry != nil }, set: { if !$0 { removeEntry = nil } }),
                            titleVisibility: .visible, presenting: removeEntry) { value in
            Button("删除记录", role: .destructive) { if let entry = value.entry { changeEntry(entry, action: "delete") } }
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

    private func options(for topic: Topic) -> some View {
        Menu {
            if hidden {
                Button("恢复主题") { changeTopic(.restore) }
            } else {
                if !showDeleted {
                    switch tab {
                    case .task:
                        Menu {
                            ForEach(EntryType.allCases) { type in addEntryButton(type) }
                            importButton
                        } label: { Label("添加记录", systemImage: "plus") }
                    case .chats: addEntryButton(.threads)
                    case .files:
                        Section { addEntryButton(.files); addEntryButton(.references); importButton }
                    case .search: EmptyView()
                    }
                }
                Button { store.pin(id) } label: { Label(store.pins.contains(id) ? "取消置顶" : "置顶", systemImage: "pin") }
                Button { showDeleted.toggle() } label: {
                    Label(showDeleted ? "查看当前记录" : "已删除的记录", systemImage: "clock.arrow.circlepath")
                }
                Button { editTopic = topic } label: { Label("编辑主题", systemImage: "pencil") }
                Menu {
                    Button("未分组") { move(to: nil) }
                    ForEach(store.groups) { group in Button(group.name) { move(to: group.id) } }
                } label: { Label("移动到分组", systemImage: "folder") }
                Button(role: .destructive) { removeTopic = true } label: { Label("删除主题", systemImage: "trash") }
            }
        } label: { Image(systemName: "ellipsis") }
        .disabled(busy).accessibilityLabel("主题选项").accessibilityIdentifier("detail.options")
    }

    private func addEntryButton(_ type: EntryType) -> some View {
        Button { editing = EntrySelection(type: type, entry: nil) } label: {
            Label(type == .files ? "文件链接" : type.editorName, systemImage: type.icon)
        }
    }

    private var importButton: some View {
        Button { importing = true } label: { Label("导入文件", systemImage: "doc.badge.plus") }
    }

    private func visibleItems(_ type: EntryType) -> [Entry] {
        (detail?[type]?.items ?? []).filter { ($0.deletedAt != nil) == showDeleted }
    }

    @ViewBuilder private func compactSection(_ type: EntryType) -> some View {
        let items = visibleItems(type)
        let pending = detail?[type]?.nextCursor != nil
        if !items.isEmpty || pending {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle(type.label)
                ForEach(items.prefix(2)) { entry in recordRow(entry) }
                if items.count > 2 || pending {
                    Button { information = .records(type) } label: {
                        Text(pending ? "…" : "+\(items.count - 2)").font(.maco(.caption2).weight(.semibold))
                            .foregroundStyle(Color(uiColor: .systemBackground))
                            .frame(width: 28, height: 28).background(.primary, in: Circle())
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    }
                    .buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, -34)
                    .accessibilityLabel("Show all \(type.label)")
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.maco(.headline, size: 17).weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    private var filesAndLinks: [Entry] {
        let files = visibleItems(.files)
        var added = Set(files.compactMap { $0.file?.fileUrl?.webURL })
        let links = visibleItems(.references).filter { entry in
            guard case .reference(let reference) = entry.content, let url = reference.referenceSource.webURL else { return false }
            return added.insert(url).inserted
        }
        return files + links
    }

    @ViewBuilder private func recordsPage(_ destination: TopicTab) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 17) {
                if let detail {
                    switch destination {
                    case .files:
                        timeline(filesAndLinks, categories: [.files, .references], empty: "暂无文件或网页链接", icon: TopicTab.files.symbol())
                    case .chats:
                        timeline(visibleItems(.threads), categories: [.threads], empty: "暂无关联对话", icon: TopicTab.chats.symbol())
                    case .search:
                        if !query.trimmed.isEmpty { searchResults(detail) }
                    case .task: EmptyView()
                    }
                }
            }
            .frame(maxWidth: 700, alignment: .leading).padding(24).frame(maxWidth: .infinity)
        }
        .overlay { initialProgress }
        .background(Color(uiColor: .systemBackground))
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .safeAreaInset(edge: .top, spacing: 0) {
            if destination == .search {
                TopicSearchField(query: $query).frame(maxWidth: 700)
            }
        }
    }

    @ViewBuilder private var initialProgress: some View {
        if detail == nil && note == nil {
            ProgressView().accessibilityIdentifier("detail.loading")
        }
    }

    @ViewBuilder private func timeline(_ entries: [Entry], categories: [EntryType], empty: String, icon: String) -> some View {
        let calendar = Calendar.current
        let days = Dictionary(grouping: entries) { $0.displayDate.map(calendar.startOfDay(for:)) }
        ForEach(days.keys.sorted { ($0 ?? .distantPast) > ($1 ?? .distantPast) }, id: \.self) { day in
            LazyVStack(alignment: .leading, spacing: 12) {
                sectionTitle(day.map(dayLabel) ?? "Undated")
                ForEach(days[day, default: []].sorted(by: timelineOrder)) { entry in recordRow(entry) }
            }
        }
        if categories.contains(where: { detail?[$0]?.nextCursor != nil }) {
            if note == nil { ProgressView().frame(maxWidth: .infinity) }
        } else if entries.isEmpty { ContentUnavailableView(empty, systemImage: icon) }
    }

    private func timelineOrder(_ first: Entry, _ second: Entry) -> Bool {
        let firstTime = first.displayDate ?? first.createdAt
        let secondTime = second.displayDate ?? second.createdAt
        return (firstTime, first.id) > (secondTime, second.id)
    }

    private func dayLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    @ViewBuilder private func searchResults(_ detail: TopicDetail) -> some View {
        let titleMatches = query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            [detail.task.title, detail.task.description].contains { $0.localizedStandardContains(String(term)) }
        }
        let hits = EntryType.allCases.map { type in (type, visibleItems(type).filter { $0.matches(query) }) }
        if titleMatches {
            Button { tab = .task } label: { Label(detail.task.title, systemImage: TopicTab.task.symbol(selected: true)) }
        }
        ForEach(hits, id: \.0) { type, items in
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle(type.label)
                    ForEach(items) { entry in recordRow(entry) }
                }
            }
        }
        if EntryType.allCases.contains(where: { detail[$0]?.nextCursor != nil }) {
            if note == nil { ProgressView().frame(maxWidth: .infinity) }
        } else if !titleMatches && hits.allSatisfy({ $0.1.isEmpty }) && note == nil {
            ContentUnavailableView.search(text: query)
        }
    }

    private func recordRow(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            recordContent(entry)
                .accessibilityIdentifier("record.\(entry.id)")
                .contextMenu {
                    if case .thread = entry.content, entry.deletedAt == nil {
                        Button { information = .entry(entry) } label: { Label("查看摘要", systemImage: "text.alignleft") }
                    }
                    if !hidden {
                        if entry.deletedAt == nil {
                            Button { closeInformation { editing = EntrySelection(type: entry.type, entry: entry) } } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            Button(role: .destructive) { closeInformation { removeEntry = EntrySelection(type: entry.type, entry: entry) } } label: {
                                Label("删除", systemImage: "trash")
                            }
                        } else {
                            Button { changeEntry(entry, action: "restore") } label: { Label("恢复记录", systemImage: "arrow.uturn.backward") }
                        }
                    }
                }
            if showDeleted && !hidden {
                Button("恢复记录") { changeEntry(entry, action: "restore") }.font(.maco(.footnote)).disabled(busy)
            }
        }
    }

    @ViewBuilder private func recordContent(_ entry: Entry) -> some View {
        let canOpen = entry.deletedAt == nil && !hidden
        switch entry.content {
        case .thread(let thread):
            Button {
                if let url = thread.threadLink.webURL, canOpen { openURL(url) }
                else { information = .entry(entry) }
            } label: { ThreadCard(thread: thread, canOpen: canOpen && thread.threadLink.webURL != nil) }
                .buttonStyle(.plain)
        case .event(let event):
            Button {
                if event.isCalendarEvent || !canOpen { information = .entry(entry) }
                else { changeEntry(entry, action: "update", fields: ["event_completed": .bool(!event.eventCompleted)]) }
            } label: { ActionCard(event: event) }
                .buttonStyle(.plain).disabled(busy)
        case .file(let file):
            if let url = file.webpage {
                websiteRow(url: url, title: file.fileName, canOpen: canOpen, filesStyle: true)
            } else if file.uploadId != nil || file.fileUrl?.webURL != nil {
                Button {
                    if file.uploadId == nil, let url = file.fileUrl?.webURL { openURL(url) }
                    else { closeInformation { run { preview = try await store.preview(entry) } } }
                } label: { FileCard(file: file, title: entry.headline) }
                    .buttonStyle(.plain).disabled(!canOpen || busy)
            } else { FileCard(file: file, title: entry.headline) }
        case .reference(let reference):
            if let url = reference.referenceSource.webURL {
                websiteRow(url: url, title: nil, canOpen: canOpen, filesStyle: tab == .files)
            } else {
                Label(reference.referenceSource, systemImage: "text.alignleft")
                    .padding(.horizontal, 20).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .taskCardSurface(Color("FileCardSurface")).textSelection(.enabled)
            }
        }
    }

    private func websiteRow(url: URL, title: String?, canOpen: Bool, filesStyle: Bool) -> some View {
        Button { openURL(url) } label: {
            LinkCard(url: url, title: title, titleFont: filesStyle ? FileCard.titleFont : .maco(.body, size: 17).weight(.medium))
        }
            .buttonStyle(.plain).disabled(!canOpen)
    }

    private func closeInformation(_ action: @escaping () -> Void) {
        guard information != nil else { action(); return }
        afterInformation = action
        information = nil
    }

    @ViewBuilder private func informationSheet(_ info: TopicInformation) -> some View {
        switch info {
        case .description:
            if let task = detail?.task {
                TaskInformationSheet(title: "Task", height: 260) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(task.title).font(.maco(.title2).weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text(task.description).font(.maco(.body)).lineSpacing(3).textSelection(.enabled)
                    }.padding(.horizontal, 8).padding(.top, 5)
                }
            }
        case .records(let type):
            TaskInformationSheet(title: type.label, height: 312) {
                LazyVStack(spacing: 12) {
                    ForEach(visibleItems(type)) { entry in recordRow(entry) }
                    if detail?[type]?.nextCursor != nil {
                        if note == nil { ProgressView().frame(maxWidth: .infinity) }
                        else { moreButton(type) }
                    }
                }
            }
        case .entry(let entry):
            TaskInformationSheet(title: entry.type.label, height: 260) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(entry.headline).font(.maco(.title2).weight(.semibold)).accessibilityAddTraits(.isHeader)
                    switch entry.content {
                    case .thread(let thread):
                        if !thread.threadDescription.isEmpty { Text(thread.threadDescription).textSelection(.enabled) }
                        if !thread.threadTags.isEmpty { Text(thread.threadTags.joined(separator: " · ")).foregroundStyle(.secondary) }
                    case .event(let event):
                        if let time = event.displayTime { Label(time, systemImage: "calendar").foregroundStyle(.secondary) }
                        if let description = event.eventDescription { Text(description).textSelection(.enabled) }
                        ForEach(event.eventChecklists.indices, id: \.self) { index in
                            Label(event.eventChecklists[index], systemImage: "circle")
                        }
                    default: EmptyView()
                    }
                }.padding(.horizontal, 8).padding(.top, 5)
            }
        }
    }

    @ViewBuilder private func moreButton(_ type: EntryType) -> some View {
        if let after = detail?[type]?.nextCursor {
            Button("More \(type.label)") { more(type, after: after) }
                .font(.maco(.subheadline)).disabled(loadingMore)
        }
    }

    private func changeEntry(_ entry: Entry, action: String, fields: Fields = [:]) {
        run { try await store.saveEntry(type: entry.type, parent: id, existing: entry, action: action, fields: fields) }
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
            catch is CancellationError { return }
            catch { await load(); if !Task.isCancelled { note = store.message(error) } }
        }
    }

    private func load() async {
        let token = UUID()
        fetchID = token
        loadedID = nil
        let deleted = includeDeleted
        if let saved = await store.cachedDetail(id, deleted: deleted) {
            guard token == fetchID, !Task.isCancelled else { return }
            detail = saved
        }
        do {
            try Task.checkCancellation()
            guard token == fetchID else { return }
            let fresh = try await store.detail(id, deleted: deleted)
            guard token == fetchID, !Task.isCancelled else { return }
            detail = fresh
            note = nil
            await store.rememberDetail(fresh, deleted: deleted)
            guard token == fetchID, !Task.isCancelled else { return }
            loadedID = token
        } catch {
            guard token == fetchID, !Task.isCancelled else { return }
            switch error {
            case ClientError.missing, ClientError.server(404, _, _):
                detail = nil
                if !deleted { await store.forgetDetail(id) }
            case ClientError.server(401, _, _), ClientError.server(403, _, _): detail = nil
            default: break
            }
            note = store.message(error)
        }
    }

    private func more(_ type: EntryType, after: String) {
        guard !loadingMore else { return }
        let token = fetchID
        loadingMore = true
        note = nil
        Task {
            defer { loadingMore = false }
            do { try await appendPages([type: after], token: token) }
            catch { if !Task.isCancelled && token == fetchID { note = store.message(error) } }
        }
    }

    private func loadRemainingPages(_ paging: TopicPaging) async {
        var previous: [EntryType: Set<String>] = [:]
        do {
            while true {
                var cursors: [EntryType: String] = [:]
                for type in paging.categories {
                    if let cursor = detail?[type]?.nextCursor {
                        guard previous[type, default: []].insert(cursor).inserted else { throw ClientError.invalidResponse }
                        cursors[type] = cursor
                    }
                }
                guard !cursors.isEmpty else { return }
                try await appendPages(cursors, token: paging.token)
            }
        } catch { if !Task.isCancelled && paging.token == fetchID { note = store.message(error) } }
    }

    private func appendPages(_ cursors: [EntryType: String], token: UUID) async throws {
        try Task.checkCancellation()
        guard token == fetchID else { throw CancellationError() }
        let categories = EntryType.allCases.filter { cursors[$0] != nil }
        let deleted = includeDeleted
        let next = try await store.detail(id, deleted: deleted, categories: categories, after: cursors)
        try Task.checkCancellation()
        guard token == fetchID else { throw CancellationError() }
        for (type, after) in cursors {
            guard var current = detail?[type], current.nextCursor == after else { continue }
            guard let page = next[type], page.nextCursor != after else { throw ClientError.invalidResponse }
            let known = Set(current.items.map(\.id))
            current.items += page.items.filter { !known.contains($0.id) }
            current.nextCursor = page.nextCursor
            detail?[type] = current
        }
        if let detail { await store.rememberDetail(detail, deleted: deleted) }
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
