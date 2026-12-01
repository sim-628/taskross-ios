import SwiftUI
import XCTest
@testable import Taskross

@MainActor
final class FileCardTests: XCTestCase {
    func testFileKindsAndCardLayout() throws {
        let examples: [(String, Int?, FileCardKind)] = [
            ("template.docx", 97_000, .document), ("hotel-booking-analytics-v2.xlsx", 387_000, .spreadsheet),
            ("structured-interview-training.pptx", 3_100_000, .presentation), ("disk-usage-report-20261020.md", 6_000, .text),
            ("bo.mp3", 15_000, .audio), ("tinified.zip", 603_000, .archive),
            ("install.py", 7_100, .code), ("Meeting agenda.pdf", nil, .pdf),
            ("project-review.ics", 4_000, .calendar), ("Olivia Taylor.vcf", 2_000, .contacts),
            ("Attachment.bin", 24_000, .other)
        ]
        let files = examples.map { name, bytes, kind in
            let file = FileRecord(fileName: name, uploadId: "upload", sizeBytes: bytes)
            XCTAssertEqual(FileCardKind(file: file), kind)
            return file
        }
        let unknownName = FileRecord(fileName: "Agenda", uploadId: "up", mimeType: "application/pdf")
        XCTAssertEqual(FileCardKind(file: unknownName), .pdf)
        let explicitFormat = FileRecord(fileName: "Spreadsheet", fileFormat: "xlsx")
        XCTAssertEqual(FileCardKind(file: explicitFormat), .spreadsheet)
        let link = FileRecord(fileName: "Museum", fileUrl: "https://example.org/collection")
        XCTAssertNotNil(link.webpage)

        let grid = Grid(alignment: .topLeading, horizontalSpacing: 24, verticalSpacing: 16) {
            ForEach(0..<6) { row in
                GridRow {
                    ForEach(Array(files.dropFirst(row * 2).prefix(2)), id: \.fileName) { file in
                        FileCard(file: file, title: file.fileName).frame(width: 354)
                    }
                }
            }
        }
        .environment(\.colorScheme, .light).environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: grid)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(image.size.width, 732, accuracy: 0.5)
        XCTAssertEqual(image.size.height, 512, accuracy: 0.5)
        let attachment = XCTAttachment(image: image)
        attachment.name = "Taskross-FileCards"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testWebsitePaletteAndFaviconUsePageMetadata() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/articles/1"))
        let style = LinkPageStyle(html: """
        <meta content="#abc" name="theme-color">
        <meta media="(prefers-color-scheme: dark)" name="theme-color" content="#18212d">
        <link href="../icon.png" rel="icon">
        <body style="background-color: rgb(28 110 210)">
        """, base: url)
        XCTAssertEqual(style.icon?.absoluteString, "https://example.org/icon.png")
        XCTAssertEqual(style.color(for: .light), LinkPalette(css: "#1c6ed2"))
        XCTAssertEqual(style.color(for: .dark), LinkPalette(css: "#18212d"))
        XCTAssertEqual(style.color(for: .dark)?.usesDarkText, false)
        XCTAssertEqual(LinkPalette(css: "#fff")?.usesDarkText, true)
    }
}
