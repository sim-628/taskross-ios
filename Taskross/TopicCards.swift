import SwiftUI

struct TaskDescriptionPreview: View {
    private struct MoreButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }

    let text: String
    let showMore: () -> Void
    @State private var collapsedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        description.lineLimit(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { collapsedHeight = $0 }
            .background(alignment: .topLeading) {
                description.fixedSize(horizontal: false, vertical: true).hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomTrailing) {
                if fullHeight > collapsedHeight + 1 {
                    Button(action: showMore) {
                        Text("… More").foregroundStyle(.secondary)
                            .padding(.leading, 24)
                            .background {
                                let background = Color(uiColor: .systemBackground)
                                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: background, location: 0.25),
                                                       .init(color: background, location: 1)], startPoint: .leading, endPoint: .trailing)
                            }
                    }.buttonStyle(MoreButtonStyle()).accessibilityLabel("Read full task description")
                }
            }
    }

    private var description: some View { Text(text).font(.maco(.body)).lineSpacing(2) }
}

struct TaskAvatars: View {
    let user: Account?
    let threads: [Entry]
    let hasMore: Bool
    let showChats: () -> Void

    private var agents: [ThreadRecord] {
        var order: [String] = []
        var preferred: [String: ThreadRecord] = [:]
        for thread in threads.compactMap(\.thread) {
            guard let id = thread.agentId else { continue }
            if preferred[id] == nil { order.append(id) }
            if preferred[id]?.agentAvatar?.webURL == nil { preferred[id] = thread }
        }
        return order.compactMap { preferred[$0] }
    }

    var body: some View {
        let agents = agents
        let extra = agents.count - 2
        HStack(spacing: -6) {
            AvatarImage(urls: [user?.image?.webURL].compactMap { $0 }, diameter: 28) {
                Image("TaskUserAvatar").resizable().scaledToFit().frame(width: 16, height: 16)
                    .frame(width: 28, height: 28).background(Color("FileCardSurface"), in: Circle())
            }
            .overlay { Circle().strokeBorder(Color("FileCardBorder"), lineWidth: 0.5) }
            .accessibilityLabel(user?.name ?? "User").zIndex(4)
            ForEach(Array(agents.prefix(2).enumerated()), id: \.element.agentId) { index, thread in
                ThreadAvatar(thread: thread, diameter: 28)
                    .overlay { Circle().strokeBorder(Color("FileCardBorder"), lineWidth: 0.5) }
                    .accessibilityLabel(thread.agentName?.optionalText ?? thread.appName.optionalText ?? "Agent")
                    .zIndex(Double(3 - index))
            }
            if extra > 0 || hasMore {
                Button(action: showChats) {
                    Text(hasMore ? "…" : "+\(extra)").font(.maco(.caption2).weight(.semibold))
                        .frame(width: 28, height: 28).background(Color("FileCardSurface"), in: Circle())
                        .overlay { Circle().strokeBorder(Color("FileCardBorder"), lineWidth: 0.5) }
                }.buttonStyle(.plain).accessibilityLabel("Show all chats")
            }
        }
    }
}

struct ActionCard: View {
    let event: EventRecord

    var body: some View {
        let time = event.displayTime
        HStack(spacing: 12) {
            Image(systemName: event.symbol)
                .font(.system(size: 19, weight: .medium)).frame(width: 32, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.eventTitle).font(.maco(.body, size: 17).weight(.medium))
                    .strikethrough(event.eventCompleted && !event.isCalendarEvent)
                if let time { Text(time).font(.maco(.subheadline, size: 15)).foregroundStyle(Color("FileCardSecondary")) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Color("FileCardTitle"))
        .padding(.leading, 20).padding(.trailing, 12).padding(.vertical, time == nil ? 5 : 14)
        .frame(minHeight: time == nil ? 50 : 72)
        .taskCardSurface(Color("ActionCardSurface"))
        .accessibilityElement(children: .ignore).accessibilityLabel(event.eventTitle)
        .accessibilityValue([time, event.isCalendarEvent ? nil : (event.eventCompleted ? "已完成" : "未完成")].compactMap { $0 }.joined(separator: ", "))
    }
}

extension EventRecord {
    var isCalendarEvent: Bool { eventStartTime != nil && eventEndTime != nil }

    var symbol: String {
        if isCalendarEvent { return "calendar" }
        return eventCompleted ? "circle.circle.fill" : "circle"
    }

    var displayTime: String? {
        guard let start = eventStartTime.flatMap(Wire.parseInstant) else { return nil }
        let zone = eventTimeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.setLocalizedDateFormatFromTemplate("jm")
        let startClock = formatter.string(from: start)
        let endClock = eventEndTime.flatMap(Wire.parseInstant).map { formatter.string(from: $0) }
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        let startDay = formatter.string(from: start)
        if let end = eventEndTime.flatMap(Wire.parseInstant), let endClock {
            let endDay = formatter.string(from: end)
            var calendar = Calendar.current
            calendar.timeZone = zone
            if calendar.isDate(start, inSameDayAs: end) { return "\(startClock)–\(endClock), \(startDay)" }
            return "\(startClock), \(startDay) – \(endClock), \(endDay)"
        }
        return "\(startClock), \(startDay)"
    }
}

struct ThreadCard: View {
    @Environment(LibraryStore.self) private var store
    let thread: ThreadRecord
    let canOpen: Bool

