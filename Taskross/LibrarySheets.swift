import SwiftUI

struct NewTopicView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var matches: [Topic] = []
    @State private var note: String?
    @State private var busy = false
    let open: (String) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("新主题").font(.maco(.largeTitle).weight(.medium))
                    if !matches.isEmpty {
                        Text("已有主题").font(.maco(.subheadline).weight(.medium)).foregroundStyle(.secondary)
                        ForEach(matches) { topic in
                            Button { open(topic.id) } label: {
                                HStack { Text(topic.title); Spacer(); Image(systemName: "arrow.up.left").foregroundStyle(.secondary) }
                            }.buttonStyle(.plain).padding(.vertical, 5)
                        }
                    }
                }.frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity).padding(24)
            }
            .safeAreaInset(edge: .bottom) {
                VStack {
                    if let note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
                    ComposerBar(placeholder: "主题名称", text: $title, busy: busy, autofocus: true, submit: create) { EmptyView() }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("关闭")
                }
            }
        }
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled(busy)
        .task(id: title) {
            let value = title.trimmed
            guard !value.isEmpty, value.count <= 200 else { matches = []; return }
            do {
                try await Task.sleep(for: .milliseconds(230))
                let page = try await store.lookup(value, filter: .all)
                try Task.checkCancellation()
                matches = Array(page.items.prefix(5).map(\.record))
            } catch { if !Task.isCancelled { matches = [] } }
        }
    }

    private func create() {
        let name = title.trimmed
        guard !busy, !name.isEmpty else { return }
        guard name.count <= 200 else { note = "主题名称最多 200 字。"; return }
        busy = true
        note = nil
        let scope = store.scope
        Task {
            defer { busy = false }
            do {
                let page = try await store.lookup(name, filter: .all)
                guard store.scope == scope else { throw ClientError.wrongScope }
                if let existing = page.items.first(where: { $0.record.title.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                    open(existing.record.id)
                    return
                }
                let group: String? = if case .group(let id) = store.filter { id } else { nil }
                let topic = try await store.saveTopic(Topic(title: name, groupId: group), action: .create)
                open(topic.id)
            } catch { note = store.message(error) }
        }
    }
}

struct TopicEditor: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var base: Topic
    @State private var title: String
    @State private var summary: String
    @State private var note: String?
    @State private var busy = false
    @State private var conflict: Topic?

    init(topic: Topic) {
        _base = State(initialValue: topic)
        _title = State(initialValue: topic.title)
        _summary = State(initialValue: topic.summary ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("主题名称", text: $title)
                TextField("简介", text: $summary, axis: .vertical).lineLimit(3...8)
                if let conflict {
                    Section("当前版本") {
                        Text(conflict.title).font(.maco(.headline))
                        if let summary = conflict.summary { Text(summary) }
                        Button("基于此版本继续编辑") { base = conflict; self.conflict = nil; note = nil }
                    }
                }
                if let note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
            }
            .navigationTitle("编辑主题").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(busy || conflict != nil || title.trimmed.isEmpty || title.count > 200 || summary.count > 2000)
                }
            }
        }.interactiveDismissDisabled(busy)
    }

    private func save() {
        var topic = base
        topic.title = title.trimmed
        topic.summary = summary.optionalText
        busy = true
        Task {
            defer { busy = false }
            do { _ = try await store.saveTopic(topic, action: .edit); dismiss() }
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
                            if store.writable { Button("重命名") { editing = group; name = group.name; showingName = true } }
                        }
                }
                if let note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
            }
            .navigationTitle("分组").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if store.writable {
                    ToolbarItem(placement: .primaryAction) {
                        Button { editing = nil; name = ""; showingName = true } label: { Image(systemName: "plus") }.accessibilityLabel("新建分组")
                    }
                }
            }
            .alert(editing == nil ? "新建分组" : "重命名", isPresented: $showingName) {
                TextField("名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let name = name.trimmed
                    guard !name.isEmpty, name.count <= 100 else { note = "名称需为 1 至 100 字。"; return }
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
    @State private var register = false
    @State private var email = ""
    @State private var name = ""
    @State private var password = ""
    @State private var note: String?
    @State private var verifying = false
    @State private var busy = false
    @State private var newSpace = false
    @State private var spaceName = ""

    var body: some View {
        NavigationStack {
            Form {
                if let account = store.account {
                    Section {
                        Text(account.name).font(.maco(.headline))
                        Text(account.email).foregroundStyle(.secondary)
                    }
                    Section("空间") {
                        space("本机示例空间", nil)
                        ForEach(store.workspaces) { space($0.name, $0) }
                        Button("新建空间") { spaceName = ""; newSpace = true }
                        Button("刷新空间") { run { try await store.refreshSpaces() } }
                    }
                    if let workspace = store.workspace {
                        NavigationLink("已授权的连接") { ConnectionsView(workspace: workspace) }
                    }
                    Button("退出登录", role: .destructive) { run { try await store.signOut() } }
                } else {
                    Picker("账号", selection: $register) { Text("登录").tag(false); Text("注册").tag(true) }
                        .pickerStyle(.segmented)
                    if register { TextField("姓名", text: $name).textContentType(.name) }
                    TextField("邮箱", text: $email).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.emailAddress).textContentType(.username)
                    SecureField(register ? "密码（12–128 字符）" : "密码", text: $password)
                        .textContentType(register ? .newPassword : .password)
                    Button(register ? "创建账号" : "登录") { authenticate() }
                        .disabled(email.trimmed.isEmpty || password.isEmpty || (register && (name.trimmed.isEmpty || !(12...128).contains(password.count))))
                    if verifying {
                        Button("重发验证邮件") { run { try await store.api.resend(email: email.trimmed); note = "请查收验证邮件。" } }
                            .disabled(email.trimmed.isEmpty)
                    }
                }
                if let note { Text(note).font(.maco(.footnote)).foregroundStyle(.secondary) }
            }
            .disabled(busy)
            .alert("新建空间", isPresented: $newSpace) {
                TextField("空间名称", text: $spaceName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let value = spaceName.trimmed
                    if !value.isEmpty { run { try await store.createWorkspace(value); dismiss() } }
                }
            }
            .navigationTitle("账号与空间").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if busy { ToolbarItem(placement: .primaryAction) { ProgressView() } }
            }
        }.interactiveDismissDisabled(busy)
    }

    private func space(_ name: String, _ workspace: Workspace?) -> some View {
        Button { store.select(workspace); dismiss() } label: {
            HStack { Text(name); Spacer(); if store.workspace?.id == workspace?.id { Image(systemName: "checkmark") } }
        }.buttonStyle(.plain)
    }

    private func authenticate() {
        run {
            if register {
                try await store.api.signUp(name: name.trimmed, email: email.trimmed, password: password)
                register = false; verifying = true; password = ""; note = "验证邮箱后即可登录。"
            } else {
                do { try await store.signIn(email: email.trimmed, password: password); password = ""; dismiss() }
                catch ClientError.server(let status, let code, let applied) {
                    if code.lowercased() == "email_not_verified" { verifying = true }
                    throw ClientError.server(status, code, applied)
                }
            }
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        note = nil
        Task { defer { busy = false }; do { try await operation() } catch { note = store.message(error) } }
    }
}

private struct ConnectionsView: View {
    @Environment(LibraryStore.self) private var store
    let workspace: Workspace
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
                    } else if connection.userId == store.account?.id || ["owner", "admin"].contains(workspace.role) {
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
        do { connections = try await store.api.connections(workspace: workspace.id); note = nil }
        catch { if !Task.isCancelled { note = store.message(error) } }
    }
}
