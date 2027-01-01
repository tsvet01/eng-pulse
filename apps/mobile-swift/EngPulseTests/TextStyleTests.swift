import SwiftUI
import XCTest
@testable import EngPulse

/// Keeps every screen on the few styles in Theme.swift.
final class TextStyleTests: XCTestCase {
    func testScreensUseOnlyTheSharedStyles() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("EngPulse")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Theme.swift" }
        XCTAssertGreaterThan(files.count, 20)
        let own = #"\.font\(|fontWeight|fontDesign|\.bold\(|\.italic\(|textCase|lineSpacing\([1-9]|cornerRadius: \d|foregroundColor|\.(secondary|orange|red)\b"#
        for file in files {
            for (index, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated()
            where line.range(of: own, options: .regularExpression) != nil {
                XCTFail("\(file.lastPathComponent):\(index + 1) sets its own style: \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
    }

    private func parts(_ color: Color, _ style: UIUserInterfaceStyle) -> [CGFloat] {
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b]
    }

    private func contrast(_ one: Color, _ other: Color, _ style: UIUserInterfaceStyle) -> CGFloat {
        let light = [one, other].map { color in
            zip(parts(color, style), [0.2126, 0.7152, 0.0722]).map { ($0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)) * $1 }.reduce(0, +)
        }
        return (light.max()! + 0.05) / (light.min()! + 0.05)
    }

    func testDarkPageIsCharcoal() {
        for color in [Color.surface, .panel, .onSurface, .onSurfaceVariant, .outlineVariant] {
            let parts = parts(color, .dark)
            XCTAssertLessThan(parts.max()! - parts.min()!, 0.03, "Grey, without a blue tint")
        }
    }

    func testLaunchScreenMatchesThePage() {
        for style in [UIUserInterfaceStyle.dark, .light] {
            for (launch, page) in zip(parts(Color("LaunchBackground"), style), parts(.surface, style)) {
                XCTAssertEqual(launch, page, accuracy: 0.002)
            }
        }
    }

    func testTextIsReadableInBothModes() {
        let accent = Color("AccentColor") // Tests see the iOS blue under .accentColor.
        for style in [UIUserInterfaceStyle.dark, .light] {
            for text in [Color.onSurface, .onSurfaceVariant, accent, .tertiaryAccent] {
                for page in [Color.surface, .panel] { XCTAssertGreaterThan(contrast(text, page, style), 4.5) }
            }
            XCTAssertGreaterThan(contrast(.onAccent, accent, style), 4.5)
        }
    }
}
