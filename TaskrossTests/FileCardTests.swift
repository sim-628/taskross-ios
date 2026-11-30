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
            var entry = Entry(taskId: "files", name: name, kind: "upload", sizeBytes: bytes)
            if kind == .document { entry.source = .init(system: "drive", externalId: "1", url: "https://drive.google.com") }
            if kind == .presentation { entry.source = .init(system: "drive", externalId: "2", url: "https://onedrive.live.com") }
            if kind == .pdf { entry.description = "PDF document" }
            XCTAssertEqual(FileCardKind(entry: entry), kind)
            return entry
        }
        let unknownName = Entry(taskId: "files", name: "Agenda", kind: "upload", mimeType: "application/pdf")
        XCTAssertEqual(FileCardKind(entry: unknownName), .pdf)
        let link = Entry(taskId: "files", name: "Museum", kind: "link", url: "https://example.org/collection")
        XCTAssertEqual(FileCardKind(entry: link), .document)

        let grid = Grid(alignment: .topLeading, horizontalSpacing: 24, verticalSpacing: 16) {
            ForEach(0..<6) { row in
                GridRow {
                    ForEach(files.dropFirst(row * 2).prefix(2)) { file in
                        FileCard(entry: file).frame(width: 354)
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
}
