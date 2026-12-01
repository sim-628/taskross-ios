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

private struct RoundIcon: View {
    let symbol: String
    let diameter: CGFloat

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: diameter * 0.40, weight: .medium))
            .frame(width: diameter, height: diameter)
            .glass(Circle())
            .contentShape(Circle())
    }
}

private enum LibrarySheet: String, Identifiable {
    case account, groups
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
    @State private var sheet: LibrarySheet?
    @State private var searching = false
    @FocusState private var searchFocus: Bool
    @State private var discard: Topic?
    @State private var edit: Topic?
    var windowTop: CGFloat? = nil
    let open: (String) -> Void

    private var pinned: [Topic] {
        guard store.query.isEmpty && store.filter != .deleted else { return [] }
        return store.pins.compactMap { id in store.topics.first { $0.id == id } }
    }

    private var dateGroups: [Date: [Topic]] {
        let pinnedIDs = Set(pinned.map(\.id))
        let calendar = Calendar.current
        let topics = store.topics.filter { !pinnedIDs.contains($0.id) }
        return Dictionary(grouping: topics) { topic in
            calendar.startOfDay(for: store.filter == .deleted ? topic.deletedAt ?? topic.lastActivityAt : topic.lastActivityAt)
        }
    }

    var body: some View {
        GeometryReader { viewport in
            let toolbarHeight = windowTop.map { max(0, viewport.frame(in: .global).minY - $0) } ?? 0
            taskList(topMargin: max(0, 55 - toolbarHeight))
        }
            .overlay(alignment: .topTrailing) {
                if windowTop == nil { options.padding(.trailing, 16).padding(.top, 1) }
            }
            .overlay(alignment: .bottom) { searchControls.padding(.horizontal, 26).padding(.bottom, 6) }
            .overlay(alignment: .bottom) {
                if let notice = store.notice {
                    Button { Task { await reloadAll() } } label: {
                        Label(notice, systemImage: "arrow.clockwise").font(.maco(.footnote)).padding(10).glass(Capsule())
                    }.padding(.horizontal, 16).padding(.bottom, 78)
                }
            }
            .toolbar(windowTop == nil ? .hidden : .visible, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                if windowTop != nil { ToolbarItem(placement: .topBarTrailing) { options } }
            }
            .task(id: QueryKey(scope: store.scope, query: store.query, filter: store.filter, revision: store.revision)) {
                if !store.query.isEmpty { do { try await Task.sleep(for: .milliseconds(220)) } catch { return } }
                await store.reload()
            }
            .task(id: store.scope) { do { try await store.loadGroups() } catch { if !Task.isCancelled { store.notice = store.message(error) } } }
            .sheet(item: $sheet) { active in
                switch active {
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

    private func taskList(topMargin: CGFloat) -> some View {
        List {
            if !store.query.isEmpty {
                taskRows(store.topics)
            } else {
                taskRows(pinned, pinned: true)
                let days = dateGroups
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    Section {
                        taskRows(days[day, default: []])
                    } header: {
                        Text(dateLabel(day)).font(.maco(.headline, size: 16).weight(.semibold))
                            .foregroundStyle(Color(uiColor: .tertiaryLabel))
                            .textCase(nil).accessibilityAddTraits(.isHeader)
                    }
                    .listSectionSeparator(.hidden)
                }
            }
            if store.cursor != nil {
                Button("更多主题") { Task { await store.reload(more: true) } }
                    .disabled(store.loading).frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.top, topMargin, for: .scrollContent)
        .contentMargins(.bottom, 80, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, 92)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .refreshable { await reloadAll() }
        .overlay {
            if store.topics.isEmpty {
                if store.loading { ProgressView() }
                else if store.notice == nil {
                    let empty = searching ? "没有找到主题" : (store.filter == .deleted ? "没有已删除的主题" : "还没有主题")
                    ContentUnavailableView(empty, systemImage: searching ? "magnifyingglass" : "rectangle.stack")
                }
            }
        }
    }

    private func dateLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private var options: some View {
        Menu {
            Button {
                if store.account == nil { store.showLogin() } else { sheet = .account }
            } label: { Label(store.account == nil ? "登录" : "账号", systemImage: "person.crop.circle") }
            Section {
                Button { store.filter = .all } label: { Label("全部主题", systemImage: "rectangle.stack") }
                Button { sheet = .groups } label: { Label("分组", systemImage: "folder") }
                Button { store.filter = .deleted } label: { Label("最近删除", systemImage: "trash") }
            }
        } label: {
            if #available(iOS 26, *), windowTop != nil {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: 17, weight: .medium))
            } else {
                RoundIcon(symbol: "line.3.horizontal.decrease", diameter: 44)
            }
        }
        .accessibilityLabel("显示选项").accessibilityIdentifier("library.options")
    }

    private var searchControls: some View {
        @Bindable var state = store
        return HStack(spacing: 10) {
            if searching {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索主题", text: $state.query).focused($searchFocus).submitLabel(.search)
                        .onSubmit { searchFocus = false }.accessibilityIdentifier("library.searchField")
                    if !store.query.isEmpty {
                        Button { store.query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.accessibilityLabel("清除")
                    }
                }.padding(.horizontal, 17).frame(minHeight: 51).glass(Capsule())
                Button {
                    searchFocus = false; searching = false; store.query = ""
                } label: { RoundIcon(symbol: "xmark", diameter: 49) }.accessibilityLabel("关闭搜索")
            } else {
                Button { searching = true; searchFocus = true } label: { RoundIcon(symbol: "magnifyingglass", diameter: 60) }
                    .accessibilityLabel("搜索").accessibilityIdentifier("library.search")
                Spacer()
            }
        }.buttonStyle(.plain)
    }

    private func taskRows(_ topics: [Topic], pinned: Bool = false) -> some View {
        ForEach(Array(topics.enumerated()), id: \.element.id) { index, topic in
            row(topic, pinned: pinned, divider: index < topics.count - 1)
        }
    }

    private func row(_ topic: Topic, pinned: Bool, divider: Bool) -> some View {
        let snippet = (store.query.isEmpty ? topic.description.optionalText : store.snippets[topic.id]) ?? topic.description
        return Button { open(topic.id) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true) }
                    Text(topic.title).font(.maco(.body, size: 17).weight(.semibold)).foregroundStyle(.primary)
                }
                if !snippet.isEmpty {
                    Text(snippet).font(.maco(.subheadline, size: 15)).foregroundStyle(.secondary).lineLimit(2).lineSpacing(2)
                }
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(topic.title).accessibilityIdentifier("topic.\(topic.id)")
        .overlay(alignment: .bottom) {
            if divider { Divider().accessibilityHidden(true).allowsHitTesting(false) }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color(uiColor: .systemBackground))
        .contextMenu {
            if topic.deletedAt == nil {
                Button { store.pin(topic.id) } label: {
                    Label(store.pins.contains(topic.id) ? "取消置顶" : "置顶", systemImage: "pin")
                }
                Button { edit = topic } label: { Label("编辑主题", systemImage: "pencil") }
                Button(role: .destructive) { discard = topic } label: { Label("删除", systemImage: "trash") }
            } else {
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
