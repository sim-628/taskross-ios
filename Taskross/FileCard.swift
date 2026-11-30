import SwiftUI
import UniformTypeIdentifiers

enum FileCardKind: CaseIterable {
    case document, spreadsheet, presentation, text, audio, archive, code, pdf, calendar, contacts, other

    init(entry: Entry) {
        let type = entry.mimeType.flatMap { UTType(mimeType: $0) }
        let fileName = (entry.name ?? entry.title ?? "") as NSString
        let extensions = [fileName.pathExtension, entry.url.flatMap(URL.init(string:))?.pathExtension,
                          type?.preferredFilenameExtension].compactMap { $0 }.filter { !$0.isEmpty }
        if let known = extensions.lazy.compactMap(Self.kind(forExtension:)).first { self = known }
        else if type?.conforms(to: .audio) == true { self = .audio }
        else if type?.conforms(to: .sourceCode) == true { self = .code }
        else if type?.conforms(to: .archive) == true { self = .archive }
        else if type?.conforms(to: .plainText) == true { self = .text }
        else { self = entry.kind == "link" && extensions.isEmpty ? .document : .other }
    }

    private static func kind(forExtension value: String) -> Self? {
        switch value.lowercased() {
        case "pdf": .pdf
        case "doc", "docx", "odt", "rtf", "pages", "html", "htm": .document
        case "xls", "xlsx", "xlsm", "ods", "numbers", "csv", "tsv": .spreadsheet
        case "ppt", "pptx", "odp", "key": .presentation
        case "txt", "md", "markdown", "log": .text
        case "mp3", "wav", "m4a", "aac", "aiff", "flac", "ogg": .audio
        case "zip", "gz", "tgz", "tar", "bz2", "xz", "7z", "rar": .archive
        case "json", "yaml", "yml", "xml", "js", "jsx", "ts", "tsx", "py", "swift", "css", "sql", "sh", "c", "cpp", "java": .code
        case "ics", "ical", "ifb": .calendar
        case "vcf", "vcard": .contacts
        default: nil
        }
    }
}

struct FileCard: View {
    let entry: Entry
    @ScaledMetric(relativeTo: .subheadline) private var titleHeight: CGFloat = 21
    @ScaledMetric(relativeTo: .footnote) private var captionHeight: CGFloat = 18

    private var caption: String {
        let url = entry.url.flatMap(URL.init(string:)) ?? entry.source?.webURL
        let host = url?.host()?.replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression)
        let provider: String?
        switch host?.lowercased() {
        case "drive.google.com", "docs.google.com": provider = "Google Drive"
        case "onedrive.live.com", "1drv.ms": provider = "OneDrive"
        default: provider = host
        }
        let size = entry.sizeBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let metadata = [provider, size].compactMap { $0 }.joined(separator: " · ")
        if !metadata.isEmpty { return metadata }
        if let description = entry.description, !description.isEmpty { return description }
        return entry.mimeType.flatMap { UTType(mimeType: $0)?.localizedDescription } ?? "文件"
    }

    var body: some View {
        HStack(spacing: 12) {
            FilePaperIcon(kind: FileCardKind(entry: entry)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.headline)
                    .font(.maco(.subheadline, size: 14)).foregroundStyle(Color("FileCardTitle"))
                    .frame(minHeight: titleHeight, alignment: .leading)
                Text(caption)
                    .font(.maco(.footnote)).foregroundStyle(Color("FileCardSecondary"))
                    .frame(minHeight: captionHeight, alignment: .leading)
            }
            .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 20).padding(.trailing, 12).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .background(Color("FileCardSurface"), in: .rect(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Color("FileCardBorder"), lineWidth: 0.5) }
        .contentShape(.rect(cornerRadius: 24))
        .accessibilityElement(children: .ignore).accessibilityLabel(entry.headline).accessibilityValue(caption)
    }
}

private struct FilePaperIcon: View {
    let kind: FileCardKind

    var body: some View {
        Group {
            if kind == .contacts {
                Image("FileContacts").resizable()
            } else {
                ZStack(alignment: .topLeading) {
                    (kind == .pdf ? Color("FilePDFTile") : Color("FilePaperSurface"))
                    Canvas { context, _ in draw(in: context) }
                    if kind == .code {
                        Image("FileCodeMark").resizable().frame(width: 18, height: 18).offset(x: 8.5, y: 5)
                    } else if kind == .other {
                        Text("?").font(.maco(.title3)).foregroundStyle(Color("FilePaperMark"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .clipShape(.rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color("FileCardBorder"), lineWidth: 0.5) }
            }
        }
        .frame(width: 32, height: 40)
    }

    private func draw(in context: GraphicsContext) {
        let mark = Color("FilePaperMark")
        func shape(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ color: Color) {
            context.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius), with: .color(color))
        }
        func line(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat) { shape(x, y, width, 3, 1.5, mark) }
        func stripe(_ name: String) { shape(0, 28, 32, 12, 0, Color(name)) }
        switch kind {
        case .document:
            line(4, 6, 24); line(4, 12.5, 24); line(4, 19, 10)
            stripe("FileDocumentBlue")
        case .spreadsheet:
            let rule = Color("FileCardBorder")
            for x in [10.5, 21.0] { shape(x, 0, 0.4, 28, 0, rule) }
            for y in [7.0, 14, 21, 27.5] { shape(0, y, 32, 0.4, 0, rule) }
            stripe("FileSheetGreen")
        case .presentation:
            line(4, 6, 24); line(4, 13, 12)
            stripe("FileSlidesOrange")
        case .text:
            line(4, 6, 10); line(4, 13, 24); line(4, 20, 24); line(4, 27, 12)
        case .audio:
            shape(7.5, 12, 3.5, 16, 1.75, mark)
            shape(14.25, 8, 3.5, 24, 1.75, mark)
            shape(21, 12, 3.5, 16, 1.75, mark)
        case .archive:
            for index in 0..<5 { line(index.isMultiple(of: 2) ? 14 : 10, CGFloat(5 + 5 * index), 8) }
            context.stroke(Path(roundedRect: CGRect(x: 13.5, y: 30.5, width: 5, height: 5), cornerRadius: 1),
                           with: .color(mark), lineWidth: 1)
        case .code:
            line(7, 25, 21); line(4, 32, 10)
        case .pdf:
            for (index, width) in [24, 18, 12].enumerated() {
                shape(4, CGFloat(6 * index) + 6.5, CGFloat(width), 3, 1.5, Color("FilePDFMark"))
            }
            stripe("FilePDFRed")
        case .calendar:
            shape(0, 0, 32, 8, 0, Color("FilePDFRed"))
            for x in [8.0, 22] { shape(x, 3, 2, 3, 1, Color("FilePaperSurface")) }
            for x in [7.0, 14, 21] {
                for y in [14.0, 20, 26] { shape(x, y, 3.5, 3.5, 0.7, mark) }
            }
        case .contacts, .other: break
        }
    }
}
