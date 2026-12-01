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
    @ViewBuilder let content: (TopicTab) -> Content

    var body: some View {
        if #available(iOS 26, *) {
            TabView(selection: $selection) {
                ForEach(TopicTab.sections, id: \.self) { tab in
                    Tab(value: tab) {
                        content(tab)
                    } label: {
                        Label { Text(tab.rawValue).font(.maco(.caption2)) } icon: { icon(tab) }
                    }
                }
                Tab(value: TopicTab.search, role: .search) {
                    content(.search)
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
