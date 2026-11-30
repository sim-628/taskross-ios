import SwiftUI

enum TopicTab: String {
    case task = "Task"
    case chats = "Chats"
    case files = "Files"
    case search = "搜索"
    static let sections: [Self] = [.task, .chats, .files]

    func symbol(selected: Bool = false) -> String {
        switch self {
        case .task:
            guard selected else { return "circle" }
            if #available(iOS 18, *) { return "inset.filled.circle" }
            return "circle.inset.filled"
        case .chats: return selected ? "person.fill" : "person"
        case .files:
            if #available(iOS 18, *) { return selected ? "document.fill" : "document" }
            return selected ? "doc.fill" : "doc"
        case .search: return "magnifyingglass"
        }
    }
}

struct TopicTabs<Content: View>: View {
    @Binding var selection: TopicTab
    @Binding var query: String
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: (TopicTab) -> Content

    var body: some View {
        if #available(iOS 26, *) {
            TabView(selection: $selection) {
                ForEach(TopicTab.sections, id: \.self) { tab in
                    Tab(value: tab) {
                        page(tab)
                    } label: {
                        Label { Text(tab.rawValue).font(.maco(.caption2)) } icon: { icon(tab) }
                    }
                }
                Tab(value: TopicTab.search, role: .search) {
                    page(.search)
                        .searchable(text: $query, prompt: "搜索当前任务")
                } label: {
                    Label { Text("搜索") } icon: { icon(.search) }
                }
            }
            .tabViewStyle(.tabBarOnly)
            .tabViewSearchActivation(.searchTabSelection)
        } else {
            content(selection)
                .toolbar {
                    ToolbarItemGroup(placement: .bottomBar) {
                        ForEach(TopicTab.sections, id: \.self) { tab in
                            Button { selection = tab } label: {
                                VStack(spacing: 2) {
                                    icon(tab)
                                    Text(tab.rawValue).font(.maco(.caption2))
                                }
                                .frame(minWidth: 52, minHeight: 44)
                            }
                            .foregroundStyle(selection == tab ? Color.black : .primary)
                            .background { if selection == tab { Capsule().fill(Color(white: 0.9)) } }
                            .accessibilityAddTraits(selection == tab ? .isSelected : [])
                        }
                    }
                    ToolbarItem(placement: .bottomBar) { Spacer() }
                    ToolbarItem(placement: .bottomBar) {
                        Button { selection = .search } label: {
                            Label { Text("搜索") } icon: { icon(.search) }
                        }
                            .accessibilityAddTraits(selection == .search ? .isSelected : [])
                    }
                }
                .toolbar(.visible, for: .bottomBar)
        }
    }

    private func page(_ tab: TopicTab) -> some View {
        content(tab)
            .overlay {
                if scheme == .dark {
                    VStack(spacing: 0) {
                        Spacer()
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: Color(white: 0.8), location: 0.43),
                                               .init(color: Color(white: 0.8), location: 0.70),
                                               .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 104)
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    private func icon(_ tab: TopicTab) -> Image {
        let name = tab.symbol(selected: selection == tab)
        let configuration = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium, scale: .medium)
        guard let image = UIImage(systemName: name, withConfiguration: configuration) else { return Image(systemName: name) }
        return Image(uiImage: image).renderingMode(.template)
    }
}

struct TopicSearchField: View {
    @Binding var query: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索当前任务", text: $query)
                .font(.maco(.body)).focused($focused).submitLabel(.search)
                .onSubmit { focused = false }.accessibilityIdentifier("topic.searchField")
            if !query.isEmpty {
                Button { query = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.accessibilityLabel("清除")
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 44).glass(Capsule(), interactive: false)
        .padding(.horizontal, 20).padding(.vertical, 6)
        .onAppear { focused = true }
    }
}

struct TopicChatSource: Identifiable {
    let id: String
    let title: String
    let url: URL?
}

extension TopicDetail {
    func chatSources(deleted: Bool) -> [TopicChatSource] {
        var seen = Set<String>()
        var sources: [TopicChatSource] = []
        for type in EntryType.allCases {
            for entry in self[type]?.items ?? [] where (entry.deletedAt != nil) == deleted {
                guard let source = entry.source, source.system == "agent_session" else { continue }
                let url = source.webURL
                let key = url?.absoluteString ?? source.externalId
                guard seen.insert(key).inserted else { continue }
                sources.append(TopicChatSource(id: key, title: entry.title ?? entry.name ?? source.externalId, url: url))
            }
        }
        return sources
    }
}

extension Entry {
    func matches(_ query: String) -> Bool {
        let fields = [title, body, name, description, location, url, source?.externalId,
                      due?.date, due?.at, time?.startDate, time?.startsAt].compactMap { $0 }
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            fields.contains { $0.localizedStandardContains(String(term)) }
        }
    }
}
