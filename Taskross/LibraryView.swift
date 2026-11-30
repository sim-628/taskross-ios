import SwiftUI

extension View {
    @ViewBuilder
    func glass<S: InsettableShape>(_ shape: S, interactive: Bool = true) -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.07), lineWidth: 0.7) }
                .shadow(color: .black.opacity(0.09), radius: 7, y: 3)
        }
    }
}

struct RoundIcon: View {
    let symbol: String
    var diameter: CGFloat = 46
    var dark = false
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: diameter * 0.40, weight: .medium))
            .foregroundStyle(dark ? Color.white : .primary)
            .frame(width: diameter, height: diameter)
            .background {
                if dark {
                    Circle().fill(LinearGradient(colors: [Color(white: 0.035), Color(red: 0.09, green: 0.13, blue: 0.17),
                        Color(red: 0.49, green: 0.57, blue: 0.64)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay { Circle().strokeBorder(.white.opacity(0.26), lineWidth: 1) }
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                } else { Color.clear.glass(Circle()) }
            }
            .contentShape(Circle())
    }
}

struct TopicCard: View {
    let topic: Topic
    let art: String?
    let snippet: String
    let pinned: Bool
    var row = false
    @ScaledMetric(relativeTo: .body) private var height = 228.0
    @Environment(\.colorScheme) private var scheme
    @Environment(LibraryStore.self) private var store
    @State private var thumbnail: CGImage?

    var body: some View {
        let full = art == "PrintFuji" && !row
        Group {
            if row {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        stamp
                        Text(topic.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                        if !snippet.isEmpty { Text(snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if art != nil || thumbnail != nil { photo.frame(width: 66, height: 66).clipShape(.rect(cornerRadius: 16)) }
                }.padding(16)
            } else if full {
                ZStack(alignment: .topLeading) {
                    photo
                    LinearGradient(colors: [.black.opacity(0.58), .black.opacity(0.12), .clear],
                                   startPoint: .top, endPoint: .bottom)
                    heading(light: true).padding(19)
                }.frame(height: height)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    heading(light: false).padding(.horizontal, 19).padding(.top, 20)
                    if art != nil || thumbnail != nil {
                        photo.clipShape(.rect(cornerRadius: 22)).padding(6).padding(.top, 4)
                    } else {
                        if !snippet.isEmpty {
                            Text(snippet).font(.subheadline).foregroundStyle(.secondary)
                                .lineSpacing(2).lineLimit(5).padding(.horizontal, 19).padding(.top, 8)
                        }
                        Spacer(minLength: 14)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).frame(height: height, alignment: .top)
            }
        }
        .background(scheme == .dark ? Color(white: 0.115) : .white)
        .clipShape(.rect(cornerRadius: row ? 24 : 37))
        .overlay { RoundedRectangle(cornerRadius: row ? 24 : 37).strokeBorder(.primary.opacity(0.065), lineWidth: 0.7) }
        .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.043), radius: 5, y: 2)
        .contentShape(.rect(cornerRadius: row ? 24 : 37))
        .task(id: topic.lastActivityAt) {
            let next = await store.thumbnail(for: topic)
            if !Task.isCancelled { thumbnail = next }
        }
    }

    private var stamp: some View {
        HStack(spacing: 4) {
            if pinned { Image(systemName: "pin.fill").font(.caption2) }
            Text(Self.dateText(topic.lastActivityAt)).font(.caption.weight(.medium))
        }.foregroundStyle(.secondary)
    }

    private func heading(light: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            stamp.environment(\.colorScheme, light ? .dark : scheme)
            Text(topic.title)
                .font(.system(.title3, weight: .bold)).tracking(-0.65)
                .foregroundStyle(light ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var photo: some View {
        Color.clear.overlay(alignment: art == "MoonArchive" ? .top : .center) {
            if let art { Image(art).resizable().scaledToFill().accessibilityHidden(true) }
            else if let thumbnail { Image(decorative: thumbnail, scale: 1).resizable().scaledToFill() }
        }.clipped()
    }

    static func dateText(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return date.formatted(.dateTime.month().day())
    }
}

private enum LibrarySheet: String, Identifiable {
    case compose, account, groups
    var id: Self { self }
}

private struct QueryKey: Equatable {
    let scope: String
    let query: String
    let filter: LibraryFilter
    let revision: Int
}

struct LibraryView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("taskross.listLayout") private var list = false
    @State private var sheet: LibrarySheet?
    @State private var searching = false
    @FocusState private var searchFocus: Bool
    @State private var discard: Topic?
    @State private var edit: Topic?
    @State private var pendingOpen: String?
    var sidebar = false
    let open: (String) -> Void

    private var ordered: [Topic] {
        guard store.query.isEmpty && store.filter != .deleted else { return store.topics }
        let pinned = store.pins.compactMap { id in store.topics.first { $0.id == id } }
        return pinned + store.topics.filter { !store.pins.contains($0.id) }
    }
    private var filterTitle: String? {
        switch store.filter {
        case .all: nil
        case .ungrouped: "未分组"
        case .group(let id): store.groups.first { $0.id == id }?.name
        case .deleted: "最近删除"
        }
    }

    var body: some View {
        @Bindable var state = store
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let filterTitle {
                        Text(filterTitle).font(.title.bold()).padding(.top, 10).padding(.bottom, 6)
                    }
                    if ordered.isEmpty {
                        if store.loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 120) }
                        else if store.notice == nil {
                            ContentUnavailableView(searching ? "没有找到主题" : (filterTitle == "最近删除" ? "没有已删除的主题" : "还没有主题"),
                                systemImage: searching ? "magnifyingglass" : "rectangle.stack")
                                .padding(.top, 85)
                        }
                    } else if list || sidebar || typeSize.isAccessibilitySize {
                        LazyVStack(spacing: 10) { ForEach(ordered) { card($0, row: true) } }
                            .padding(.top, filterTitle == nil ? 52 : 0)
                    } else {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(0..<2, id: \.self) { column in
                                LazyVStack(spacing: 16) {
                                    ForEach(Array(ordered.enumerated().filter { $0.offset % 2 == column }.map(\.element))) { card($0) }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.top, column == 0 ? 16 : 68)
                            }
                        }
                    }
                    if store.cursor != nil {
                        Button("更多主题") { Task { await store.reload(more: true) } }
                            .disabled(store.loading).frame(maxWidth: .infinity).padding()
                    }
                }.padding(.horizontal, 15).padding(.bottom, 90)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await reloadAll() }
            if let notice = store.notice {
                VStack { Spacer(); Button { Task { await reloadAll() } } label: {
                    Label(notice, systemImage: "arrow.clockwise").font(.footnote).padding(10).glass(Capsule())
                }.padding(.bottom, 78) }
            }
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                Section(store.workspaceName) {
                    Button { sheet = .account } label: { Label("账号与空间", systemImage: "person.crop.circle") }
                    if !sidebar {
                        Picker("显示方式", selection: $list) {
                            Label("网格", systemImage: "square.grid.2x2").tag(false)
                            Label("列表", systemImage: "list.bullet").tag(true)
                        }
                    }
                }
                Section {
                    Button { store.filter = .all } label: { Label("全部主题", systemImage: "rectangle.stack") }
                    Button { sheet = .groups } label: { Label("分组", systemImage: "folder") }
                    Button { store.filter = .deleted } label: { Label("最近删除", systemImage: "trash") }
                }
            } label: { RoundIcon(symbol: "line.3.horizontal.decrease", diameter: 44) }
            .accessibilityLabel("显示选项").accessibilityIdentifier("library.options")
            .padding(.trailing, 16).padding(.top, 1)
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 10) {
                if searching {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索主题", text: $state.query).focused($searchFocus).submitLabel(.search)
                            .onSubmit { searchFocus = false }.accessibilityIdentifier("library.searchField")
                        if !store.query.isEmpty {
                            Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("清除")
                        }
                    }.padding(.horizontal, 17).frame(minHeight: 51).glass(Capsule())
                    Button {
                        searchFocus = false; searching = false; store.query = ""
                    } label: { RoundIcon(symbol: "xmark", diameter: 49) }.accessibilityLabel("关闭搜索")
                } else {
                    Button { searching = true; searchFocus = true } label: { RoundIcon(symbol: "magnifyingglass", diameter: 58) }
                        .accessibilityLabel("搜索").accessibilityIdentifier("library.search")
                    Spacer()
                    if store.writable && store.filter != .deleted {
                        Button { sheet = .compose } label: { RoundIcon(symbol: "square.and.pencil", diameter: 58, dark: true) }
                            .accessibilityLabel("新建主题").accessibilityIdentifier("library.compose")
                    }
                }
            }.padding(.horizontal, 20).padding(.bottom, 6).buttonStyle(.plain)
        }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: store.needsSignIn, initial: true) { _, needed in
            if needed { sheet = .account; store.needsSignIn = false }
        }
        .task(id: QueryKey(scope: store.scope, query: store.query, filter: store.filter, revision: store.revision)) {
            if !store.query.isEmpty { do { try await Task.sleep(for: .milliseconds(220)) } catch { return } }
            await store.reload()
        }
        .task(id: store.scope) { do { try await store.loadGroups() } catch { if !Task.isCancelled { store.notice = store.message(error) } } }
        .sheet(item: $sheet, onDismiss: {
            if let id = pendingOpen { pendingOpen = nil; open(id) }
        }) { active in
            switch active {
            case .compose: NewTopicView { id in pendingOpen = id; sheet = nil }
            case .account: AccountView()
            case .groups: GroupsView()
            }
        }
        .sheet(item: $edit) { TopicEditor(topic: $0) }
        .confirmationDialog("删除这个主题？", isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }),
                            titleVisibility: .visible, presenting: discard) { item in
            Button("删除主题", role: .destructive) { mutate(item, .delete) }
            Button("取消", role: .cancel) {}
        }
    }

    private func card(_ topic: Topic, row: Bool = false) -> some View {
        Button { open(topic.id) } label: {
            TopicCard(topic: topic, art: store.art(topic.id), snippet: topic.summary ?? store.snippets[topic.id] ?? "",
                      pinned: store.pins.contains(topic.id), row: row)
        }
        .buttonStyle(.plain).accessibilityLabel(topic.title).accessibilityIdentifier("topic.\(topic.id)")
        .contextMenu {
            if topic.deletedAt == nil {
                Button { store.pin(topic.id) } label: {
                    Label(store.pins.contains(topic.id) ? "取消置顶" : "置顶", systemImage: "pin")
                }
                if store.writable {
                    Button { edit = topic } label: { Label("编辑主题", systemImage: "pencil") }
                    Button(role: .destructive) { discard = topic } label: { Label("删除", systemImage: "trash") }
                }
            } else if store.writable {
                Button { mutate(topic, .restore) } label: { Label("恢复主题", systemImage: "arrow.uturn.backward") }
            }
        }
    }

    private func mutate(_ topic: Topic, _ action: LibraryStore.TopicAction) {
        Task { do { _ = try await store.saveTopic(topic, action: action) }
            catch { await store.reload(); store.notice = store.message(error) } }
    }

    private func reloadAll() async {
        await store.reload()
        do { try await store.loadGroups() } catch { if !Task.isCancelled { store.notice = store.message(error) } }
    }
}
