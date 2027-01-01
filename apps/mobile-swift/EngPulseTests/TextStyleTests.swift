import XCTest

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
}
