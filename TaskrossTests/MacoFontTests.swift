import CoreText
import SwiftUI
import XCTest
@testable import Taskross

@MainActor
final class MacoFontTests: XCTestCase {
    func testBundledFacesAndMixedScriptFallback() throws {
        for name in ["maco-Regular", "maco-Italic"] {
            let font = try XCTUnwrap(UIFont(name: name, size: 17))
            XCTAssertEqual(font.fontName, name)
        }
        let font = MacoFont.native(size: 17, axisWeight: 700) as CTFont
        let runs = "A中" as CFString
        let latin = CTFontCreateForString(font, runs, CFRange(location: 0, length: 1))
        let chinese = CTFontCreateForString(font, runs, CFRange(location: 1, length: 1))
        XCTAssertEqual(CTFontCopyFamilyName(latin) as String, "maco")
        XCTAssertNotEqual(CTFontCopyFamilyName(chinese) as String, "maco")
        XCTAssertTrue(CFCharacterSetIsCharacterMember(CTFontCopyCharacterSet(chinese), 0x4E2D))
        let axes = try XCTUnwrap(CTFontCopyVariation(font) as? [Int: NSNumber])
        XCTAssertEqual(axes[0x7767_6874]?.intValue, 700)
    }

    func testBodyScalesAndResolvesItalic() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Font resolution requires iOS 26") }
        var environment = EnvironmentValues()
        environment.dynamicTypeSize = .large
        let standard = Font.maco(.body).resolve(in: environment.fontResolutionContext)
        let italic = Font.maco(.body).italic().resolve(in: environment.fontResolutionContext)
        XCTAssertEqual(CTFontCopyPostScriptName(standard.ctFont) as String, "maco-Regular")
        XCTAssertEqual(CTFontCopyPostScriptName(italic.ctFont) as String, "maco-Italic")
        environment.dynamicTypeSize = .accessibility3
        let enlarged = Font.maco(.body).resolve(in: environment.fontResolutionContext)
        XCTAssertGreaterThan(enlarged.pointSize, standard.pointSize)
    }

    func testNativeTaskTabsAndFormUseMacoWithBlackSelection() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Native search tab requires iOS 26") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView:
            TopicTabs(selection: .constant(.task), query: .constant("")) { _ in
                Form { TextField("Title", text: .constant("Studio")) }
            }
            .environment(\.horizontalSizeClass, .compact)
            .font(.maco(.body))
            .tint(.black)
        )
        defer { window.isHidden = true }
        window.isHidden = false
        window.layoutIfNeeded()

        func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
            let children = view.subviews.flatMap { descendants(type, in: $0) }
            return (view as? T).map { [$0] + children } ?? children
        }
        for _ in 0..<10 where descendants(UITextField.self, in: window).isEmpty {
            try await Task.sleep(for: .milliseconds(60))
            window.layoutIfNeeded()
        }
        let field = try XCTUnwrap(descendants(UITextField.self, in: window).first { $0.text == "Studio" })
        XCTAssertEqual(field.font?.familyName, "maco")
        let labels = descendants(UILabel.self, in: window).filter { label in
            TopicTab.sections.contains { $0.rawValue == label.text }
        }
        XCTAssertEqual(Set(labels.compactMap(\.text)), Set(TopicTab.sections.map(\.rawValue)))
        for label in labels {
            let font = label.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont ?? label.font
            XCTAssertEqual(font?.familyName, "maco", label.text ?? "")
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            window.layoutIfNeeded()
            let selected = try XCTUnwrap(descendants(UILabel.self, in: window).first { $0.text == "Task" })
            let color = selected.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor ?? selected.textColor
            let resolved = try XCTUnwrap(color).resolvedColor(with: selected.traitCollection)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
            XCTAssertLessThan(max(r, g, b), 0.01)
            XCTAssertEqual(a, 1, accuracy: 0.01)
        }
    }
}
