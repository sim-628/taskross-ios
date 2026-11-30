import CoreText
import SwiftUI

enum MacoFont {
    static let regular = "maco-Regular"
    private static let weightAxis = 0x7767_6874 // OpenType wght

    static func native(size: CGFloat, axisWeight: Int = 400) -> UIFont {
        var descriptor = UIFontDescriptor(name: regular, size: size)
        if axisWeight != 400 {
            let variation = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
            descriptor = descriptor.addingAttributes([variation: [weightAxis: axisWeight]])
        }
        return UIFont(descriptor: descriptor, size: size)
    }

    @MainActor static func configureBars() {
        let body = UIFontMetrics(forTextStyle: .body).scaledFont(for: native(size: 17))
        let headline = UIFontMetrics(forTextStyle: .headline).scaledFont(for: native(size: 17, axisWeight: 600))
        let largeTitle = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: native(size: 34, axisWeight: 700))
        UINavigationBar.appearance().titleTextAttributes = [.font: headline]
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: largeTitle]
        let tabAppearance = UITabBarAppearance()
        styleTabs(tabAppearance)
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance
        for state: UIControl.State in [.normal, .selected, .highlighted, .disabled] {
            UIBarButtonItem.appearance().setTitleTextAttributes([.font: body], for: state)
            let segment = native(size: 13, axisWeight: state == .selected ? 600 : 400)
            UISegmentedControl.appearance().setTitleTextAttributes([.font: UIFontMetrics(forTextStyle: .footnote).scaledFont(for: segment)], for: state)
        }
    }

    @MainActor static func styleTabs(_ appearance: UITabBarAppearance) {
        let layouts = [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance]
        let metrics = UIFontMetrics(forTextStyle: .caption2)
        for layout in layouts {
            layout.normal.titleTextAttributes[.font] = metrics.scaledFont(for: native(size: 11, axisWeight: 500))
            layout.selected.titleTextAttributes[.font] = metrics.scaledFont(for: native(size: 11, axisWeight: 600))
            layout.selected.titleTextAttributes[.foregroundColor] = UIColor.black
            layout.selected.iconColor = .black
        }
    }
}

extension Font {
    static func maco(_ style: TextStyle, size: CGFloat? = nil) -> Font {
        let standard: CGFloat
        switch style {
        case .largeTitle: standard = 34
        case .title: standard = 28
        case .title2: standard = 22
        case .title3: standard = 20
        case .headline, .body: standard = 17
        case .callout: standard = 16
        case .subheadline: standard = 15
        case .footnote: standard = 13
        case .caption: standard = 12
        case .caption2: standard = 11
        @unknown default: standard = 17
        }
        let font = Font.custom(MacoFont.regular, size: size ?? standard, relativeTo: style)
        return style == .headline ? font.weight(.semibold) : font
    }
}
