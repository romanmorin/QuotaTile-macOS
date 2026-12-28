import XCTest
import SwiftUI
import CodexCore
@testable import CodexUsage

@MainActor final class NativeActionButtonTests: XCTestCase {
    func testFooterControlsHaveUniformNativeGeometryAcrossLanguagesAndAppearances() throws {
        let store = try isolatedUsageStore(FetchGate(), testCase: self)
        defer { store.shutdown() }
        for language in AppLanguage.allCases where language != .system {
            store.language = language
            for dark in [false, true] {
                let fixture = footer(store, dark: dark)
                try assertControlGeometry(fixture.host, context: "\(language.rawValue)-\(dark ? "dark" : "light")")
                try capture(fixture.host, name: "native-actions-\(language.rawValue)-\(dark ? "dark" : "light")")
                withExtendedLifetime(fixture.window) {}
            }
        }
    }

    func testAccessibilityVariantsAndDisabledRefreshPreserveGeometryWithoutExtraFetches() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        store.refresh()
        await gate.waitForStart()
        XCTAssertTrue(store.refreshing)
        let variants: [(String, UsageAccessibility)] = [
            ("glass", UsageAccessibility()),
            ("reduce-transparency", UsageAccessibility(reduceTransparency: true)),
            ("increase-contrast", UsageAccessibility(increaseContrast: true)),
            ("reduce-motion", UsageAccessibility(reduceMotion: true)),
            ("combined", UsageAccessibility(reduceTransparency: true, increaseContrast: true, reduceMotion: true))
        ]
        for language in [AppLanguage.en, .de, .ru] {
            store.language = language
            for dark in [false, true] {
                for (name, accessibility) in variants {
                    let fixture = footer(store, dark: dark, accessibility: accessibility)
                    let context = "\(language.rawValue)-\(dark ? "dark" : "light")-\(name)-refresh-disabled"
                    try assertControlGeometry(fixture.host, context: context)
                    try capture(fixture.host, name: "native-actions-\(context)")
                    withExtendedLifetime(fixture.window) {}
                }
            }
        }
        let calls = await gate.calls
        XCTAssertEqual(calls, 1, "Appearance, layout, and language changes must not trigger usage reads")
        await gate.finish(.failure(ClientError.unsupported))
        await store.waitForRefresh()
    }

    private func footer(_ store: UsageStore, dark: Bool,
                        accessibility: UsageAccessibility = UsageAccessibility()) -> (host: NSView, window: NSWindow) {
        let host = NSHostingView(rootView: UsageFooterView(store: store, settings: {})
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.usageAccessibility, accessibility))
        let natural = NSHostingView(rootView: UsageFooterView(store: store, settings: {})
            .environment(\.usageAccessibility, accessibility).fixedSize())
        XCTAssertLessThanOrEqual(natural.fittingSize.width, 332, "Complete native labels must fit inside the 360pt panel's 14pt padding")
        host.frame.size = NSSize(width: 332, height: host.fittingSize.height)
        let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        return (host, window)
    }

    private func assertControlGeometry(_ host: NSView, context: String) throws {
        XCTAssertLessThanOrEqual(host.bounds.width, 332, "Footer must fit without expanding the panel: \(context)")
        // Public NSView geometry is available even when SwiftUI's XCTest host
        // exposes no accessibility children. Never treat that absence as AX proof.
        func leafFrames(_ view: NSView) -> [NSRect] {
            view.subviews.flatMap { child in
                child.subviews.isEmpty ? [child.convert(child.bounds, to: host)] : leafFrames(child)
            }
        }
        let frames = leafFrames(host).sorted { $0.minX < $1.minX }
        print("NATIVE ACTION FRAMES \(context): \(frames)")
        XCTAssertEqual(frames.count, 4, "The native host must expose each of the four action controls: \(context)")
        let first = try XCTUnwrap(frames.first)
        XCTAssertEqual(host.bounds.height, first.height + 9, accuracy: 1,
                       "The footer should contain only the separator, spacing and one action row")
        for frame in frames {
            XCTAssertEqual(frame.height, first.height, accuracy: 0.5, context)
            XCTAssertEqual(frame.midY, first.midY, accuracy: 0.5, context)
            XCTAssertGreaterThanOrEqual(frame.height, 24, "Preserve regular native hit targets: \(context)")
            XCTAssertGreaterThanOrEqual(frame.minX, 0, context)
            XCTAssertLessThanOrEqual(frame.maxX, host.bounds.width, context)
        }
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertGreaterThanOrEqual(right.minX - left.maxX, 5.5, context)
        }
    }

    private func capture(_ view: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["CODEX_USAGE_RENDER_REVIEW"] else { return }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let root = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: root.appendingPathComponent(name + ".png"))
    }
}
