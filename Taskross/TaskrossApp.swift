import GoogleSignIn
import SwiftUI

@main
struct TaskrossApp: App {
    @State private var store: LibraryStore
    private let preferences: UserDefaults
    private let restoreSession: Bool

    init() {
        MacoFont.configureBars()
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["TASKROSS_UI_TEST_LIBRARY"], let id = UUID(uuidString: raw),
           let defaults = UserDefaults(suiteName: "TaskrossUITests.\(id)") {
            let directory = URL.temporaryDirectory.appending(path: "TaskrossUITests/\(id)")
            _store = State(initialValue: LibraryStore(directory: directory, defaults: defaults))
            preferences = defaults
            restoreSession = false
            return
        }
        #endif
        _store = State(initialValue: LibraryStore())
        preferences = .standard
        restoreSession = true
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if store.awaitingSession {
                    if let note = store.sessionNotice {
                        ContentUnavailableView {
                            Label(note, systemImage: "wifi.exclamationmark")
                        } actions: {
                            Button("重新连接") { Task { await store.resume() } }
                            Button("打开本机示例") { store.continueLocally() }
                        }
                    } else { ProgressView() }
                } else if store.needsSignIn {
                    GoogleLoginView()
                } else { LibraryRoot().id(store.scope) }
            }
            .environment(store)
            .font(.maco(.body))
            .tint(.primary)
            #if DEBUG
            .preferredColorScheme(!restoreSession && ProcessInfo.processInfo.environment["TASKROSS_UI_TEST_APPEARANCE"] == "dark" ? .dark : nil)
            #endif
            .defaultAppStorage(preferences)
            .onOpenURL { GIDSignIn.sharedInstance.handle($0) }
            .task { if restoreSession { await store.resume() } }
        }
    }
}

struct LibraryRoot: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(LibraryStore.self) private var store
    @State private var path: [String] = []
    @State private var selection: String?

    var body: some View {
        if sizeClass == .regular {
            NavigationSplitView {
                LibraryView { selection = $0 }
                    .navigationSplitViewColumnWidth(min: 285, ideal: 340, max: 430)
            } detail: {
                if let selection {
                    TopicView(id: selection) { self.selection = nil }.id(selection)
                } else {
                    ContentUnavailableView("选择主题", systemImage: "rectangle.on.rectangle")
                }
            }
            .navigationSplitViewStyle(.balanced)
            .onChange(of: store.topics.first?.id, initial: true) { _, first in
                if selection == nil { selection = first }
            }
        } else {
            GeometryReader { window in
                NavigationStack(path: $path) {
                    LibraryView(windowTop: window.frame(in: .global).minY) { path.append($0) }
                        .navigationDestination(for: String.self) { id in
                            TopicView(id: id) { if !path.isEmpty { path.removeLast() } }
                        }
                }
            }
        }
    }
}
