import LinkPresentation
import SwiftUI

private final class PublicWebRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum PublicWeb {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration, delegate: PublicWebRedirects(), delegateQueue: nil)
    }()

    static func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpShouldHandleCookies = false
        return request
    }

    static func imageData(for url: URL, limit: Int = 12 * 1024 * 1024) async throws -> Data {
        guard url.scheme == "https", url.user == nil, url.password == nil else { throw ClientError.invalidLink }
        let (data, response) = try await session.data(for: request(for: url))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= limit else { throw ClientError.invalidResponse }
        return data
    }
}

struct LinkPalette: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    var color: Color { Color(red: red, green: green, blue: blue) }

    var usesDarkText: Bool {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance >= 0.179
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init?(css: String) {
        let value = css.trimmed.lowercased()
        switch value {
        case "black": self.init(red: 0, green: 0, blue: 0)
        case "white": self.init(red: 1, green: 1, blue: 1)
        case _ where value.hasPrefix("#"):
            let hex = String(value.dropFirst())
            let expanded = hex.count == 3 || hex.count == 4 ? hex.map { "\($0)\($0)" }.joined() : hex
            guard [6, 8].contains(expanded.count), let number = UInt32(expanded, radix: 16) else { return nil }
            if expanded.count == 8 && number & 0xff != 0xff { return nil }
            let rgb = expanded.count == 8 ? number >> 8 : number
            self.init(red: Double((rgb >> 16) & 0xff) / 255, green: Double((rgb >> 8) & 0xff) / 255, blue: Double(rgb & 0xff) / 255)
        case _ where value.hasPrefix("rgb(") && value.hasSuffix(")"):
            let pieces = value.dropFirst(4).dropLast().split { $0 == "," || $0.isWhitespace }
            guard pieces.count == 3 else { return nil }
            let channels = pieces.compactMap { part -> Double? in
                if part.hasSuffix("%"), let value = Double(part.dropLast()), (0...100).contains(value) { return value / 100 }
                guard let value = Double(part), (0...255).contains(value) else { return nil }
                return value / 255
            }
            guard channels.count == 3 else { return nil }
            self.init(red: channels[0], green: channels[1], blue: channels[2])
        default: return nil
        }
    }

    init?(image: CGImage) {
        guard let edge = image.cropping(to: CGRect(x: 0, y: image.height * 3 / 4, width: image.width, height: max(1, image.height / 4))) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let read = pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(edge, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard read, pixel[3] > 0 else { return nil }
        self.init(red: Double(pixel[0]) / Double(pixel[3]), green: Double(pixel[1]) / Double(pixel[3]), blue: Double(pixel[2]) / Double(pixel[3]))
    }
}

struct LinkPageStyle {
    var light: LinkPalette?
    var dark: LinkPalette?
    var shared: LinkPalette?
    var background: LinkPalette?
    var icon: URL?

    init(html: String, base: URL) {
        let tags = Self.matches(#"(?is)<(meta|link|body)\b[^>]*>"#, in: html)
        for tag in tags {
            var attributes: [String: String] = [:]
            for match in Self.matches(#"([a-zA-Z_:-][\w:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#, in: tag[0]) {
                attributes[match[1].lowercased()] = match[2...4].first { !$0.isEmpty } ?? ""
            }
            if tag[1].lowercased() == "meta", attributes["name"]?.lowercased() == "theme-color",
               let color = attributes["content"].flatMap(LinkPalette.init(css:)) {
                let media = attributes["media"]?.lowercased() ?? ""
                if media.contains("prefers-color-scheme"), media.contains("dark") { dark = dark ?? color }
                else if media.contains("prefers-color-scheme"), media.contains("light") { light = light ?? color }
                else if media.isEmpty { shared = shared ?? color }
            }
            if tag[1].lowercased() == "body", let style = attributes["style"],
               let value = Self.matches(#"(?i)(?:^|;)\s*background(?:-color)?\s*:\s*([^;]+)"#, in: style).last?[1],
               let color = LinkPalette(css: value) { background = color }
            if tag[1].lowercased() == "link", icon == nil, let rel = attributes["rel"]?.lowercased(),
               rel.split(whereSeparator: \.isWhitespace).contains(where: { ["icon", "apple-touch-icon", "apple-touch-icon-precomposed"].contains($0) }),
               let link = attributes["href"], let url = URL(string: link, relativeTo: base)?.absoluteURL, url.scheme == "https" {
                icon = url
            }
        }
    }

    func color(for scheme: ColorScheme) -> LinkPalette? {
        (scheme == .dark ? dark : light) ?? background ?? shared
    }

    static func read(_ url: URL) async -> LinkPageStyle? {
        do {
            let (bytes, response) = try await PublicWeb.session.bytes(for: PublicWeb.request(for: url))
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  ["text/html", "application/xhtml+xml"].contains(http.mimeType) else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 96 * 1024 { break }
            }
            return LinkPageStyle(html: String(decoding: data, as: UTF8.self), base: http.url ?? url)
        } catch { return nil }
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }
}

@MainActor
private final class LinkPreview {
    let title: String?
    let icon: UIImage?
    let style: LinkPageStyle?
    let artColor: LinkPalette?

    init(title: String?, icon: UIImage?, style: LinkPageStyle?, artColor: LinkPalette?) {
        self.title = title
        self.icon = icon
        self.style = style
        self.artColor = artColor
    }

    func color(for scheme: ColorScheme) -> LinkPalette? {
        style?.color(for: scheme) ?? artColor
    }
}

@MainActor
private final class LinkPreviewCache {
    static let shared = LinkPreviewCache()
    private let cache = NSCache<NSURL, LinkPreview>()
    private var loading: [URL: Task<LinkPreview, Never>] = [:]

    private init() { cache.countLimit = 150 }

    func preview(for url: URL) async -> LinkPreview? {
        guard url.scheme == "https", !TaskrossAPI.isAPIURL(url) else { return nil }
        if let result = cache.object(forKey: url as NSURL) { return result }
        if let task = loading[url] { return await task.value }
        let task = Task { await fetch(url) }
        loading[url] = task
        let result = await task.value
        loading[url] = nil
        if result.title != nil || result.icon != nil || result.style != nil { cache.setObject(result, forKey: url as NSURL) }
        return result
    }

    private func fetch(_ url: URL) async -> LinkPreview {
        async let pageStyle = LinkPageStyle.read(url)
        let provider = LPMetadataProvider()
        provider.timeout = 8
        let metadata = try? await provider.startFetchingMetadata(for: PublicWeb.request(for: url))
        async let actualIcon = image(from: metadata?.iconProvider)
        let style = await pageStyle
        var icon = await actualIcon
        if icon == nil {
            let favicon = URL(string: "/favicon.ico", relativeTo: metadata?.url ?? url)?.absoluteURL
            for candidate in [style?.icon, favicon].compactMap({ $0 }) {
                if let bytes = try? await PublicWeb.imageData(for: candidate, limit: 1024 * 1024),
                   let image = UIImage(data: bytes) {
                    icon = image
                    break
                }
            }
        }
        let artColor: LinkPalette?
        if style?.color(for: .light) == nil || style?.color(for: .dark) == nil,
           let artwork = await image(from: metadata?.imageProvider)?.cgImage {
            artColor = LinkPalette(image: artwork)
        } else { artColor = nil }
        return LinkPreview(title: metadata?.title?.optionalText, icon: icon, style: style, artColor: artColor)
    }

    private func image(from provider: NSItemProvider?) async -> UIImage? {
        guard let provider, provider.canLoadObject(ofClass: UIImage.self) else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadObject(ofClass: UIImage.self) { image, _ in continuation.resume(returning: image as? UIImage) }
        }
    }
}

struct LinkCard: View {
    let url: URL
    var title: String?
    var titleFont: Font = .maco(.body, size: 17).weight(.medium)
    @Environment(\.colorScheme) private var scheme
    @State private var preview: LinkPreview?

    var body: some View {
        let host = url.host() ?? url.absoluteString
        let label = title?.optionalText ?? preview?.title ?? host
        let colors = preview?.color(for: scheme)
        let ink = colors.map { $0.usesDarkText ? Color.black : Color.white }
        HStack(spacing: 12) {
            Group {
                if let icon = preview?.icon {
                    Image(uiImage: icon).resizable().scaledToFit().frame(width: 24, height: 24).clipShape(.rect(cornerRadius: 5))
                } else {
                    Image("WebsiteMark").resizable().scaledToFit().frame(width: 19, height: 19)
                }
            }
            .frame(width: 32, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(titleFont)
                if label != host {
                    Text(host).font(.maco(.subheadline, size: 15))
                        .foregroundStyle(ink ?? Color("FileCardSecondary"))
                }
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(ink ?? Color("FileCardTitle"))
        .padding(.leading, 20).padding(.trailing, 12).padding(.vertical, 14)
        .frame(minHeight: 72)
        .taskCardSurface(colors?.color ?? Color("FileCardSurface"))
        .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(label == host ? "" : host)
        .task(id: url) {
            preview = nil
            let loaded = await LinkPreviewCache.shared.preview(for: url)
            if !Task.isCancelled { preview = loaded }
        }
    }
}

extension View {
    func taskCardSurface(_ color: Color) -> some View {
        background(color, in: .rect(cornerRadius: 24))
            .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Color("FileCardBorder"), lineWidth: 0.5) }
            .contentShape(.rect(cornerRadius: 24))
    }
}
