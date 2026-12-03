import XCTest
import AppKit
import TouchBarUI
import CodexCore
@testable import CodexUsage

@MainActor final class TouchBarLayoutTests: XCTestCase {
    func testCompleteLocalizedLabelsFitNativeCellsAcrossAppearances() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Sources/CodexUsage/Resources/Translations.json"))
        let translations = try JSONDecoder().decode([String: [String: String]].self, from: data)
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try XCTUnwrap(iso.date(from: "2026-12-30T14:00:00Z"))
        let sameYear = try XCTUnwrap(iso.date(from: "2026-12-31T23:55:00Z"))
        let nextYear = try XCTUnwrap(iso.date(from: "2027-01-01T01:10:00Z"))
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            let localizer = Localizer(language: language, formattingLocale: Locale(identifier: "en-US-u-hc-h12"),
                                      timeZone: utc)
            let strings = try XCTUnwrap(translations[language.rawValue])
            let windows = [
                StripWindow(duration: String(format: try XCTUnwrap(strings["%ldh"]), 5),
                            remaining: localizer.format("%@ left", localizer.percent(83)),
                            reset: localizer.compactReset(sameYear, now: now),
                            value: 83, accessibility: "First synthetic window"),
                StripWindow(duration: String(format: try XCTUnwrap(strings["%ldd"]), 7),
                            remaining: localizer.format("%@ left", localizer.percent(58)),
                            reset: localizer.compactReset(nextYear, now: now),
                            value: 58, accessibility: "Second synthetic window")
            ]
            if language == .en {
                XCTAssertTrue(windows[0].reset.hasSuffix("PM"))
                XCTAssertTrue(windows[1].reset.hasSuffix("AM"))
                XCTAssertTrue(windows[1].reset.contains("27"))
            }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 844, height: 30),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                let container = NSView(frame: window.contentLayoutRect)
                window.contentView = container
                let strip = UsageStripView()
                strip.appearance = NSAppearance(named: appearance)
                container.addSubview(strip)
                NSLayoutConstraint.activate([strip.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                    strip.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                    strip.topAnchor.constraint(equalTo: container.topAnchor)])
                strip.update(windows, unavailable: localizer.text("Unavailable"))
                container.layoutSubtreeIfNeeded()
                // A complete translated window, gap and native pager must fit;
                // do not require long Ukrainian copy to fit an arbitrary 190 pt.
                let singleWidth = try strip.subviews.compactMap { segment -> CGFloat? in
                    let labels = textFields(segment)
                    guard labels.count == 3 else { return nil }
                    let cells = try labels.map { try XCTUnwrap($0.cell) }
                    return max(ceil(cells[0].cellSize.width) + ceil(cells[1].cellSize.width) + 10,
                               ceil(cells[2].cellSize.width))
                }.max() ?? 0
                XCTAssertGreaterThan(singleWidth, 0)
                let pagedWidth = max(190, singleWidth + 54)
                print("COMPLETE TOUCH BAR \(language.rawValue) single: \(singleWidth) paged: \(pagedWidth)")
                for width in [CGFloat(844), pagedWidth] {
                    window.setContentSize(NSSize(width: width, height: 30))
                    container.layoutSubtreeIfNeeded()
                    XCTAssertEqual(strip.paging, width == pagedWidth, language.rawValue)
                    for page in 0..<(strip.paging ? 2 : 1) {
                        if page > 0 { strip.nextPage(); container.layoutSubtreeIfNeeded() }
                        XCTAssertTrue(strip.essentialTextFits, language.rawValue)
                        let visible = textFields(strip).filter { !$0.isHidden && $0.superview?.isHidden != true }
                        for label in visible {
                            let cell = try XCTUnwrap(label.cell)
                            XCTAssertGreaterThanOrEqual(label.bounds.width, ceil(cell.cellSize.width),
                                "Complete native glyphs: \(language.rawValue) \(label.stringValue)")
                            XCTAssertTrue(try XCTUnwrap(label.superview).bounds.contains(label.frame), label.stringValue)
                            for other in visible where label !== other && label.superview === other.superview {
                                XCTAssertFalse(label.frame.intersects(other.frame), "Localized labels must not overlap")
                            }
                        }
                    }
                }
            }
        }
    }

    func testActualNativeAllocationOneTwoAndNarrowWidths() throws {
        let values = [
            StripWindow(duration: "5 Std.", remaining: "83 % übrig", reset: "15. Jan., 09:00", value: 83, accessibility: "First"),
            StripWindow(duration: "7 Tage", remaining: "58 % übrig", reset: "21. Jan., 03:53", value: 58, accessibility: "Second")
        ]
        let view = UsageStripView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 844, height: 30), styleMask: .borderless, backing: .buffered, defer: false)
        let container = NSView(frame: window.contentLayoutRect)
        window.contentView = container; container.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: container.leadingAnchor), view.trailingAnchor.constraint(equalTo: container.trailingAnchor), view.topAnchor.constraint(equalTo: container.topAnchor)])
        for count in [1, 2] {
            view.update(Array(values.prefix(count)), unavailable: "Unavailable")
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.width, 844, accuracy: 0.1)
            XCTAssertTrue(view.essentialTextFits)
            XCTAssertFalse(view.paging)
            let labels = textFields(view).filter { !$0.isHidden && $0.superview?.isHidden != true }
            for label in labels { XCTAssertGreaterThanOrEqual(label.bounds.width + 0.5, label.intrinsicContentSize.width, label.stringValue) }
        }
        window.setContentSize(NSSize(width: 190, height: 30))
        container.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.paging)
        XCTAssertTrue(view.essentialTextFits)
        view.nextPage(); container.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.page, 1)
        XCTAssertTrue(view.essentialTextFits)
        view.update([], unavailable: "Account unverified"); container.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.paging)
        XCTAssertFalse(textFields(view).contains { $0.stringValue.contains("83") })
    }
    func testVerifiedUnroundedWarningBoundariesAndUnknownValues() throws {
        let cases: [(Double, UsageSeverity)] = [
            (0, .normal), (79.999, .normal), (80, .low), (80.001, .low),
            (89.999, .low), (90, .critical), (90.001, .critical), (100, .critical)
        ]
        for (used, expected) in cases {
            let window = try JSONDecoder().decode(RateWindow.self, from: Data("{\"usedPercent\":\(used)}".utf8))
            XCTAssertEqual(UsageSeverity(remaining: window.remaining), expected, "used \(used)")
        }
        for used in [-1.0, 100.001] {
            let window = try JSONDecoder().decode(RateWindow.self, from: Data("{\"usedPercent\":\(used)}".utf8))
            XCTAssertNil(window.remaining)
            XCTAssertEqual(UsageSeverity(remaining: window.remaining), .unavailable)
        }
        XCTAssertEqual(UsageSeverity(remaining: nil), .unavailable)
        XCTAssertEqual(UsageSeverity(remaining: .nan), .unavailable)
        XCTAssertEqual(UsageSeverity(remaining: -0.001), .unavailable)
        XCTAssertEqual(UsageSeverity(remaining: 100.001), .unavailable)
        XCTAssertEqual(UsageSeverity.low.color, .systemOrange)
        XCTAssertEqual(UsageSeverity.critical.color, .systemRed)
        XCTAssertEqual(UsageSeverity.normal.color, .controlAccentColor)
    }
    private func textFields(_ view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(textFields)
    }
}