    var body: some View {
        HStack(spacing: 12) {
            ThreadAvatar(thread: thread, diameter: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(thread.threadTitle).font(.maco(.body, size: 17).weight(.medium)).lineLimit(1)
                if !thread.threadDescription.isEmpty {
                    Text(thread.threadDescription).font(.maco(.subheadline, size: 15))
                        .foregroundStyle(Color("FileCardSecondary")).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if canOpen {
                Image(systemName: "arrow.up.right.square").font(.system(size: 14)).foregroundStyle(.secondary)
                    .frame(width: 20).accessibilityHidden(true)
            }
        }
        .foregroundStyle(Color("FileCardTitle"))
        .padding(.leading, 20).padding(.trailing, 12).padding(.vertical, 14)
        .frame(minHeight: 72)
        .taskCardSurface(AgentAppArtwork.name(for: thread, using: store.agents).localizedCaseInsensitiveContains("Claude")
                         ? Color("ClaudeChatSurface") : Color(uiColor: .systemBackground))
    }
}

private struct ThreadAvatar: View {
    @Environment(LibraryStore.self) private var store
    let thread: ThreadRecord
    let diameter: CGFloat

    var body: some View {
        let profile = thread.agentId.flatMap { store.agents[$0] }
        let artwork = AgentAppArtwork(appName: AgentAppArtwork.name(for: thread, using: store.agents))
        let urls = [thread.agentAvatar?.webURL, profile?.avatarUrl?.webURL].compactMap { $0 }
        AvatarImage(urls: urls, diameter: diameter) {
            Group {
                if let mark = artwork.image {
                    Image(mark).resizable().scaledToFit().frame(width: diameter * 0.63, height: diameter * 0.63)
                } else if let initial = artwork.initial {
                    Text(initial).font(.maco(.caption, size: diameter * 0.48).weight(.semibold))
                } else {
                    Image("TaskUserAvatar").resizable().scaledToFit().frame(width: diameter * 0.57, height: diameter * 0.57)
                }
            }
            .frame(width: diameter, height: diameter)
            .background(artwork.background, in: Circle())
        }
    }
}

struct AgentAppArtwork {
    let image: String?
    let initial: String?
    let background: Color

    private static let marks: [(names: [String], image: String)] = [
        (["codex"], "CodexMark"),
        (["chatgpt", "openai"], "OpenAIMark"),
        (["claude", "anthropic"], "ClaudeMark"),
        (["grok", "xai"], "GrokMark"),
        (["cursor"], "CursorMark"),
        (["gemini"], "GeminiMark"),
        (["opencode"], "OpenCodeMark"),
        (["cline"], "ClineMark"),
        (["copilot"], "CopilotMark"),
        (["vscode", "visualstudiocode"], "VSCodeMark"),
        (["windsurf"], "WindsurfMark")
    ]

    init(appName: String) {
        let name = appName.lowercased().filter { $0.isLetter || $0.isNumber }
        let mark = Self.marks.first { $0.names.contains(where: name.contains) }?.image
        image = mark
        background = Color(mark == "ClaudeMark" ? "ClaudeChatSurface" : "FileCardSurface")
        initial = appName.optionalText?.first.map { String($0).uppercased() }
    }

    static func name(for thread: ThreadRecord, using profiles: [String: AgentProfile]) -> String {
        thread.agentId.flatMap { profiles[$0]?.appName.optionalText } ?? thread.appName
    }
}

@MainActor
private struct AvatarImage<Placeholder: View>: View {
    private static var images: NSCache<NSURL, UIImage> { AvatarImages.shared }
    let urls: [URL]
    let diameter: CGFloat
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { placeholder() }
        }
        .frame(width: diameter, height: diameter).clipShape(Circle())
        .task(id: urls) {
            image = nil
            var seen: Set<URL> = []
            for url in urls where seen.insert(url).inserted {
                guard !Task.isCancelled else { return }
                if let cached = Self.images.object(forKey: url as NSURL) { image = cached; return }
                guard let bytes = try? await PublicWeb.imageData(for: url, limit: 2 * 1024 * 1024),
                      let resolved = UIImage(data: bytes), !Task.isCancelled else { continue }
                Self.images.setObject(resolved, forKey: url as NSURL)
                image = resolved
                return
            }
        }
    }
}

@MainActor
private enum AvatarImages {
    static let shared: NSCache<NSURL, UIImage> = {
        let images = NSCache<NSURL, UIImage>()
        images.countLimit = 100
        return images
    }()
}

struct TaskInformationSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            ScrollView {
                content().frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26, *) {
                        Button(role: .close) { dismiss() }
                            .accessibilityIdentifier("information.close")
                    } else {
                        Button { dismiss() } label: { Label("Close", systemImage: "xmark").labelStyle(.iconOnly) }
                            .accessibilityIdentifier("information.close")
                    }
                }
            }
        }
        .presentationBackground(Color(uiColor: .systemBackground))
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(height), .large])
    }
}
