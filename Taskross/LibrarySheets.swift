import SwiftUI

struct TopicEditor: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var base: Topic
    @State private var title: String
    @State private var description: String
    @State private var cover: String
    @State private var note: String?
    @State private var busy = false
    @State private var conflict: Topic?

    init(topic: Topic) {
        _base = State(initialValue: topic)
        _title = State(initialValue: topic.title)
        _description = State(initialValue: topic.description)
        _cover = State(initialValue: topic.coverUrl ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("主题名称", text: $title)
                TextField("简介", text: $description, axis: .vertical).lineLimit(3...8)
                TextField("封面图片链接（可选）", text: $cover).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if let conflict {
                    Section("当前版本") {
                        Text(conflict.title).font(.maco(.headline))
                        if !conflict.description.isEmpty { Text(conflict.description) }
                        Button("基于此版本继续编辑") { base = conflict; self.conflict = nil; note = nil }
                    }
                }
                if let note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
            }
            .navigationTitle("编辑主题").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(busy || conflict != nil || !valid)
                }
            }
        }.interactiveDismissDisabled(busy)
    }

    private var valid: Bool {
        let titleValid = title == base.title || (!title.trimmed.isEmpty && title.trimmed.utf16.count <= 200)
        let descriptionValid = description == base.description || (!description.trimmed.isEmpty && description.trimmed.utf16.count <= 8000)
        let coverValid = cover == (base.coverUrl ?? "") || cover.trimmed.isEmpty
            || (cover.trimmed.utf16.count <= 4096 && (try? TaskrossAPI.fileLink(cover)) != nil)
        return titleValid && descriptionValid && coverValid
    }

    private func save() {
        var topic = base
        var patch: Fields = [:]
        if title != base.title { topic.title = title.trimmed; patch["task_title"] = .string(topic.title) }
        if description != base.description {
            topic.description = description.trimmed
            patch["task_description"] = .string(topic.description)
        }
        if cover != (base.coverUrl ?? "") {
            topic.coverUrl = cover.optionalText
            patch["task_cover_url"] = topic.coverUrl.map(JSONValue.string) ?? .null
        }
        busy = true
        Task {
            defer { busy = false }
            do { _ = try await store.saveTopic(topic, action: .edit(patch)); dismiss() }
            catch {
                note = store.message(error)
                if let latest = try? await store.detail(topic.id).task, latest.version != base.version { conflict = latest }
            }
        }
    }
}

struct GroupsView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var editing: TopicGroup?
    @State private var name = ""
    @State private var showingName = false
    @State private var note: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                pick("全部主题", .all)
                pick("未分组", .ungrouped)
                ForEach(store.groups) { group in
                    pick(group.name, .group(group.id), count: group.taskCount)
                        .contextMenu {
                            Button("重命名") { editing = group; name = group.name; showingName = true }
                        }
                }
                if let note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
            }
            .navigationTitle("分组").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { editing = nil; name = ""; showingName = true } label: { Image(systemName: "plus") }.accessibilityLabel("新建分组")
                }
            }
            .alert(editing == nil ? "新建分组" : "重命名", isPresented: $showingName) {
                TextField("名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let name = name.trimmed
                    guard !name.isEmpty, name.utf16.count <= 100 else { note = "名称需为 1 至 100 字。"; return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await store.saveGroup(name: name, existing: editing); note = nil }
                        catch { try? await store.loadGroups(); note = store.message(error) }
                    }
                }
            }
        }
        .task { do { try await store.loadGroups() } catch { if !Task.isCancelled { note = store.message(error) } } }
        .disabled(busy)
    }

    private func pick(_ title: String, _ filter: LibraryFilter, count: Int? = nil) -> some View {
        Button { store.filter = filter; dismiss() } label: {
            HStack {
                Text(title); Spacer()
                if let count { Text("\(count)").foregroundStyle(.secondary) }
                if store.filter == filter { Image(systemName: "checkmark") }
            }
        }.buttonStyle(.plain)
    }
}

struct AccountView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var note: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if let account = store.account {
                    Section {
                        Text(account.name).font(.maco(.headline))
                        Text(account.email).foregroundStyle(.secondary)
                    }
                    NavigationLink("已授权的连接") { ConnectionsView() }
                    Button("退出登录", role: .destructive, action: signOut)
                }
                if let note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
            }
            .disabled(busy)
            .navigationTitle("账号").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if busy { ToolbarItem(placement: .primaryAction) { ProgressView() } }
            }
        }.interactiveDismissDisabled(busy)
    }

    private func signOut() {
        guard !busy else { return }
        busy = true
        note = nil
        Task {
            defer { busy = false }
            do { try await store.signOut(); dismiss() }
            catch { note = store.message(error) }
        }
    }
}

private struct ConnectionsView: View {
    @Environment(LibraryStore.self) private var store
    @State private var connections: [AgentConnection] = []
    @State private var revoke: AgentConnection?
    @State private var busy = false
    @State private var note: String?

    var body: some View {
        List {
            ForEach(connections) { connection in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(connection.displayName)
                        if let date = connection.lastUsedAt {
                            Text(date, format: .dateTime.year().month().day()).font(.maco(.caption)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if connection.status == "revoked" {
                        Text("已撤销").font(.maco(.caption)).foregroundStyle(.secondary)
                    } else {
                        Button("撤销", role: .destructive) { revoke = connection }.buttonStyle(.borderless)
                    }
                }
            }
            if let note { Button(note) { Task { await refresh() } }.font(.maco(.footnote)) }
        }
        .overlay {
            if connections.isEmpty && note == nil {
                if busy { ProgressView() } else { ContentUnavailableView("暂无连接", systemImage: "link") }
            }
        }
        .disabled(busy).navigationTitle("已授权的连接").navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }.refreshable { await refresh() }
        .confirmationDialog("撤销这个连接？", isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } }),
                            titleVisibility: .visible, presenting: revoke) { connection in
            Button("撤销连接", role: .destructive) {
                Task {
                    busy = true
                    do {
                        _ = try await store.api.revoke(connection: connection.id, scope: store.scope)
                        await refresh()
                    } catch { note = store.message(error); busy = false }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func refresh() async {
        busy = true
        defer { busy = false }
        do { connections = try await store.api.connections(); note = nil }
        catch { if !Task.isCancelled { note = store.message(error) } }
    }
}
